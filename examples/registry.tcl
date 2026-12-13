# Load this module in a fresh safe child with the git and json aliases.
namespace eval ::registry {}

# Collect one complete version, including file-backed scripts and binary
# patches. The application stores these as data and never runs build commands.
proc ::registry::recipe {id directory files} {
    set text [git read-file registry $directory/ttrek.json -ref $id]
    lassign [json json_to_typed $text] type spec
    if {$type ne "M"} {error "Expected a recipe object"}
    lassign [dict getdef $spec scripts {M {}}] type definitions
    if {$type ne "M"} {error "Expected a scripts object"}
    set scripts {}
    dict for {name script} $definitions {
        lassign $script type fields
        if {$type eq "S"} continue
        if {$type ne "M"} {error "Invalid script"}
        # Package-relative scripts are resolved by the package manager at runtime.
        if {[dict exists $fields package]} continue
        lassign [dict get $fields file] kind file
        if {$kind ne "S" || ![regexp {^[A-Za-z0-9._+-]+$} $file] || $file in {. ..}} {
            error "Invalid script filename"
        }
        dict set scripts $file [git read-file registry $directory/$file -ref $id]
    }
    set patches {}
    foreach file $files {
        if {[string match *.diff $file]} {
            dict set patches $file [git read-file registry $directory/$file -ref $id -binary]
        }
    }
    return [dict create recipe $text scripts $scripts patches $patches]
}

# Batch keys are package/version. A script-only or patch-only edit also
# refreshes the version. Removed versions are explicit withdrawals.
proc ::registry::changes {previous current} {
    set files {}
    foreach entry [git read-dir registry -recursive -ref $current] {
        if {![regexp {^([^/]+/[^/]+)/([^/]+)$} [dict get $entry path] -> directory file]} continue
        if {[dict get $entry type] ne "file"} {
            if {$file eq "ttrek.json" || [string match *.diff $file]} {error "Expected a regular file"}
            continue
        }
        dict lappend files $directory $file
    }
    set affected {}
    set count 0
    dict for {directory names} $files {
        if {"ttrek.json" in $names} {
            incr count
            if {$previous eq {}} {dict set affected $directory 1}
        }
    }
    if {!$count} {error "Refusing to publish an empty registry"}
    if {$previous ne {}} {
        foreach change [git diff registry $previous $current] {
            if {![regexp {^([^/]+/[^/]+)/([^/]+)$} [dict get $change path] -> directory file]} continue
            if {$file eq "ttrek.json" || "ttrek.json" in [dict getdef $files $directory {}]} {
                dict set affected $directory 1
            }
        }
    }
    set upserts {}
    set withdrawals {}
    foreach directory [lsort [dict keys $affected]] {
        if {"ttrek.json" in [dict getdef $files $directory {}]} {
            dict set upserts $directory [recipe $current $directory [dict get $files $directory]]
        } else {
            lappend withdrawals $directory
        }
    }
    return [dict create previous $previous current $current full [expr {$previous eq {}}] \
        upserts $upserts withdrawals $withdrawals]
}

# Start with a fresh local scope for each run. Publish must be idempotent.
# A failed publication leaves the last saved revision available for retry.
proc ::registry::refresh {publish} {
    set saved [git load-repo registry]
    if {$saved eq {}} {
        set previous {}
        set result [git clone https://github.com/jerily/ttrek-registry registry]
    } else {
        set previous [dict get $saved current]
        set result [git sync registry]
    }
    set current [dict get $result current]
    if {$previous eq $current} {return [dict create current $current updated 0 withdrawn 0]}
    set batch [changes $previous $current]
    {*}$publish $batch
    git save-repo registry
    return [dict create current $current updated [dict size [dict get $batch upserts]] \
        withdrawn [llength [dict get $batch withdrawals]]]
}
