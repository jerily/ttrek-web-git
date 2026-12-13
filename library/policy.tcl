# Only constant public messages cross the interpreter boundary.
proc ::ttrek::web::git::fail {code message} {
    return -code error -errorcode [list TTREK GIT $code] $message
}

proc ::ttrek::web::git::identifier {name} {
    if {![regexp {^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$} $name]} {
        fail NAME "Invalid repository or scope name"
    }
    return $name
}

proc ::ttrek::web::git::domain {value} {
    if {[string length $value] > 253 ||
        ![regexp {^[A-Za-z0-9.-]+$} $value] ||
        ![regexp {\.[a-zA-Z]{2,63}$} $value]} {
        fail DOMAIN "Invalid repository domain"
    }
    foreach part [split $value .] {
        if {![regexp {^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$} $part]} {
            fail DOMAIN "Invalid repository domain"
        }
    }
    return [string tolower $value]
}

# Build a canonical URL from three literal components. The same check applies
# to fresh URLs, saved metadata and every subsequent network operation.
proc ::ttrek::web::git::remote {options url} {
    if {![regexp {^https://([A-Za-z0-9.-]+)/([A-Za-z0-9_-][A-Za-z0-9_.-]{0,99})/([A-Za-z0-9_.-]{1,104})/?$} $url -> host owner repo]} {
        fail URL "Expected an HTTPS owner/repository URL"
    }
    set host [domain $host]
    if {$host ni [dict get $options -allowed-domains]} {
        fail DOMAIN "Repository domain denied"
    }
    regsub {\.git$} $repo {} repo
    if {$repo in {{} . ..} || [string match *.git $repo]} {
        fail URL "Invalid repository name"
    }
    return https://$host/$owner/$repo.git
}

proc ::ttrek::web::git::authorize {options name url} {
    identifier $name
    if {$url ne {}} {set url [remote $options $url]}
    set allowed [dict get $options -repositories]
    if {$allowed ne "*" && (![dict exists $allowed $name] || [dict get $allowed $name] ne $url)} {
        fail DENIED "Repository unavailable"
    }
    return $url
}

proc ::ttrek::web::git::depth {options value} {
    if {![regexp {^[1-9][0-9]{0,8}$} $value] || $value > [dict get $options -max-depth]} {
        fail LIMIT "Invalid clone depth"
    }
    return $value
}

proc ::ttrek::web::git::path {path} {
    if {[string length $path] > 4096 || [regexp {[\\\x00-\x1f\x7f]} $path]} {
        fail PATH "Invalid repository path"
    }
    foreach part [split $path /] {
        if {[string tolower $part] in {{} . .. .git}} {fail PATH "Invalid repository path"}
    }
    return $path
}

proc ::ttrek::web::git::refname {value} {
    if {![regexp {^[A-Za-z0-9_][A-Za-z0-9_./+-]{0,254}$} $value] ||
        [string first .. $value] >= 0 || [string index $value end] eq "."} {
        fail REF "Invalid reference"
    }
    foreach part [split $value /] {
        if {$part eq {} || [string match .* $part] || [string match *.lock $part]} {
            fail REF "Invalid reference"
        }
    }
    return $value
}

proc ::ttrek::web::git::oid {value} {
    if {![regexp {^[a-f0-9]{40}$} $value]} {fail REF "Invalid commit ID"}
    return $value
}

proc ::ttrek::web::git::options {defaults flags args} {
    set seen {}
    while {[llength $args]} {
        set key [lindex $args 0]
        if {![dict exists $defaults $key] || $key in $seen} {
            fail USAGE "Unknown or repeated git option"
        }
        lappend seen $key
        if {$key in $flags} {
            dict set defaults $key 1
            set args [lrange $args 1 end]
        } else {
            if {[llength $args] < 2} {fail USAGE "Missing git option value"}
            dict set defaults $key [lindex $args 1]
            set args [lrange $args 2 end]
        }
    }
    return $defaults
}
