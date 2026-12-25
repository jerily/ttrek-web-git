package require ttrek-web-git 0.3.0
package require ttrek-web-adapters 0.2.0
::tgit2::limits 5000 20000 10485760
source [file join [file dirname [info script]] database.tcl]
lassign $argv endpoint step path live
set db [database $path]
set root [file tempdir]
set service [::ttrek::web::git::create -directory $root -scope catalog \
    -bucket fixture -prefix snapshots -s3-options [dict create endpoint $endpoint \
        region us-east-1 aws_access_key_id test aws_secret_access_key test max_attempts 1]]
set child [interp create -safe]
try {
    bind_database $child $db
    ::ttrek::web::adapters::install_aliases $child [$service bindings {
        init load-repo save-repo clone fetch log sync read-dir read-file diff
    } $child]
    if {$live eq "live"} {
        interp alias $child json {} ::ttrek::web::core::safe_interp_json
        set in [open [file join [file dirname [info script]] .. examples registry.tcl]]
        try {interp eval $child [read $in]} finally {close $in}
    }
    set saved [interp eval $child {git load-repo registry}]
    set old 0abb86461538b6a6526d9cfbf8b12f0ad0d4b70d
    interp eval $child [list set old $old]
    if {$step eq "save"} {
        if {$saved ne {}} {error "Expected a new store"}
        if {$live eq "live"} {
            interp eval $child {
                set first [git clone https://github.com/jerily/ttrek-registry registry]
                if {![dict get $first shallow] || [llength [git log registry]] != 1} {error "Expected depth one"}
                git fetch registry $old
            }
            # Seed the fixture at the historical baseline. The next worker
            # must obtain the new tip by syncing its restored shallow repo.
            ::tgit2::ref set $root/catalog/registry/repo refs/heads/main $old
        } else {
            interp eval $child {git init registry}
        }
        puts [interp eval $child {git save-repo registry}]
    } else {
        if {$saved eq {} || [dict get $saved current] ne [interp eval $child {dict get [lindex [git log registry] 0] id}]} {
            error "Missing saved tip"
        }
        if {$live eq "live"} {
            puts [interp eval $child {
                set first [::registry::changes {} $old]
                set sync [git sync registry]
                if {[dict get $sync previous] ne $old || ![dict get $sync changed]} {error "Lost baseline"}
                set new 4a51f0b9783ab162e4a4f2effe816c306792d623
                if {[dict get $sync current] ne $new} {git fetch registry $new}
                set delta [::registry::changes $old $new]
                if {[dict size [dict get $first upserts]] != 395 ||
                    [dict keys [dict get $delta upserts]] ne {pure-tcl-oauth2-core/0.1.2 tpersist-examples/0.1.9 tpersist/0.1.17}} {
                    error "Unexpected catalog changes"
                }
                set a 29044948eb585485755c92e92ac031e6e3be9754
                set b e8ccaefb227ce0cb19d305e694f174746e38f43e
                git fetch registry $a
                git fetch registry $b
                set patch [::registry::changes $a $b]
                if {[dict keys [dict get $patch upserts]] ne "openacs/5.10.1" ||
                    ![dict exists $patch upserts openacs/5.10.1 patches installer-headers.diff]} {
                    error "Missed a patch-only change"
                }
                list imported 395 added 3 patch-only 1 sync $sync
            }]
        } elseif {[interp eval $child {git read-dir registry}] ne {}} {error "Unexpected tree contents"}
    }
} finally {
    interp delete $child
    $service destroy
    ::tpersist::db_disconnect $db
    file delete -force $root
}
