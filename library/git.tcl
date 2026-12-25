package require Tcl 9.1
package require tgit2 0.5.0
package require thashlib 0.1.2

namespace eval ::ttrek::web::git {
    variable operations {availability init clone sync fetch status diff read-file read-dir branches tags log list save-repo load-repo}
    foreach module {policy repository records storage} {
        source [file join [file dirname [info script]] $module.tcl]
    }
    unset module
}

# The host owns the service. Its state never appears in the child command.
proc ::ttrek::web::git::create {args} {
    set config [options [dict replace {
        -directory {} -scope {} -allowed-domains {} -repositories * -credentials {}
        -bucket {} -prefix git -s3 {} -s3-options {} -storage {}
        -max-repositories 10 -max-depth 100 -max-entries 10000
        -max-file-bytes 1048576 -max-repository-bytes 104857600 -timeout 30
    } -allowed-domains [default_domains]] {} {*}$args]
    set scope [identifier [dict get $config -scope]]
    if {[dict get $config -directory] eq {}} {error "Supply a private repository directory"}
    set dir [file normalize [dict get $config -directory]]
    set root [file join $dir $scope]
    dict set config -root $root
    dict set config -allowed-domains [lmap host [dict get $config -allowed-domains] {domain $host}]
    if {[dict get $config -repositories] ne "*"} {
        dict for {name url} [dict get $config -repositories] {
            identifier $name
            if {$url ne {}} {dict set config -repositories $name [remote $config $url]}
        }
    }
    dict for {name pair} [dict get $config -credentials] {
        if {[dict get $config -repositories] eq "*" || [dict getdef $config -repositories $name {}] eq {} ||
            [llength $pair] != 2 || {} in $pair} {
            error "Credentials require an exact remote and a username/password pair"
        }
    }
    foreach key {-max-depth -max-entries -max-file-bytes -max-repository-bytes -max-repositories -timeout} {
        if {![regexp {^[1-9][0-9]{0,8}$} [dict get $config $key]]} {error "Invalid limit $key"}
    }
    if {[dict get $config -storage] ne {} && [dict get $config -bucket] ne {}} {
        error "Choose one repository storage provider"
    }
    foreach part [split [dict get $config -prefix] /] {identifier $part}
    if {[dict get $config -prefix] eq {}} {error "Supply an S3 key prefix"}
    if {![catch {file lstat $root stat}] && $stat(type) ne "directory"} {error "Invalid scope directory"}
    file mkdir $root
    return [Service new $config]
}

oo::class create ::ttrek::web::git::Service {
    variable config owned
    constructor {settings} {
        set config $settings
        set owned {}
    }
    destructor {if {$owned ne {}} {$owned destroy}}

    method bindings {grants {child {}}} {
        foreach op $grants {
            if {$op ni $::ttrek::web::git::operations} {error "Unknown git grant"}
        }
        if {$child ne {} && ![interp issafe $child]} {error "Expected a safe application interpreter"}
        if {$child eq {} && ("save-repo" in $grants || "load-repo" in $grants)} {
            error "Supply the safe interpreter for repository persistence"
        }
        package require ttrek-web-adapters 0.2.0
        return [::ttrek::web::adapters::registered_command ttrek-web-git [self] $grants $child]
    }

    method execute {child op args} {
        if {$op in {save-repo load-repo} && [dict get $config -storage] eq {}} {
            if {[dict get $config -bucket] eq {}} {
                ::ttrek::web::git::fail STORAGE "Repository storage unavailable"
            }
            if {[dict get $config -s3] eq {}} {
                package require pure-tcl-aws-s3 1.0.0
                set owned [::aws::s3::create [dict get $config -s3-options]]
                dict set config -s3 $owned
            }
            dict set config -storage [list ::ttrek::web::git::s3 [dict get $config -s3] \
                [dict get $config -bucket] [dict get $config -root]]
        }
        # Serialize cache mutations and readers sharing this local scope.
        set lock [file join [dict get $config -root] .lock]
        if {[catch {open $lock {WRONLY CREAT EXCL} 0600} channel]} {
            ::ttrek::web::git::fail BUSY "Repository storage busy"
        }
        try {
            ::ttrek::web::git::dispatch [dict replace $config -child $child] $op {*}$args
        } finally {
            close $channel
            file delete $lock
        }
    }
}

# Configure once in the dedicated service launcher, never from a child.
proc ::ttrek::web::git::limits {} {
    variable initialized
    if {![info exists initialized]} {
        ::tgit2::limits 3000 8000 16777216
        set initialized 1
    }
}

proc ::ttrek::web::git::default_domains {} {
    return github.com
}

proc ::ttrek::web::git::default_remote {url} {
    remote [dict create -allowed-domains [default_domains]] $url
}

package provide ttrek-web-git 0.3.0
