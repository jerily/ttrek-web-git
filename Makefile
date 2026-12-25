PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
pkgdir = $(DESTDIR)$(PREFIX)/lib/ttrek-web-git0.3.0

.PHONY: install test
install:
	install -d "$(pkgdir)/sql" "$(pkgdir)/library" "$(pkgdir)/examples"
	install -m 644 pkgIndex.tcl LICENSE app.json README.md "$(pkgdir)/"
	install -m 644 sql/git.json "$(pkgdir)/sql/"
	install -m 644 library/*.tcl "$(pkgdir)/library/"
	install -m 644 examples/*.tcl "$(pkgdir)/examples/"

test:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" $(TCLSH) tests/git.test

.PHONY: test-s3 test-live
test-s3:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" python3 tests/s3.py "$(TCLSH)"

test-live:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" python3 tests/s3.py "$(TCLSH)" live
