# Plumb: a small VS Code–style git client written in ARM64 assembly.
#
#   make            build ./plumb
#   make app        build Plumb.app (double-click it, pick a repository)
#   make dist       Plumb.app as dist/Plumb-<version>.dmg, .zip and .zip.sha256 (a release)
#   make version    print the version (bundle/Info.plist)
#   make icon       redraw icon/AppIcon.icns (and icon/AppIcon.png) from icon/make_icon.m
#   make test       run the unit tests
#   ./plumb DIR     open the git repository containing DIR

SRCS = main.s tabs.s explorer.s remote.s update.s actions.s git.s diff.s ghlog.s syntax.s markdown.s buf.s
INCS = macros.inc theme.inc
LIBS = -framework Cocoa -framework CoreServices -lobjc
# The Info.plist is also linked into the binary, so ./plumb has the app's
# name and bundle id (and shares its saved session) without Plumb.app.
PLIST = bundle/Info.plist
# The version and the oldest macOS it runs on both come from the Info.plist
# (without -mmacosx-version-min, clang would require the build Mac's macOS).
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $(PLIST))
MACOS_MIN := $(shell /usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' $(PLIST))
TMP ?= /tmp/plumb-tests
DIST = dist

plumb: $(SRCS) $(INCS) $(PLIST)
	clang -arch arm64 -mmacosx-version-min=$(MACOS_MIN) -o $@ $(SRCS) $(LIBS) -Wl,-sectcreate,__TEXT,__info_plist,$(PLIST)

# Ad-hoc signed as a whole (binary, Info.plist, icon): it runs on any Apple
# Silicon Mac, but isn't notarized, so a downloaded copy needs Open Anyway once.
app: plumb $(PLIST) icon/AppIcon.icns
	rm -rf Plumb.app
	mkdir -p Plumb.app/Contents/MacOS Plumb.app/Contents/Resources
	cp plumb Plumb.app/Contents/MacOS/
	cp $(PLIST) Plumb.app/Contents/
	cp icon/AppIcon.icns Plumb.app/Contents/Resources/
	codesign --force --sign - Plumb.app

dist: app
	rm -rf $(DIST) $(TMP)/dmg
	mkdir -p $(DIST) $(TMP)/dmg
	ditto -c -k --norsrc --noextattr --noqtn --keepParent Plumb.app $(DIST)/Plumb-$(VERSION).zip
	shasum -a 256 $(DIST)/Plumb-$(VERSION).zip | cut -d ' ' -f 1 > $(DIST)/Plumb-$(VERSION).zip.sha256
	ditto --norsrc --noextattr --noqtn Plumb.app $(TMP)/dmg/Plumb.app
	ln -s /Applications $(TMP)/dmg/Applications
	for i in 1 2 3; do \
		hdiutil create -volname "Plumb $(VERSION)" -srcfolder $(TMP)/dmg -ov -format UDZO \
			$(DIST)/Plumb-$(VERSION).dmg && break; sleep 5; \
	done; test -f $(DIST)/Plumb-$(VERSION).dmg
	rm -rf $(TMP)/dmg

version:
	@echo $(VERSION)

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
	rm -rf plumb Plumb.app $(DIST)

.PHONY: app dist version icon run test clean
