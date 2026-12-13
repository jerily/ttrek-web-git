if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-git::manifest 0.1.0 [list apply {{dir} {
    package require ttrek-web-core 0.3.0
    ::ttrek::web::core::register ttrek-web-git $dir
    package provide ttrek-web-git::manifest 0.1.0
}} $dir]
package ifneeded ttrek-web-git::handler 1.0 [list source [file join $dir library handler.tcl]]
package ifneeded ttrek-web-git 0.1.0 [list source [file join $dir library git.tcl]]
