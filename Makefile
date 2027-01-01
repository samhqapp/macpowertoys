PROJECT := powertoys.xcodeproj
SCHEME := powertoys
TEST_SCHEME := powertoys-desktop-tests
TEST_ARGS ?= -only-testing:powertoysTests
DERIVED_DATA ?= $(CURDIR)/build/DerivedData
# The paths of your Mac (PRO_ROOT, ASC_ENV, IC_KEYS, RELEASE_BACKEND) go in local.mk, which Git ignores, as
# NAME ?= value lines. The environment and arguments still win.
-include local.mk
SOURCE_COMMIT := $(shell git rev-parse HEAD)
# The app version comes only from VERSION; the build number is X*10000 + Y*100 + Z. Both override the project,
# which Xcode builds read instead, so version-guard keeps the two the same.
# The helper keeps its own CFBundleVersion in NetToysHelper/Info.plist.
VERSION := $(shell cat VERSION)
BUILD_NUMBER := $(shell awk -F. '{print $$1 * 10000 + $$2 * 100 + $$3}' VERSION)
XCODEBUILD := taskpolicy -c utility nice -n 10 xcodebuild -project $(PROJECT) -jobs 4 -derivedDataPath $(DERIVED_DATA) MPT_SOURCE_COMMIT=$(SOURCE_COMMIT) MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER)
LOCAL_ENTITLEMENTS := $(abspath powertoys/Local.entitlements)
PREBUILT_APP ?=
ifeq ($(PREBUILT_APP),)
INSTALL_APP := $(DERIVED_DATA)/Build/Products/Release/MacPowerToys.app
INSTALL_BUILD := build
else
INSTALL_APP := $(PREBUILT_APP)
INSTALL_BUILD :=
endif

# Every build signs the app and helper with Developer ID, the hardened runtime, and no get-task-allow, so the
# signature (and every privacy grant macOS keeps for it) never changes between installs.
# Tests keep the Apple Development identity. ADHOC=1 is for Macs without these identities. Another team can build with
# DEVELOPMENT_TEAM=<team>, but make install, the root helper and releases accept only the default team.
DEVELOPMENT_TEAM := GF57JXJF5A
SIGNING := CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) CODE_SIGN_ENTITLEMENTS=$(LOCAL_ENTITLEMENTS) PROVISIONING_PROFILE_SPECIFIER= ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
TEST_SIGNING := CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) CODE_SIGN_ENTITLEMENTS=$(LOCAL_ENTITLEMENTS) PROVISIONING_PROFILE_SPECIFIER=
ifeq ($(ADHOC),1)
SIGNING := CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=$(LOCAL_ENTITLEMENTS)
TEST_SIGNING := $(SIGNING)
endif
# NOTARIZE=1 also notarizes and staples before install, so macOS offers Touch ID for the helper install.
# It uses the team's App Store Connect API key from ASC_ENV (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH), never the Keychain.
ASC_ENV ?=
NOTARY := . "$(ASC_ENV)" && xcrun notarytool
NOTARY_KEY := --key "$$ASC_KEY_PATH" --key-id "$$ASC_KEY_ID" --issuer "$$ASC_ISSUER_ID"
NOTARY_HINT := Read the log with notarytool log <id> and the key in $(ASC_ENV).
NOTARY_ZIP := $(DERIVED_DATA)/MacPowerToys-notarize.zip

# With PRO_ROOT, the checkout of the optional sources, builds and releases copy them into the ignored
# powertoys/Pro folder and set MPT_PRO for Core/ProPackage.swift.
# Without PRO_ROOT, or with PRO=0, they build the free app.
PRO_ROOT ?=
PRO_SOURCES := $(if $(PRO_ROOT),$(abspath $(PRO_ROOT)/Sources/MacPowerToysPro))
# The Notes strips run in the Pro helper app, which the private checkout builds and embeds in Contents/Helpers.
PRO_AGENT := $(if $(PRO_ROOT),$(abspath $(PRO_ROOT)/Agent))
# "MacPowerToys Pro" (Notes) is its own app in Contents/Helpers.
PRO_HELPERS := Pro
PRO ?= $(if $(PRO_ROOT),1,0)
# release.json names the edition of the published app.
EDITION = $(if $(filter 1,$(PRO)),pro,free)
PRO_COMMIT := $(if $(filter 1,$(PRO)),$(if $(PRO_ROOT),$(shell git -C "$(PRO_ROOT)" rev-parse HEAD)))
XCODEBUILD += MPT_PRO_SOURCE_COMMIT=$(PRO_COMMIT) $(SCM_FLAGS)

# A Pro build never turns into a free one by accident: it stops when PRO_ROOT is wrong, and when a checkout that built
# Pro before has lost it.
pro-root:
	@test "$(PRO)" != 1 || test -n "$(PRO_ROOT)" || (echo "This build needs the Pro sources, and PRO_ROOT is not set. Set it in local.mk or pass PRO_ROOT=<pro checkout>." && exit 1)
	@test "$(PRO)" != 1 || test -d "$(PRO_SOURCES)" || (echo "PRO_ROOT ($(PRO_ROOT)) has no Pro sources: $(PRO_SOURCES) is missing. Correct it in local.mk, or pass PRO=0 to build the free app." && exit 1)
	@test -n "$(PRO_ROOT)" || test "$(origin PRO)" != file || test ! -d powertoys/Pro || \
		(echo "This checkout built Pro before, and PRO_ROOT is not set now. Set it in local.mk, or pass PRO=0 to build the free app." && exit 1)

# make install and make release never drop Pro by accident: a checkout with no PRO_ROOT (an Orca worktree, a clone) must
# say PRO=0.
pro-guard: pro-root
	@test "$(PRO)" = 1 || test "$(origin PRO)" != file || (echo "Refusing to install or release without Pro. Set PRO_ROOT in local.mk or pass PRO_ROOT=<pro checkout>, or pass PRO=0 for the free app on purpose." && exit 1)

PRO_INFO_PLIST := $(abspath $(DERIVED_DATA))/OpenWith-Info.plist

# The Pro checkout may add apps of its own to `make companion`, and apps that the root helper accepts. The build stops
# when its file is missing: a helper built without it would refuse those apps.
PRO_COMPANIONS := $(if $(PRO_ROOT),$(abspath $(PRO_ROOT)/Companions/companions.mk))
ROOT_HELPER_TOOLS := fan
PRIVATE_HELPER_CLIENTS :=
ifeq ($(PRO),1)
-include $(PRO_COMPANIONS)
endif
# NetToysHelper/Info.plist puts this after its own list of apps, so it starts with a space.
XCODEBUILD += MPT_PRIVATE_HELPER_CLIENTS='$(foreach id,$(PRIVATE_HELPER_CLIENTS), or identifier "$(id)")'

pro-sources: pro-root
	@test "$(PRO)" != 1 || test -n "$(PRIVATE_HELPER_CLIENTS)" || (echo "$(PRO_COMPANIONS) was not read. Update the Pro checkout, or pass PRO=1 as an argument." && exit 1)
	@test "$(PRO)" != 1 || { test -n "$(PRO_COMMIT)" && test "$(PRO_SOURCES)" = "$(abspath $(PRO_ROOT)/Sources/MacPowerToysPro)" && test "$(PRO_AGENT)" = "$(abspath $(PRO_ROOT)/Agent)"; } || (echo "Set PRO_ROOT to one Pro checkout for both sources and helper." && exit 1)
	@if [ "$(PRO)" = 1 ]; then rsync -a --delete "$(PRO_SOURCES)/" "$(CURDIR)/powertoys/Pro/"; \
	else rm -rf "$(CURDIR)/powertoys/Pro"; fi

# A Pro build can link one more Swift package into the app: ADDON_PACKAGE is its folder, ADDON_PRODUCT a static library
# product whose module has the same name, and ADDON_CONDITION the compile condition of the code that uses it. Without
# ADDON_PACKAGE, and in a free build, nothing changes.
ADDON_PACKAGE ?=
ADDON_PRODUCT ?=
ADDON_CONDITION ?=
ADDON = $(if $(filter 1,$(PRO)),$(ADDON_PACKAGE))
ADDON_SWIFT = swift build -c release --package-path "$(ADDON_PACKAGE)" --scratch-path "$(abspath $(DERIVED_DATA))/Addon" --arch arm64 --arch x86_64
ADDON_PATH = $(shell $(ADDON_SWIFT) --show-bin-path)
ADDON_SETTINGS = $(if $(ADDON),MPT_ADDON_PATH="$(ADDON_PATH)" MPT_ADDON_SWIFT_FLAGS='-I "$(ADDON_PATH)"' MPT_ADDON_LDFLAGS=-l$(ADDON_PRODUCT) MPT_ADDON_CONDITION=$(ADDON_CONDITION))

addon:
	$(if $(ADDON),$(ADDON_SWIFT) --product $(ADDON_PRODUCT) -q)

pro-info:
	@mkdir -p "$(DERIVED_DATA)"
	@plutil -insert CFBundleURLTypes.1 -json '{"CFBundleURLName":"Web links","CFBundleTypeRole":"Viewer","CFBundleURLSchemes":["http","https"]}' -o "$(PRO_INFO_PLIST)" powertoys/Info.plist
	@plutil -insert CFBundleURLTypes.2 -json '{"CFBundleURLName":"Mail links","CFBundleTypeRole":"Viewer","CFBundleURLSchemes":["mailto"]}' "$(PRO_INFO_PLIST)"
	@plutil -insert CFBundleDocumentTypes -json '[{"CFBundleTypeName":"Web document","CFBundleTypeRole":"Viewer","LSItemContentTypes":["public.html","public.xhtml","public.svg-image","org.ietf.mhtml"],"LSHandlerRank":"Alternate"}]' "$(PRO_INFO_PLIST)"
	@# macOS itself does not know MHTML; browsers bring the type.
	@plutil -insert UTImportedTypeDeclarations -json '[{"UTTypeIdentifier":"org.ietf.mhtml","UTTypeDescription":"MIME HTML document","UTTypeConformsTo":["public.data","public.content"],"UTTypeTagSpecification":{"public.filename-extension":["mht","mhtml"],"public.mime-type":["multipart/related","application/x-mimearchive"]}}]' "$(PRO_INFO_PLIST)"

# Only companions that use the root helper need its launch daemon.
NO_ROOT_HELPER := EXCLUDED_SOURCE_FILE_NAMES="com.surajmandal.macpowertoys.helper com.surajmandal.macpowertoys.nettoys-neighbor.plist"

# Without this, a Mac without the certificate fails late with an Xcode message that names no fix.
signing-guard:
	@test "$(ADHOC)" = 1 || security find-identity -v -p codesigning | grep -q "Developer ID Application: .*($(DEVELOPMENT_TEAM))" || (echo "No Developer ID certificate of team $(DEVELOPMENT_TEAM) on this Mac. Run make build ADHOC=1, or pass DEVELOPMENT_TEAM=<your team>." && exit 1)

version-guard:
	@sh scripts/test-check-version.sh >/dev/null
	@sh scripts/check-version.sh

# Every tool icon that the app, the readme and the site show. A bad one fails the build with the command that fixes it.
icon-guard: pro-sources
	@zsh scripts/test_icon_edges.zsh
	@swift scripts/icon_edges.swift check $$(find powertoys -path '*Logo*.imageset/icon.png') site/public/assets/tools/*.webp \
		site/public/assets/home/i_*.webp site/public/assets/home/p_*.webp site/public/assets/home/app.webp site/public/assets/home/install/icon.webp

# The README cover must show the app of this release: scripts/check_readme_cover.mjs says which tile is older than its screen.
readme-cover-guard:
	@node --test scripts/test_check_readme_cover.mjs >/dev/null || (echo "scripts/test_check_readme_cover.mjs failed." && exit 1)
	@node scripts/check_readme_cover.mjs --pro "$(PRO_ROOT)"

build: version-guard signing-guard icon-guard addon
	$(if $(filter 1,$(PRO)),$(MAKE) pro-info)
	@rm -rf "$(DERIVED_DATA)/Build/Products/Release/MacPowerToys.app" # Xcode keeps files that embed.zsh added earlier
	$(XCODEBUILD) -scheme $(SCHEME) -configuration Release $(SIGNING) $(NO_ROOT_HELPER) $(ADDON_SETTINGS) $(if $(filter 1,$(PRO)),MPT_PRO_CONDITION=MPT_PRO MPT_HOST_INFO_PLIST="$(PRO_INFO_PLIST)") build
	@zsh scripts/clean_app_icon.zsh "$(DERIVED_DATA)/Build/Products/Release/MacPowerToys.app" powertoys/AppIcon.icon
	@if [ "$(PRO)" = 1 ]; then zsh "$(PRO_AGENT)/embed.zsh" "$(DERIVED_DATA)/Build/Products/Release/MacPowerToys.app" \
		"$(CURDIR)/$(PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$(DERIVED_DATA)/ProAgent"; fi

# make dev: the app for trying a change on this Mac. It builds only the changed files, for this Mac's processor, and leaves
# out the release checks and Apple's time stamp. Never publish it: make install and make release build everything again.
DEV_ARCH ?= $(shell uname -m)
dev: signing-guard pro-sources addon
	$(if $(filter 1,$(PRO)),@$(MAKE) --no-print-directory pro-info)
	$(XCODEBUILD) -scheme $(SCHEME) -configuration Release $(SIGNING) OTHER_CODE_SIGN_FLAGS=--timestamp=none $(NO_ROOT_HELPER) $(ADDON_SETTINGS) \
		ARCHS=$(DEV_ARCH) ONLY_ACTIVE_ARCH=YES SWIFT_COMPILATION_MODE=incremental DEBUG_INFORMATION_FORMAT=dwarf -quiet \
		$(if $(filter 1,$(PRO)),MPT_PRO_CONDITION=MPT_PRO MPT_HOST_INFO_PLIST="$(PRO_INFO_PLIST)") build

# make companion TOOL=portman: one tool as its own signed app next to MacPowerToys.app in the Release products
# (powertoys/Core/Companion.swift). All but Event Viewer need the Pro checkout.
COMPANION_portman := Portman
COMPANION_fan := Fans
COMPANION_logs := Event Viewer
COMPANION_system-control := System Control
COMPANION_NAME = $(COMPANION_$(TOOL))
# The name people see, where it is not the file name: a renamed .app would leave its old copy in /Applications on update.
LABEL_system-control := System Stats
COMPANION_LABEL = $(or $(LABEL_$(TOOL)),$(COMPANION_NAME))
# The end of its bundle ID, where it is not the tool ID.
COMPANION_ID = $(or $(COMPANION_ID_$(TOOL)),$(TOOL))
COMPANION_ICON = $(or $(COMPANION_ICON_$(TOOL)),powertoys/CompanionIcons/AppIcon-$(TOOL).icon)
COMPANION_APP = $(DERIVED_DATA)/Build/Products/Release/$(COMPANION_NAME).app
COMPANION_INFO = $(abspath $(DERIVED_DATA))/Companion-Info.plist

companion: PRO = $(if $(filter logs,$(TOOL)),0,1)
companion: icon-guard addon
	@test -n "$(COMPANION_NAME)" || (echo "TOOL must be portman, fan, logs, system-control or a tool that the Pro checkout adds." && exit 1)
	@zsh scripts/companion.zsh "$(TOOL)" "$(COMPANION_LABEL)" "$(COMPANION_INFO)" "$(if $(filter $(ROOT_HELPER_TOOLS),$(TOOL)),1)" "$(COMPANION_PLIST_$(TOOL))"
	@rm -rf "$(COMPANION_APP)"
	$(XCODEBUILD) -scheme $(SCHEME) -configuration Release $(SIGNING) $(ADDON_SETTINGS) MPT_EXTRAS_CONDITION=MPT_EXTRAS MPT_HOST_INFO_PLIST="$(COMPANION_INFO)" \
		MPT_APP_NAME="$(COMPANION_NAME)" MPT_APP_LABEL="$(COMPANION_LABEL)" MPT_DEMO_BUNDLE_SUFFIX=.$(COMPANION_ID) $(if $(filter 1,$(PRO)),MPT_PRO_CONDITION=MPT_PRO) \
		ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon-$(TOOL)" $(if $(filter $(ROOT_HELPER_TOOLS),$(TOOL)),,$(NO_ROOT_HELPER)) build
	@test -f "$(COMPANION_APP)/Contents/Resources/AppIcon-$(TOOL).icns" || (echo "$(COMPANION_NAME) has no icon of its own: add $(COMPANION_ICON)." && exit 1)
	@zsh scripts/clean_app_icon.zsh "$(COMPANION_APP)" "$(COMPANION_ICON)"
	@if [ "$(COMPANION_EMBEDS_$(TOOL))" = 1 ]; then zsh "$(PRO_AGENT)/embed.zsh" "$(COMPANION_APP)" \
		"$(CURDIR)/$(PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$(DERIVED_DATA)/ProAgent"; fi
	@codesign --verify --deep --strict -R='identifier "com.surajmandal.macpowertoys.$(COMPANION_ID)" and anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$(COMPANION_APP)"

# Test builds sync powertoys/Pro too: a copy left by an older build, compiled without MPT_PRO, broke them. They also hold
# the tools that ship as their own apps (Core/Companion.swift).
TEST_PRO := MPT_EXTRAS_CONDITION=MPT_EXTRAS $(if $(filter 1,$(PRO)),MPT_PRO_CONDITION=MPT_PRO)

build-for-testing: pro-sources addon
	$(XCODEBUILD) -scheme $(TEST_SCHEME) -configuration Debug CODE_SIGNING_ALLOWED=NO $(TEST_PRO) $(ADDON_SETTINGS) build-for-testing

# make props: seeded property tests on the app's pure logic, host-less (no app launch, no windows), a few seconds.
# PROPS_SEED and PROPS_RUNS change the seed and the run count.
props:
	PRO_ROOT="$(abspath $(PRO_ROOT))" swift test --package-path PropertyTests

# A routine PR runs only the tests of the tools it touches, such as TEST_ARGS=-only-testing:powertoysTests/PortmanTests.
# The full suite runs for a release.
test: pro-sources addon
	@test "$(TEST_SESSION)" = "isolated" || (echo "Xcode tests launch MacPowerToys on the desktop. Use make build-for-testing here; run TEST_SESSION=isolated make test in a separate macOS account or VM." && exit 1)
	$(XCODEBUILD) -scheme $(TEST_SCHEME) test -destination 'platform=macOS' -parallel-testing-enabled NO $(TEST_ARGS) -skip-testing:powertoysUITests $(TEST_SIGNING) $(TEST_PRO) $(ADDON_SETTINGS)

# make demo: "MacPowerToys Demo" for site captures. Fake data, every side effect stubbed, its own bundle id,
# data folder, and URL schemes. MPT_DEMO is set only here, so the shipped build carries none of the demo code.
DEMO_DERIVED_DATA ?= $(CURDIR)/build/DemoDerivedData
DEMO_APP := $(DEMO_DERIVED_DATA)/Build/Products/Release/MacPowerToys Demo.app

demo: PRO = 0
demo: pro-sources
	taskpolicy -c utility nice -n 10 xcodebuild -project $(PROJECT) -jobs 4 -derivedDataPath "$(DEMO_DERIVED_DATA)" MPT_SOURCE_COMMIT=$(SOURCE_COMMIT) \
		-scheme $(SCHEME) -configuration Release $(SIGNING) MPT_DEMO_CONDITION=MPT_DEMO MPT_EXTRAS_CONDITION=MPT_EXTRAS MPT_DEMO_BUNDLE_SUFFIX=.demo 'MPT_DEMO_NAME_SUFFIX= Demo' build
	zsh scripts/demo-safety.sh "$(DEMO_APP)"

raycast-assets:
	PRO_ROOT="$(abspath $(PRO_ROOT))" sh raycast/sync-icons.sh

raycast: raycast-assets
	@command -v npm >/dev/null || (echo "The Raycast extension needs Node. Install it, or pass RAYCAST=0 to install only the app." && exit 1)
	npm --prefix raycast ci
	npm --prefix raycast run lint
	npm --prefix raycast run build

raycast-install: raycast
	sh raycast/reload-local.sh

# embed.zsh resolves the helper's dependencies from the host's exact pins, rewriting Agent/Package.resolved.
check-pro-source: pro-root
	@if [ "$(PRO)" = 1 ]; then \
		changes=$$(git -C "$(PRO_ROOT)" status --porcelain -- Sources Agent ':!Agent/Package.resolved') && \
		test -z "$$changes" && test "$(PRO_COMMIT)" = "$$(git -C "$(PRO_ROOT)" rev-parse HEAD)" || \
		{ echo "Pro sources changed. Commit them and rebuild from the intended PRO_ROOT."; exit 1; }; fi

install-preflight: pro-guard check-pro-source pro-sources
	@zsh scripts/test-pro-guard.sh
	@test "$(ALLOW_INSTALL)" = "1" || (echo "Refusing to install. Re-run with ALLOW_INSTALL=1 after all RSync UI transfers finish." && exit 1)
	@test -z "$$(git status --porcelain)" || (echo "Refusing to install from a dirty worktree. Commit the complete source state first." && exit 1)
	@zsh scripts/live-transfers.sh
	@zsh scripts/test-check-install-stops-app.sh
	@zsh scripts/test-notarize-restore.sh
	@zsh scripts/test-check-relaunch-pitfalls.sh
	@zsh scripts/test_check_sold_app.zsh
	@zsh scripts/check-relaunch-pitfalls.sh
	@out=$$(zsh scripts/demo-safety.sh 2>&1) || (echo "$$out" | grep -v '^ok ' && exit 1)
ifeq ($(NOTARIZE),1)
	@($(NOTARY) history $(NOTARY_KEY)) >/dev/null 2>&1 || (echo "Notarization needs a working App Store Connect key in ASC_ENV ($(or $(ASC_ENV),not set; see local.mk))." && exit 1)
endif

verify-app:
	@$(MAKE) check-pro-source PRO_COMMIT="$(PRO_COMMIT)"
	@test -z "$$(git status --porcelain)" || (echo "Refusing to install because the worktree changed during the build." && exit 1)
	@CURRENT_COMMIT="$$(git rev-parse HEAD)"; BUILT_COMMIT="$$(plutil -extract MPTSourceCommit raw "$(INSTALL_APP)/Contents/Info.plist" 2>/dev/null)"; test "$(SOURCE_COMMIT)" = "$$CURRENT_COMMIT" && test "$$BUILT_COMMIT" = "$$CURRENT_COMMIT" || (echo "Refusing to install a stale build. Re-run make install from the current HEAD." && exit 1)
	@codesign --verify --deep --strict "$(INSTALL_APP)"
	@test "$$(plutil -extract MPTProSourceCommit raw "$(INSTALL_APP)/Contents/Info.plist")" = "$(PRO_COMMIT)" || (echo "Wrong Pro revision in app. Rebuild with the intended PRO_ROOT." && exit 1)
	@if [ "$(PRO)" = 1 ]; then for helper in $(PRO_HELPERS); do \
		bundle="$(INSTALL_APP)/Contents/Helpers/MacPowerToys $$helper.app"; info="$$bundle/Contents/Info.plist"; \
		test -d "$$bundle" || { echo "Refusing to install a Pro build without Contents/Helpers/MacPowerToys $$helper.app."; exit 1; }; \
		test "$$(plutil -extract MPTSourceCommit raw "$$info")" = "$(SOURCE_COMMIT)" && \
		test "$$(plutil -extract MPTProSourceCommit raw "$$info")" = "$(PRO_COMMIT)" || \
		{ echo "Stale $$helper helper. Rebuild with the intended PRO_ROOT."; exit 1; }; \
		codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$$bundle" || exit 1; done; fi
	@! strings "$(INSTALL_APP)/Contents/MacOS/MacPowerToys" | grep -q 'macpowertoys\.demo' || (echo "Refusing to install a build that contains demo code." && exit 1)
	@test "$$(codesign -dv --verbose=4 "$(INSTALL_APP)" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "GF57JXJF5A" || (echo "Refusing to install an app without the configured signing team." && exit 1)
	@codesign --verify --strict -R='identifier "com.surajmandal.macpowertoys" and anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$(INSTALL_APP)" || (echo "Refusing to install an app that is not signed as com.surajmandal.macpowertoys." && exit 1)
	@zsh scripts/check-sold-app.zsh "$(INSTALL_APP)" "$(PRIVATE_APP_MARKS)"
ifneq ($(ADHOC),1)
	@codesign -dv --verbose=4 "$(INSTALL_APP)" 2>&1 | grep -q '^Authority=Developer ID Application' || (echo "Refusing to install an app without a Developer ID signature; a new identity drops every privacy grant." && exit 1)
endif

notarize-app:
	ditto -c -k --keepParent "$(INSTALL_APP)" "$(NOTARY_ZIP)"
	($(NOTARY) submit "$(NOTARY_ZIP)" $(NOTARY_KEY) --wait) 2>&1 | tee "$(NOTARY_ZIP).log"; grep -q 'status: Accepted' "$(NOTARY_ZIP).log" || (echo "Notarization was not accepted. $(NOTARY_HINT)" && exit 1)
	@# Another build into the same DerivedData can clear the app while Apple answers: put the submitted app back.
	test -d "$(INSTALL_APP)" || ditto -x -k "$(NOTARY_ZIP)" "$$(dirname "$(INSTALL_APP)")"
	xcrun stapler staple "$(INSTALL_APP)"
	xcrun stapler validate "$(INSTALL_APP)"
	rm -f "$(NOTARY_ZIP)" "$(NOTARY_ZIP).log"

# RAYCAST=0 leaves the Raycast extension alone.
RAYCAST ?= 1

install: $(if $(filter 0,$(RAYCAST)),,raycast-assets) install-preflight $(if $(filter 0,$(RAYCAST)),,raycast-install) $(INSTALL_BUILD) verify-app $(if $(filter 1,$(NOTARIZE)),notarize-app)
	@zsh scripts/stop-installed-app.sh
	@! pgrep -f '^/Applications/MacPowerToys.app/Contents/MacOS/MacPowerToys( .*)?$$' >/dev/null || (echo "Refusing to replace the running installed MacPowerToys app." && exit 1)
	@zsh scripts/swap-installed-app.sh "$(INSTALL_APP)"

# make install-companion TOOL=fan: builds one separate app, notarizes it with NOTARIZE=1, replaces the installed copy and
# restarts it when it ran, so no old copy keeps running beside the new one.
install-companion: pro-guard check-pro-source
	@test "$(ALLOW_INSTALL)" = "1" || (echo "Refusing to install. Re-run with ALLOW_INSTALL=1." && exit 1)
	@test -z "$$(git status --porcelain)" || (echo "Refusing to install from a dirty worktree. Commit the complete source state first." && exit 1)
	@$(MAKE) companion TOOL="$(TOOL)" PRO_ROOT="$(PRO_ROOT)"
	$(if $(filter 1,$(NOTARIZE)),@$(MAKE) notarize-app INSTALL_APP="$(COMPANION_APP)")
	@zsh scripts/install_companion.zsh "$(COMPANION_APP)" "$(COMPANION_HOOK_$(TOOL))"

# make notes: puts a new Notes helper in the installed app in seconds, with no app rebuild or restart. The running
# helper saves and ProAgent starts the new one. A change to the app's own code (or to ProAgent) still needs make install.
notes:
	@test -f "$(PRO_AGENT)/update-installed.zsh" || (echo "No Pro helper at $(PRO_AGENT). Pass PRO_ROOT=<pro checkout>." && exit 1)
	@zsh "$(PRO_AGENT)/update-installed.zsh" "$(CURDIR)"

# make release: a notarized, stapled MacPowerToys-<version>.dmg and its .sha256 in RELEASE_DIR, built from a clean HEAD.
# hdiutil create sometimes fails with "Resource busy" right after the copy, so it gets three tries.
RELEASE_DIR ?= $(CURDIR)/release
# Only drafts accept uploads. Verify all three files before publishing or resuming registration.
# Without these two paths, the release still builds its DMG but uploads no crash symbols and publishes nothing; it says so.
IC_KEYS ?=
RELEASE_BACKEND ?=

release-preflight: pro-guard
	@test "$(ADHOC)" != "1" || (echo "A release needs the Developer ID signature, not ADHOC=1." && exit 1)
	@test -z "$(PREBUILT_APP)" || (echo "A release builds its own app; drop PREBUILT_APP." && exit 1)
	@test -z "$$(git status --porcelain)" || (echo "Refusing to release from a dirty worktree. Commit the complete source state first." && exit 1)
	@git tag --points-at HEAD | grep -qx "v$(VERSION)" || (echo "Release only from the tag v$(VERSION)." && exit 1)
	@($(NOTARY) history $(NOTARY_KEY)) >/dev/null 2>&1 || (echo "Notarization needs a working App Store Connect key in ASC_ENV ($(or $(ASC_ENV),not set; see local.mk))." && exit 1)

release: release-preflight readme-cover-guard build verify-app notarize-app
	@set -e; \
	VERSION="$$(plutil -extract CFBundleShortVersionString raw "$(INSTALL_APP)/Contents/Info.plist")"; \
	test "$$VERSION" = "$(VERSION)" || { echo "The app version must match the release tag v$(VERSION)."; exit 1; }; \
	DMG="$(RELEASE_DIR)/MacPowerToys-$$VERSION.dmg"; \
	IDENTITY="$$(codesign -dv --verbose=4 "$(INSTALL_APP)" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')"; \
	mkdir -p "$(DERIVED_DATA)" "$(RELEASE_DIR)"; rm -f "$$DMG" "$$DMG.sha256"; \
	STAGE="$$(mktemp -d "$(DERIVED_DATA)/dmg-stage.XXXXXX")"; MOUNT=; \
	trap 'test -z "$$MOUNT" || hdiutil detach -quiet "$$MOUNT" 2>/dev/null || true; case "$$STAGE" in "$(DERIVED_DATA)"/dmg-stage.??????) rm -rf "$$STAGE";; esac' EXIT; \
	ditto "$(INSTALL_APP)" "$$STAGE/MacPowerToys.app"; \
	ln -s /Applications "$$STAGE/Applications"; \
	for try in 1 2 3; do hdiutil create -volname MacPowerToys -srcfolder "$$STAGE" -format UDZO -ov "$$DMG" && break; test $$try -lt 3; sleep 5; done; \
	MOUNT="$$(hdiutil attach -readonly -nobrowse -noautoopen "$$DMG" | awk -F'\t' '/\/Volumes\//{print $$NF}')"; test -d "$$MOUNT"; \
	test "$$(ls -A "$$MOUNT" | tr '\n' ' ')" = "Applications MacPowerToys.app " && test "$$(readlink "$$MOUNT/Applications")" = /Applications \
		|| (echo "The DMG must hold only MacPowerToys.app and the Applications link; it holds: $$(ls -A "$$MOUNT" | tr '\n' ' ')" && exit 1); \
	hdiutil detach -quiet "$$MOUNT"; MOUNT=; \
	codesign --sign "$$IDENTITY" --timestamp "$$DMG"; \
	($(NOTARY) submit "$$DMG" $(NOTARY_KEY) --wait) 2>&1 | tee "$$DMG.log"; \
	grep -q 'status: Accepted' "$$DMG.log" || (echo "The DMG was not notarized. $(NOTARY_HINT)" && exit 1); \
	rm -f "$$DMG.log"; \
	xcrun stapler staple "$$DMG"; \
	xcrun stapler validate "$$DMG"; \
	spctl -a -vv -t open --context context:primary-signature "$$DMG"; \
	DSYM="$(INSTALL_APP).dSYM"; KEYS="$(IC_KEYS)"; \
	if [ -d "$$DSYM" ] && { [ -n "$${IC_SECRET_KEY:-}" ] || [ -r "$$KEYS" ]; }; then \
		KEY="$${IC_SECRET_KEY:-$$(jq -er '.macpowertoys // empty' "$$KEYS" 2>/dev/null)}" && \
			[ -n "$$KEY" ] && \
			INDIECRUMB_SECRET_KEY="$$KEY" timeout -k 5s 60s zsh "$(RELEASE_BACKEND)/scripts/upload-symbols.zsh" "$$DSYM" 2>/dev/null || \
			echo "warning: symbol upload failed (continuing release)"; \
	else echo "warning: no crash symbols uploaded. Set IC_SECRET_KEY, or IC_KEYS to the key file ($$KEYS)."; fi; \
	cd "$(RELEASE_DIR)"; \
	sh "$(CURDIR)/scripts/release_upload.sh" "$$VERSION" $(EDITION) "$(RELEASE_BACKEND)" $(BUILD_NUMBER)

.PHONY: version-guard signing-guard icon-guard readme-cover-guard pro-root pro-guard pro-sources addon pro-info build dev companion build-for-testing props test demo raycast-assets raycast raycast-install install install-companion install-preflight notes verify-app notarize-app release release-preflight
