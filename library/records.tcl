# Use the invoking app's safe persist ensemble, including its broker, logical
# table prefix, write permissions and transaction. Only row data crosses over.
proc ::ttrek::web::git::persist {config args} {
    set child [dict get $config -child]
    if {$child eq {} || [catch {interp eval $child [list ::persist {*}$args]} result]} {
        fail PERSIST "Repository database operation failed"
    }
    return $result
}

proc ::ttrek::web::git::record_key {config name} {
    return [dict create repo_scope [dict get $config -scope] repo_name $name]
}

proc ::ttrek::web::git::save_record {config state digest size} {
    set key [record_key $config [dict get $state name]]
    set fields [dict create remote_url [dict get $state url] branch [dict get $state branch] \
        depth [dict get $state depth] current_oid [dict get $state current] \
        previous_oid [dict get $state previous] snapshot_sha256 $digest \
        snapshot_bytes $size saved_at [clock seconds]]
    set insert [persist $config db_insert git_repositories]
    set insert [persist $config db_values $insert [dict merge $key $fields]]
    set upsert [persist $config db_on_conflict $insert [dict keys $key] $fields]
    set result [persist $config db_execute $upsert]
    if {![dict exists $result rowcount]} {fail PERSIST "Invalid repository write result"}
}

proc ::ttrek::web::git::load_record {config name} {
    set key [record_key $config $name]
    set query [persist $config db_select git_repositories]
    set query [persist $config db_where $query -expr {repo_scope = :repo_scope AND repo_name = :repo_name}]
    set result [persist $config db_execute $query -params $key]
    if {[catch {dict get $result rows} rows] || [llength $rows] > 1} {
        fail PERSIST "Invalid repository query result"
    }
    if {![llength $rows]} {return {}}
    # Treat database content as untrusted. Never accept a storage key from it.
    set row [lindex $rows 0]
    if {[dict get $row repo_scope] ne [dict get $config -scope] ||
        [dict get $row repo_name] ne $name ||
        ![regexp {^[0-9a-f]{64}$} [dict get $row snapshot_sha256]] ||
        ![regexp {^[1-9][0-9]{0,8}$} [dict get $row snapshot_bytes]]} {
        fail INVALID "Invalid repository record"
    }
    if {[dict get $row snapshot_bytes] > [dict get $config -max-repository-bytes]} {
        fail LIMIT "Snapshot too large"
    }
    metadata $config $name [list [dict get $row remote_url] [dict get $row branch] [dict get $row depth]]
    return $row
}
