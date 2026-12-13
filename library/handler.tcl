package require ttrek-web-git 0.2.0
package require ttrek-web-adapters 0.2.0

proc ::ttrek::web::git::safe_interp_git {service granted child operation args} {
    if {$operation ni $granted || $operation ni $::ttrek::web::git::operations} {
        fail DENIED "Git operation unavailable"
    }
    # Rebuild the error outside a try handler. Tcl can attach the original
    # options (including trusted stack frames) as -during on a nested error.
    if {![catch {$service execute $child $operation {*}$args} result opts]} {return $result}
    set code [dict getdef $opts -errorcode {}]
    if {[lrange $code 0 1] eq {TTREK GIT}} {
        return -code error -errorcode $code $result
    }
    if {[lrange $code 0 1] eq {TCL WRONGARGS}} {fail USAGE "Invalid git arguments"}
    if {[lindex $code 0] eq "TGIT2" && [string match {*limit exceeded} $result]} {
        fail LIMIT "Git operation limit exceeded"
    }
    fail REPOSITORY "Git operation failed"
}

::ttrek::web::adapters::register_safe_interp ttrek-web-git
package provide ttrek-web-git::handler 1.1
