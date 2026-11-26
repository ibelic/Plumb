# Plumb: a small VS Code–style git client written in ARM64 assembly.
#
#   make            build ./plumb
#   make app        build Plumb.app (double-click it, pick a repository)
#   make icon       redraw icon/AppIcon.icns (and icon/AppIcon.png) from icon/make_icon.m
#   make test       run the unit tests
#   ./plumb DIR     open the git repository containing DIR

SRCS = main.s tabs.s explorer.s actions.s git.s diff.s ghlog.s syntax.s markdown.s buf.s
INCS = macros.inc theme.inc
LIBS = -framework Cocoa -framework CoreServices -lobjc
# The Info.plist is also linked into the binary, so ./plumb has the app's
# name and bundle id (and shares its saved session) without Plumb.app.
PLIST = bundle/Info.plist
TMP ?= /tmp/plumb-tests

plumb: $(SRCS) $(INCS) $(PLIST)
	clang -arch arm64 -o $@ $(SRCS) $(LIBS) -Wl,-sectcreate,__TEXT,__info_plist,$(PLIST)

app: plumb $(PLIST) icon/AppIcon.icns
	rm -rf Plumb.app
	mkdir -p Plumb.app/Contents/MacOS Plumb.app/Contents/Resources
	cp plumb Plumb.app/Contents/MacOS/
	cp $(PLIST) Plumb.app/Contents/
	cp icon/AppIcon.icns Plumb.app/Contents/Resources/

icon:
	mkdir -p $(TMP)
	clang -fobjc-arc -framework AppKit -o $(TMP)/make_icon icon/make_icon.m
	$(TMP)/make_icon icon
	iconutil -c icns icon/AppIcon.iconset -o icon/AppIcon.icns
	rm -rf icon/AppIcon.iconset

run: plumb
	./plumb .

test:
	mkdir -p $(TMP)
	clang -arch arm64 -I. -o $(TMP)/buf_test tests/buf_test.c buf.s && $(TMP)/buf_test
	clang -arch arm64 -I. -o $(TMP)/syn_test tests/syn_test.c syntax.s buf.s && $(TMP)/syn_test
	clang -arch arm64 -I. -o $(TMP)/md_test tests/md_test.c markdown.s syntax.s buf.s && $(TMP)/md_test
	clang -arch arm64 -I. -o $(TMP)/log_test tests/log_test.c ghlog.s buf.s && $(TMP)/log_test

clean:
	rm -rf plumb Plumb.app

.PHONY: app icon run test clean
