# Trusted storage command prefixes receive only a scoped key and object bytes.
# The built-in S3 client accepts a filename for uploads and returns bytes for GET.
proc ::ttrek::web::git::s3 {client bucket root op key args} {
    switch -- $op {
        get {return [$client $op $bucket $key]}
        put {
            set file [file join $root .upload]
            try {
                write_bytes $file [lindex $args 0]
                $client put $bucket $key $file application/octet-stream
            } finally {file delete $file}
        }
        default {error "Unknown storage operation"}
    }
}

# A snapshot is one S3 object. The first 4 bytes give the big-endian metadata
# length, followed by UTF-8 list data, a Git pack, and a 32-byte SHA-256 digest.
# Nothing from the object is sourced or extracted to a supplied filename.
proc ::ttrek::web::git::key {config name digest} {
    return [dict get $config -prefix]/[dict get $config -scope]/$name/$digest.gitpack
}

proc ::ttrek::web::git::save {config name repo meta} {
    set refs [::tgit2::ref list $repo]
    set shallow {}
    if {[file exists [file join $repo shallow]]} {
        set shallow [split [string trim [read_bytes [file join $repo shallow] 1048576]] \n]
    }
    set header [encoding convertto utf-8 [list git-v1 [dict get $config -scope] $name $meta $refs $shallow]]
    set length [string length $header]
    set limit [expr {[dict get $config -max-repository-bytes] - 36 - $length}]
    if {$length > 1048576 || $limit <= 0} {fail LIMIT "Snapshot too large"}
    set pack [::tgit2::pack $repo [lsort -unique [dict values $refs]] $limit]
    set body [binary format Ia*a* $length $header $pack]
    unset pack
    set state [status $name $repo $meta]
    append body [::thashlib::sha256 $body]
    set digest [::thashlib::sha256 -hex $body]
    # Stage the immutable object first. A failed upsert or transaction rollback
    # keeps the previously committed object reachable from the database.
    if {[catch {{*}[dict get $config -storage] put [key $config $name $digest] $body}]} {
        fail STORAGE "Repository upload failed"
    }
    save_record $config $state $digest [string length $body]
    return $state
}

proc ::ttrek::web::git::restore {config name repo} {
    set storage [dict get $config -storage]
    set row [load_record $config $name]
    if {$row eq {}} {return {}}
    set digest [dict get $row snapshot_sha256]
    set key [key $config $name $digest]
    try {
        set bytes [{*}$storage get $key]
    } on error {} {fail STORAGE "Repository download failed"}
    if {[string length $bytes] > [dict get $config -max-repository-bytes]} {
        fail LIMIT "Snapshot too large"
    }
    try {
        if {[string length $bytes] != [dict get $row snapshot_bytes] ||
            [::thashlib::sha256 -hex $bytes] ne $digest ||
            [binary scan $bytes Iu length] != 1 || $length < 1 || $length > 1048576 ||
            [string length $bytes] < $length + 68 ||
            ![::thashlib::constant_time_equal [string range $bytes end-31 end] \
                [::thashlib::sha256 [string range $bytes 0 end-32]]]} {
            fail INVALID "Invalid repository snapshot"
        }
        set header [encoding convertfrom -profile strict utf-8 [string range $bytes 4 [expr {3+$length}]]]
        lassign $header format scope alias meta refs shallow
        if {[llength $header] != 6 || $format ne "git-v1" ||
            $scope ne [dict get $config -scope] || $alias ne $name} {
            fail INVALID "Invalid repository snapshot"
        }
        set meta [metadata $config $name $meta]
        set head refs/heads/[lindex $meta 1]
        if {$meta ne [list [dict get $row remote_url] [dict get $row branch] [dict get $row depth]] ||
            ![dict exists $refs $head] || [dict get $refs $head] ne [dict get $row current_oid] ||
            [dict getdef $refs refs/cache/previous {}] ne [dict get $row previous_oid]} {
            fail INVALID "Snapshot does not match repository record"
        }
        dict for {ref id} $refs {
            refname $ref
            oid $id
            if {$ref ne $head && $ref ne "refs/cache/previous" && $ref ne "refs/cache/commits/$id" &&
                ![regexp {^refs/(tags|remotes/origin)/.+$} $ref]} {
                fail INVALID "Invalid snapshot reference"
            }
        }
        foreach id $shallow {oid $id}
        ::tgit2::repository bare $repo
        ::tgit2::unpack $repo [string range $bytes [expr {4+$length}] end-32]
        unset bytes
        # Older shallow boundaries can outlive discarded tips in the local cache.
        set roots {}
        foreach id $shallow {
            if {![catch {::tgit2::resolve $repo $id}]} {lappend roots $id}
        }
        if {[llength $roots]} {write_bytes [file join $repo shallow] "[join $roots \n]\n"}
        foreach id [lsort -unique [dict values $refs]] {::tgit2::verify $repo $id}
        dict for {ref id} $refs {::tgit2::ref set $repo $ref $id}
        ::tgit2::ref head $repo $head
        return $meta
    } trap {TTREK GIT} {message opts} {
        return -options $opts $message
    } on error {} {fail INVALID "Invalid repository snapshot"}
}
