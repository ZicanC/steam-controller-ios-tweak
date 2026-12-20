# Steam Controller iOS tweak — build without an Xcode project.
#
#   make            the tweak for a real device        build/ios/SCTweak.dylib
#   make testapp    the test app for a real device     build/ios/SCTestApp.ipa (unsigned)
#   make sim        tweak + test app for the simulator build/sim/
#   make probe      macOS command-line probe           build/mac/scprobe
#   make test       unit tests (run on the Mac)
#   make sim-test   end-to-end test in a booted simulator, no hardware needed
#   make clean
#
# Xcode is used directly, wherever xcode-select happens to point.

DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

MIN_IOS := 15.0
MIN_MAC := 12.0
WARNINGS := -Wall -Wextra -Wno-unused-parameter
CFLAGS_COMMON := -fobjc-arc -fvisibility=hidden $(WARNINGS) -O2 -g -Isrc

CORE_SRCS  := src/SCProtocol.c src/SCMath.c src/SCLog.m src/SCConfig.m src/SCCore.m
TWEAK_SRCS := $(CORE_SRCS) src/SCBLE.m src/SCGameController.m src/SCMotion.m src/SCHaptics.m src/SCSynthetic.m src/SCTweak.m
HEADERS    := $(wildcard src/*.h)

TWEAK_FRAMEWORKS := -framework Foundation -framework UIKit -framework CoreBluetooth \
                    -framework GameController -framework CoreMotion -framework CoreHaptics
APP_FRAMEWORKS   := -framework Foundation -framework UIKit -framework GameController \
                    -framework CoreMotion -framework QuartzCore -framework CoreGraphics

# LiveContainer appends load commands to a tweak when it is imported and to a guest app when
# it is first run, without checking for room. Leave plenty of header space for both.
DYLIB_LDFLAGS := -dynamiclib -install_name @rpath/SCTweak.dylib -Wl,-headerpad,0x1000
APP_LDFLAGS   := -Wl,-headerpad,0x1000

IOS_CC := xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=$(MIN_IOS)
SIM_CC := xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=$(MIN_IOS)
MAC_CC := xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=$(MIN_MAC)

.PHONY: all ios testapp sim probe test sim-test clean
all: ios

ios: build/ios/SCTweak.dylib
testapp: build/ios/SCTestApp.ipa
sim: build/sim/SCTweak.dylib build/sim/SCTestApp.app/SCTestApp
probe: build/mac/scprobe

build/ios/SCTweak.dylib: $(TWEAK_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(IOS_CC) $(CFLAGS_COMMON) $(DYLIB_LDFLAGS) $(TWEAK_FRAMEWORKS) -o $@ $(TWEAK_SRCS)
	codesign -f -s - $@

build/sim/SCTweak.dylib: $(TWEAK_SRCS) $(HEADERS)
	@mkdir -p $(@D)
	$(SIM_CC) $(CFLAGS_COMMON) $(DYLIB_LDFLAGS) $(TWEAK_FRAMEWORKS) -o $@ $(TWEAK_SRCS)
	codesign -f -s - $@

# The app carries the tweak as built (SCTweak.template), which its settings screen copies
# with the chosen settings written into it.
APP_SRCS := TestApp/main.m TestApp/SCSettingsViewController.m TestApp/SCTweakSettings.m
APP_DEPS := $(APP_SRCS) TestApp/SCSettingsViewController.h TestApp/SCTweakSettings.h src/SCEmbeddedSettings.h TestApp/Info.plist

build/ios/SCTestApp.app/SCTestApp: $(APP_DEPS) build/ios/SCTweak.dylib
	@mkdir -p $(@D)
	$(IOS_CC) -fobjc-arc $(WARNINGS) -O2 $(APP_LDFLAGS) $(APP_FRAMEWORKS) -framework UniformTypeIdentifiers -framework CoreHaptics -o $@ $(APP_SRCS)
	cp TestApp/Info.plist $(@D)/Info.plist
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
	$(SIM_CC) -fobjc-arc $(WARNINGS) -O2 $(APP_LDFLAGS) $(APP_FRAMEWORKS) -framework UniformTypeIdentifiers -framework CoreHaptics -o $@ $(APP_SRCS)
	cp TestApp/Info.plist $(@D)/Info.plist
	cp build/sim/SCTweak.dylib $(@D)/SCTweak.template
	/usr/libexec/PlistBuddy -c "Set :CFBundleSupportedPlatforms:0 iPhoneSimulator" $(@D)/Info.plist
	codesign -f -s - $(@D)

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

# The real SCCore.m with the log, the config and the neighbouring modules stubbed out.
build/mac/core_tests: tests/core_tests.m src/SCCore.m src/SCProtocol.c src/SCMath.c $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -framework Foundation -o $@ \
		tests/core_tests.m src/SCCore.m src/SCProtocol.c src/SCMath.c

# The test app's settings model and the configured copy of the tweak, against the device build.
build/mac/settings_tests: tests/settings_tests.m TestApp/SCTweakSettings.m TestApp/SCTweakSettings.h src/SCEmbeddedSettings.h
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -framework Foundation -o $@ tests/settings_tests.m TestApp/SCTweakSettings.m

# The real SCHaptics.m with real CoreHaptics patterns, the Bluetooth link stubbed out.
build/mac/haptics_tests: tests/haptics_tests.m src/SCHaptics.m src/SCMath.c src/SCProtocol.c $(HEADERS)
	@mkdir -p $(@D)
	$(MAC_CC) -fobjc-arc $(WARNINGS) -Werror -O1 -Isrc -framework Foundation -framework CoreHaptics -framework GameController -o $@ \
		tests/haptics_tests.m src/SCHaptics.m src/SCMath.c src/SCProtocol.c

test: build/mac/unit_tests build/mac/core_tests build/mac/haptics_tests build/mac/settings_tests build/ios/SCTweak.dylib
	./build/mac/unit_tests
	./build/mac/core_tests
	./build/mac/haptics_tests
	./build/mac/settings_tests build/ios/SCTweak.dylib

sim-test: sim
	./scripts/sim_test.sh

clean:
	rm -rf build/ios build/sim build/mac
