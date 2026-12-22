# Steam Controller iOS tweak — build without an Xcode project.
#
#   make            the tweak for a real device        build/ios/SCTweak.dylib
#   make testapp    the test app for a real device     build/ios/SCTestApp.ipa (unsigned)
#   make sim        tweak + test app for the simulator build/sim/
#   make probe      macOS command-line probe           build/mac/scprobe
#   make test       unit tests (run on the Mac)
#   make sim-test   end-to-end test in a booted simulator, no hardware needed
#   make editor-test  there too: every page of the settings editor (about 7 minutes)
#   make clean
#
# Xcode is used directly, wherever xcode-select happens to point.

DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

MIN_IOS := 15.0
MIN_MAC := 12.0
WARNINGS := -Wall -Wextra -Wno-unused-parameter
CFLAGS_COMMON := -fobjc-arc -fvisibility=hidden $(WARNINGS) -O2 -g -Isrc

# The editor for the settings is part of the test app and of the tweak (its floating menu).
# In the tweak its classes have other names: see Editor/SCEditorNames.h.
EDITOR_SRCS := $(wildcard Editor/*.m) src/SCSteamLayout.c
CORE_SRCS   := src/SCProtocol.c src/SCMath.c src/SCLayout.c src/SCProfile.c src/SCEngine.c src/SCLog.m src/SCConfig.m src/SCCore.m
TWEAK_SRCS  := $(CORE_SRCS) src/SCBLE.m src/SCGameController.m src/SCMotion.m src/SCHaptics.m src/SCSynthetic.m \
               src/SCOverlay.m src/SCTweak.m $(EDITOR_SRCS)
TWEAK_FLAGS := -DSC_IN_TWEAK -IEditor
HEADERS     := $(wildcard src/*.h Editor/*.h)

TWEAK_FRAMEWORKS := -framework Foundation -framework UIKit -framework CoreBluetooth -framework GameController \
                    -framework CoreMotion -framework CoreHaptics -framework QuartzCore -framework CoreGraphics
APP_FRAMEWORKS   := -framework Foundation -framework UIKit -framework GameController \
                    -framework CoreMotion -framework QuartzCore -framework CoreGraphics

# LiveContainer appends load commands to a tweak when it is imported and to a guest app when
# it is first run, without checking for room. Leave plenty of header space for both.
DYLIB_LDFLAGS := -dynamiclib -install_name @rpath/SCTweak.dylib -Wl,-headerpad,0x1000
APP_LDFLAGS   := -Wl,-headerpad,0x1000

IOS_CC := xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=$(MIN_IOS)
SIM_CC := xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=$(MIN_IOS)
MAC_CC := xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=$(MIN_MAC)

.PHONY: all ios testapp sim probe test sim-test editor-test clean
all: ios

ios: build/ios/SCTweak.dylib
testapp: build/ios/SCTestApp.ipa
sim: build/sim/SCTweak.dylib build/sim/SCTestApp.app/SCTestApp build/sim/EditorWalk.dylib
probe: build/mac/scprobe

# Dylibs get passed on, and debug symbols name the folders of the Mac they were made on. For
# reading crash logs they are in the .dSYM next to it.
build/ios/SCTweak.dylib: $(TWEAK_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(IOS_CC) $(CFLAGS_COMMON) $(TWEAK_FLAGS) $(DYLIB_LDFLAGS) $(TWEAK_FRAMEWORKS) -o $@ $(TWEAK_SRCS)
	xcrun strip -S $@
	codesign -f -s - $@

build/sim/SCTweak.dylib: $(TWEAK_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(SIM_CC) $(CFLAGS_COMMON) $(TWEAK_FLAGS) $(DYLIB_LDFLAGS) $(TWEAK_FRAMEWORKS) -o $@ $(TWEAK_SRCS)
	xcrun strip -S $@
	codesign -f -s - $@

# The app carries the tweak as built (SCTweak.template), which its settings screen copies
# with the chosen settings written into it.
APP_SRCS  := TestApp/main.m TestApp/SCSettingsViewController.m TestApp/SCDylibMaker.m $(EDITOR_SRCS) src/SCLayout.c src/SCProfile.c src/SCEngine.c src/SCMath.c
APP_DEPS  := $(APP_SRCS) $(wildcard TestApp/*.h) $(HEADERS) TestApp/Info.plist TestApp/zh-Hans.lproj/InfoPlist.strings
APP_FLAGS := -fobjc-arc $(WARNINGS) -O2 -Isrc -IEditor

build/ios/SCTestApp.app/SCTestApp: $(APP_DEPS) build/ios/SCTweak.dylib
	@mkdir -p $(@D)
	$(IOS_CC) $(APP_FLAGS) $(APP_LDFLAGS) $(APP_FRAMEWORKS) -framework UniformTypeIdentifiers -framework CoreHaptics -o $@ $(APP_SRCS)
	cp TestApp/Info.plist $(@D)/Info.plist
	cp -R TestApp/zh-Hans.lproj $(@D)/
	cp build/ios/SCTweak.dylib $(@D)/SCTweak.template
	codesign -f -s - $(@D)

# Unsigned on purpose: LiveContainer and SideStore sign what they install.
build/ios/SCTestApp.ipa: build/ios/SCTestApp.app/SCTestApp
	rm -rf build/ios/Payload $@
	mkdir -p build/ios/Payload
	cp -R build/ios/SCTestApp.app build/ios/Payload/
	cd build/ios && zip -qry SCTestApp.ipa Payload && rm -rf Payload

build/sim/SCTestApp.app/SCTestApp: $(APP_DEPS) build/sim/SCTweak.dylib
	@mkdir -p $(@D)
	$(SIM_CC) $(APP_FLAGS) $(APP_LDFLAGS) $(APP_FRAMEWORKS) -framework UniformTypeIdentifiers -framework CoreHaptics -o $@ $(APP_SRCS)
	cp TestApp/Info.plist $(@D)/Info.plist
	cp -R TestApp/zh-Hans.lproj $(@D)/
	cp build/sim/SCTweak.dylib $(@D)/SCTweak.template
	/usr/libexec/PlistBuddy -c "Set :CFBundleSupportedPlatforms:0 iPhoneSimulator" $(@D)/Info.plist
	codesign -f -s - $(@D)

# Opens every page of the editor and looks it over, or uses the floating menu; injected by
# the simulator test.
WALK_SRCS := tests/editor_walk.m tests/overlay_walk.m Editor/SCLanguage.m src/SCLayout.c src/SCProfile.c
build/sim/EditorWalk.dylib: $(WALK_SRCS) tests/walk.h tests/steam_layout.h $(HEADERS)
	@mkdir -p $(@D)
	$(SIM_CC) $(CFLAGS_COMMON) -IEditor -dynamiclib -framework Foundation -framework UIKit -framework CoreGraphics -framework GameController -o $@ $(WALK_SRCS)
	codesign -f -s - $@

# The probe links the same Bluetooth and protocol code as the tweak, so what works here
# works there. The embedded Info.plist carries the Bluetooth usage string macOS asks for.
build/mac/scprobe: tools/scprobe.m tools/scprobe-Info.plist $(CORE_SRCS) src/SCBLE.m $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) $(CFLAGS_COMMON) -framework Foundation -framework CoreBluetooth \
		-Wl,-sectcreate,__TEXT,__info_plist,tools/scprobe-Info.plist \
		-o $@ tools/scprobe.m $(CORE_SRCS) src/SCBLE.m
	codesign -f -s - $@

build/mac/unit_tests: tests/unit_tests.c src/SCProtocol.c src/SCMath.c src/SCProtocol.h src/SCMath.h
	@mkdir -p $(@D)
	$(MAC_CC) $(WARNINGS) -Werror -O1 -Isrc -o $@ tests/unit_tests.c src/SCProtocol.c src/SCMath.c

# What a layout says and what the engine makes of it, with the sanitizers watching.
ENGINE_TEST_SRCS := tests/engine_tests.c src/SCEngine.c src/SCLayout.c src/SCProfile.c src/SCMath.c
build/mac/engine_tests: $(ENGINE_TEST_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) $(WARNINGS) -Werror -O1 -g -fsanitize=address,undefined -Isrc -o $@ $(ENGINE_TEST_SRCS)

# What becomes of a layout from Steam, with the sanitizers watching.
STEAM_TEST_SRCS := tests/steam_tests.c src/SCSteamLayout.c src/SCLayout.c src/SCProfile.c
build/mac/steam_tests: $(STEAM_TEST_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) $(WARNINGS) -Werror -O1 -g -fsanitize=address,undefined -Isrc -o $@ $(STEAM_TEST_SRCS)

# The real SCCore.m with the log, the config and the neighbouring modules stubbed out.
CORE_TEST_SRCS := tests/core_tests.m src/SCCore.m src/SCProtocol.c src/SCMath.c src/SCLayout.c src/SCProfile.c src/SCEngine.c
build/mac/core_tests: $(CORE_TEST_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -framework Foundation -o $@ $(CORE_TEST_SRCS)

# The settings as a player edits them, their names on the screen, and the configured copy of
# the tweak, against the device builds.
SETTINGS_TEST_SRCS := tests/settings_tests.m Editor/SCTweakSettings.m Editor/SCLayoutTitles.m Editor/SCLanguage.m TestApp/SCDylibMaker.m src/SCLayout.c src/SCProfile.c src/SCSteamLayout.c
build/mac/settings_tests: $(SETTINGS_TEST_SRCS) tests/steam_layout.h TestApp/SCDylibMaker.h $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -IEditor -ITestApp -framework Foundation -o $@ $(SETTINGS_TEST_SRCS)

# The real SCConfig.m with files on the disk, against the editor's settings.
CONFIG_TEST_SRCS := tests/config_tests.m src/SCConfig.m Editor/SCTweakSettings.m Editor/SCLanguage.m src/SCLayout.c src/SCProfile.c
build/mac/config_tests: $(CONFIG_TEST_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -IEditor -framework Foundation -o $@ $(CONFIG_TEST_SRCS)

# The real SCHaptics.m with real CoreHaptics patterns, the Bluetooth link stubbed out.
build/mac/haptics_tests: tests/haptics_tests.m src/SCHaptics.m src/SCMath.c src/SCProtocol.c $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -framework Foundation -framework CoreHaptics -framework GameController -o $@ \
		tests/haptics_tests.m src/SCHaptics.m src/SCMath.c src/SCProtocol.c

test: build/mac/unit_tests build/mac/engine_tests build/mac/steam_tests build/mac/core_tests build/mac/haptics_tests build/mac/config_tests \
      build/mac/settings_tests build/ios/SCTweak.dylib build/ios/SCTestApp.app/SCTestApp
	./build/mac/unit_tests
	./build/mac/engine_tests
	./build/mac/steam_tests
	./build/mac/core_tests
	./build/mac/haptics_tests
	./build/mac/config_tests
	./build/mac/settings_tests build/ios/SCTweak.dylib build/ios/SCTestApp.app/SCTestApp

sim-test: sim
	./scripts/sim_test.sh

editor-test: sim
	./scripts/sim_test.sh editor editor-game

clean:
	rm -rf build/ios build/sim build/mac
