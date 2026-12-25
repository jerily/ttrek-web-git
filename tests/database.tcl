# Use the actual safe persist ensemble and a file-backed SQLite database for
# independent processes. The broker owns the connection and transaction.
package require tpersist-sqlite

proc database {path} {
    set db [::tpersist::db_connect -database $path -autobegin 0]
    package require ttrek-web-git::manifest 0.3.0
    set dir [::ttrek::web::core::directory ttrek-web-git]
    ::tpersist::db_apply_schema $db [file join $dir sql git.json] -additive true
    return $db
}

proc broker {db op args} {
    if {$op ne "db_execute"} {error "Unexpected database operation"}
    return [::tpersist::db_execute $db {*}$args]
}

proc bind_database {child db} {
    interp eval $child {namespace eval ::persist {}}
    ::ttrek::web::adapters::install_persist $child
    ::ttrek::web::adapters::bind_persist $child [list ::broker $db]
}
