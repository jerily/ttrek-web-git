proc ::ttrek::web::git::write_bytes {file data} {
    set f [open $file {WRONLY CREAT EXCL} 0600]
    try {
        fconfigure $f -translation binary
        puts -nonewline $f $data
    } finally {close $f}
}

proc ::ttrek::web::git::read_bytes {file limit} {
    if {[file type $file] ne "file" || [file size $file] > $limit} {
        fail LIMIT "Repository metadata unavailable"
    }
    set f [open $file rb]
    try {return [read $f $limit]} finally {close $f}
}

proc ::ttrek::web::git::metadata {config name meta} {
    if {[llength $meta] != 3} {fail INVALID "Invalid repository metadata"}
    lassign $meta url branch depth
    return [list [authorize $config $name $url] [refname $branch] [depth $config $depth]]
}

proc ::ttrek::web::git::open_repo {config name} {
    set dir [file join [dict get $config -root] [identifier $name]]
    if {[catch {file lstat $dir stat}] || $stat(type) ne "directory" ||
        [file type [file join $dir repo]] ne "directory"} {
        fail MISSING "Repository unavailable"
    }
    return [metadata $config $name [read_bytes [file join $dir source] 2048]]
}

proc ::ttrek::web::git::repos {config} {
    set names {}
    foreach name [glob -nocomplain -tails -directory [dict get $config -root] -types d *] {
        if {![catch {open_repo $config $name}]} {lappend names $name}
    }
    return [lsort $names]
}

proc ::ttrek::web::git::status {name repo meta} {
    lassign $meta url branch depth
    set refs [::tgit2::ref list $repo]
    return [dict create name $name url $url branch $branch depth $depth bare 1 \
        shallow [file exists [file join $repo shallow]] current [dict get $refs refs/heads/$branch] \
        previous [dict getdef $refs refs/cache/previous {}]]
}

# Resolve short names without accepting revision expressions or arbitrary refs.
proc ::ttrek::web::git::resolve {repo ref} {
    refname $ref
    if {$ref eq "HEAD" || [regexp {^[a-fA-F0-9]{40}$} $ref]} {
        set exact $ref
    } else {
        set refs [::tgit2::ref list $repo]
        if {[string match refs/* $ref]} {
            set exact $ref
            if {![regexp {^refs/(heads|tags|remotes/origin)/} $exact]} {fail REF "Invalid reference"}
            # Fetch returns the name advertised by the server, even when the
            # local copy only exists under refs/remotes/origin.
            if {[string match refs/heads/* $ref] && ![dict exists $refs $ref]} {
                set exact refs/remotes/origin/[string range $ref 11 end]
            }
        } else {
            set exact refs/heads/$ref
            if {![dict exists $refs $exact]} {set exact refs/remotes/origin/$ref}
            if {[dict exists $refs refs/tags/$ref]} {
                if {[dict exists $refs $exact]} {fail REF "Ambiguous reference"}
                set exact refs/tags/$ref
            }
        }
    }
    if {[catch {::tgit2::resolve $repo $exact} id]} {fail REF "Revision unavailable. Fetch it first"}
    return $id
}

proc ::ttrek::web::git::object_size {repo} {
    set bytes 0
    foreach file [glob -nocomplain -directory [file join $repo objects] */*] {
        if {[file type $file] ne "file"} {fail INVALID "Invalid repository storage"}
        incr bytes [file size $file]
    }
    return $bytes
}

# Keep the cache unchanged on transfer failure. Downloads write new
# packs and a shallow boundary, never refs or repository configuration.
proc ::ttrek::web::git::download {config name repo url ref depth} {
    if {$url eq {}} {fail REMOTE "Repository has no remote"}
    set url [authorize $config $name $url]
    set limit [dict get $config -max-repository-bytes]
    set remaining [expr {$limit - [object_size $repo]}]
    if {$remaining <= 0} {fail LIMIT "Repository storage limit exceeded"}
    set packdir [file join $repo objects pack]
    set existing [glob -nocomplain -directory $packdir *]
    set boundary [file join $repo shallow]
    set old {}
    if {[file exists $boundary]} {set old [read_bytes $boundary 1048576]}
    try {
        set params [list $repo $url [refname $ref] $depth $remaining [dict get $config -timeout]]
        if {[dict exists $config -credentials $name]} {
            set pair [dict get $config -credentials $name]
            set result [::tgit2::fetch_https {*}$params pair]
        } else {
            set result [::tgit2::fetch {*}$params]
        }
        if {[object_size $repo] > $limit} {fail LIMIT "Repository storage limit exceeded"}
        refname [dict get $result ref]
        return $result
    } on error {message opts} {
        foreach file [glob -nocomplain -directory $packdir *] {
            if {$file ni $existing} {file delete $file}
        }
        file delete $boundary
        if {$old ne {}} {write_bytes $boundary $old}
        return -options $opts $message
    }
}

# Build a fresh repository in the same filesystem and publish it by rename.
proc ::ttrek::web::git::new_repo {config op name args} {
    set root [dict get $config -root]
    set dir [file join $root [identifier $name]]
    if {![catch {file lstat $dir stat}]} {fail EXISTS "Repository already exists"}
    if {[llength [repos $config]] >= [dict get $config -max-repositories]} {
        fail LIMIT "Repository count limit exceeded"
    }
    set stage [file tempdir [file join $root .stage]]
    set repo [file join $stage repo]
    try {
        switch -- $op {
            init {
                if {[llength $args]} {fail USAGE "Expected git init name"}
                set meta [metadata $config $name {{} main 1}]
                ::tgit2::init $repo
            }
            clone {
                set url [authorize $config $name [lindex $args 0]]
                set opts [options {-branch {} -depth 1} {} {*}[lrange $args 1 end]]
                set depth [depth $config [dict get $opts -depth]]
                set ref HEAD
                if {[dict get $opts -branch] ne {}} {set ref refs/heads/[refname [dict get $opts -branch]]}
                ::tgit2::repository bare $repo
                set result [download $config $name $repo $url $ref $depth]
                set ref [dict get $result ref]
                if {![string match refs/heads/* $ref]} {fail REF "Expected a branch"}
                set meta [metadata $config $name [list $url [string range $ref 11 end] $depth]]
                ::tgit2::ref set $repo $ref [dict get $result id]
                ::tgit2::ref head $repo $ref
            }
            load-repo {
                if {[llength $args]} {fail USAGE "Expected git load-repo name"}
                set meta [restore $config $name $repo]
                if {$meta eq {}} {return {}}
            }
        }
        if {[object_size $repo] > [dict get $config -max-repository-bytes]} {
            fail LIMIT "Repository storage limit exceeded"
        }
        write_bytes [file join $stage source] $meta
        set result [status $name $repo $meta]
        file rename $stage $dir
        return $result
    } finally {
        if {[file exists $stage]} {file delete -force $stage}
    }
}

proc ::ttrek::web::git::sync {config name repo meta} {
    lassign $meta url branch depth
    set current [::tgit2::ref get $repo HEAD]
    set result [download $config $name $repo $url refs/heads/$branch $depth]
    set next [dict get $result id]
    if {$current ne $next} {
        ::tgit2::ref set $repo refs/cache/previous $current
        ::tgit2::ref update $repo refs/heads/$branch $current $next
    }
    return [dict create branch $branch previous $current current $next changed [expr {$current ne $next}]]
}

proc ::ttrek::web::git::fetch {config name repo meta ref args} {
    lassign $meta url branch depth
    set opts [options [dict create -depth $depth] {} {*}$args]
    set result [download $config $name $repo $url $ref [depth $config [dict get $opts -depth]]]
    set full [dict get $result ref]
    set id [dict get $result id]
    if {[string match refs/heads/* $full]} {
        set target refs/remotes/origin/[string range $full 11 end]
    } elseif {[string match refs/tags/* $full]} {
        set target $full
    } else {
        set target refs/cache/commits/[oid $id]
    }
    ::tgit2::ref set $repo $target $id
    return $result
}

proc ::ttrek::web::git::inspect {config op repo args} {
    set bytes [dict get $config -max-file-bytes]
    set entries [dict get $config -max-entries]
    switch -- $op {
        branches - tags {
            if {[llength $args]} {fail USAGE "Expected a repository name"}
            set names {}
            foreach ref [dict keys [::tgit2::ref list $repo]] {
                if {$op eq "branches" && [regexp {^refs/(?:heads|remotes/origin)/(.+)$} $ref -> name]} {
                    lappend names $name
                } elseif {$op eq "tags" && [regexp {^refs/tags/(.+)$} $ref -> name]} {
                    lappend names $name
                }
            }
            return [lsort -unique $names]
        }
        log {
            set opts [options {-ref HEAD -limit 20} {} {*}$args]
            set limit [dict get $opts -limit]
            if {![regexp {^[1-9][0-9]{0,5}$} $limit] || $limit > $entries} {
                fail LIMIT "Invalid history limit"
            }
            return [::tgit2::log $repo [resolve $repo [dict get $opts -ref]] $limit]
        }
        diff {
            if {[llength $args] < 2} {fail USAGE "Expected two revisions"}
            set opts [options {-patch 0} -patch {*}[lrange $args 2 end]]
            set format [expr {[dict get $opts -patch] ? "patch" : "files"}]
            return [::tgit2::diff_tree $repo [resolve $repo [lindex $args 0]] \
                [resolve $repo [lindex $args 1]] $format $entries $bytes]
        }
        read-file {
            set path [path [lindex $args 0]]
            if {$path eq {}} {fail PATH "Expected a file path"}
            set opts [options {-ref HEAD -binary 0} -binary {*}[lrange $args 1 end]]
            set data [::tgit2::read_file $repo [resolve $repo [dict get $opts -ref]] $path $bytes]
            if {[dict get $opts -binary]} {return $data}
            if {[catch {encoding convertfrom -profile strict utf-8 $data} value]} {
                fail ENCODING "Use -binary for non-UTF-8 data"
            }
            return $value
        }
        read-dir {
            set path {}
            if {[lindex $args 0] ni {-ref -recursive}} {
                set path [path [lindex $args 0]]
                set args [lrange $args 1 end]
            }
            set opts [options {-ref HEAD -recursive 0} -recursive {*}$args]
            return [::tgit2::read_dir $repo [resolve $repo [dict get $opts -ref]] \
                $path [dict get $opts -recursive] $entries]
        }
        default {fail DENIED "Git operation unavailable"}
    }
}

proc ::ttrek::web::git::dispatch {config op args} {
    if {$op eq "availability"} {
        if {[llength $args]} {fail USAGE "Expected git availability"}
        return 1
    }
    if {$op eq "list"} {
        if {[llength $args]} {fail USAGE "Expected git list"}
        return [repos $config]
    }
    if {$op eq "clone" && [llength $args] && ![string match https://* [lindex $args 0]] &&
        [dict get $config -repositories] ne "*"} {
        set name [identifier [lindex $args 0]]
        set url [dict getdef $config -repositories $name {}]
        if {$url eq {}} {fail DENIED "Repository unavailable"}
        set args [linsert $args 0 $url]
    }
    if {$op eq "clone"} {
        if {[llength $args] < 2 || [lindex $args 0] eq {}} {fail USAGE "Expected git clone url name"}
        set args [list [lindex $args 1] [lindex $args 0] {*}[lrange $args 2 end]]
    }
    if {![llength $args]} {fail USAGE "Expected a repository name"}
    set name [identifier [lindex $args 0]]
    set args [lrange $args 1 end]
    set allowed [dict get $config -repositories]
    if {$allowed ne "*" && ![dict exists $allowed $name]} {fail DENIED "Repository unavailable"}
    if {$op in {init clone load-repo}} {return [new_repo $config $op $name {*}$args]}
    set meta [open_repo $config $name]
    set repo [file join [dict get $config -root] $name repo]
    if {$op in {sync status save-repo} && [llength $args]} {fail USAGE "Expected a repository name"}
    switch -- $op {
        status {return [status $name $repo $meta]}
        sync {return [sync $config $name $repo $meta]}
        fetch {return [fetch $config $name $repo $meta {*}$args]}
        save-repo {return [save $config $name $repo $meta]}
        default {return [inspect $config $op $repo {*}$args]}
    }
}
