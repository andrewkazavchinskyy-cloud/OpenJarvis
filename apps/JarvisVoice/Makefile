APP_NAME := JarvisVoice
BUNDLE_NAME := Jarvis Voice.app
BUNDLE_ID := com.andrej.jarvisvoice
BUILD_DIR := .build
APP_OBJECT_DIR := $(BUILD_DIR)/app-objects
TEST_OBJECT_DIR := $(BUILD_DIR)/test-objects
APP_DIR := $(BUILD_DIR)/$(BUNDLE_NAME)
APP_BINARY := $(BUILD_DIR)/$(APP_NAME)
TEST_BIN_DIR := $(BUILD_DIR)/tests
INSTALL_DIR ?= /Applications

SOURCES := $(wildcard Sources/*.m)
APP_OBJECTS := $(patsubst Sources/%.m,$(APP_OBJECT_DIR)/%.o,$(SOURCES))
TEST_SUPPORT_SOURCES := $(filter-out Sources/main.m,$(SOURCES))
TEST_SOURCES := $(wildcard Tests/*.m)
TEST_SUPPORT_OBJECTS := $(patsubst Sources/%.m,$(TEST_OBJECT_DIR)/Sources/%.o,$(TEST_SUPPORT_SOURCES))
TEST_OBJECTS := $(patsubst Tests/%.m,$(TEST_OBJECT_DIR)/Tests/%.o,$(TEST_SOURCES))
TEST_BINARIES := $(patsubst Tests/%.m,$(TEST_BIN_DIR)/%,$(TEST_SOURCES))
SCRIPT_TESTS := $(wildcard Tests/*Tests.py)
DEPENDENCY_FILES := $(APP_OBJECTS:.o=.d) $(TEST_SUPPORT_OBJECTS:.o=.d) $(TEST_OBJECTS:.o=.d)

SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)
CC := xcrun --sdk macosx clang
CPPFLAGS := -ISources
CFLAGS := -fobjc-arc -fblocks -fmodules -Wall -Wextra -Werror -MMD -MP \
	-mmacosx-version-min=13.0 -isysroot $(SDKROOT)
FRAMEWORKS := -framework AppKit -framework AVFoundation -framework AudioToolbox \
	-framework CoreAudio -framework CoreGraphics -framework Foundation \
	-framework Security -framework ServiceManagement -framework Speech -framework UserNotifications
SIGN_IDENTITY ?=
SIGNING_IDENTITY := $(if $(strip $(SIGN_IDENTITY)),$(SIGN_IDENTITY),-)

.PHONY: all app test script-test verify install clean

all: verify

$(APP_OBJECT_DIR)/%.o: Sources/%.m
	@mkdir -p "$(@D)"
	$(CC) $(CPPFLAGS) $(CFLAGS) -c "$<" -o "$@"

$(TEST_OBJECT_DIR)/Sources/%.o: Sources/%.m
	@mkdir -p "$(@D)"
	$(CC) $(CPPFLAGS) $(CFLAGS) -c "$<" -o "$@"

$(TEST_OBJECT_DIR)/Tests/%.o: Tests/%.m
	@mkdir -p "$(@D)"
	$(CC) $(CPPFLAGS) $(CFLAGS) -c "$<" -o "$@"

$(APP_BINARY): $(APP_OBJECTS)
	@mkdir -p "$(BUILD_DIR)"
	$(CC) $(CFLAGS) $(APP_OBJECTS) $(FRAMEWORKS) -o "$@"

$(TEST_BIN_DIR)/%: $(TEST_SUPPORT_OBJECTS) $(TEST_OBJECT_DIR)/Tests/%.o
	@mkdir -p "$(TEST_BIN_DIR)"
	$(CC) $(CFLAGS) $(TEST_SUPPORT_OBJECTS) $(TEST_OBJECT_DIR)/Tests/$*.o $(FRAMEWORKS) -o "$@"

app: $(APP_BINARY) Resources/Info.plist Resources/JarvisVoice.entitlements
	@rm -rf "$(APP_DIR)"
	@mkdir -p "$(APP_DIR)/Contents/MacOS" "$(APP_DIR)/Contents/Resources"
	@cp "$(APP_BINARY)" "$(APP_DIR)/Contents/MacOS/$(APP_NAME)"
	@cp Resources/Info.plist "$(APP_DIR)/Contents/Info.plist"
	@codesign --force --options runtime --timestamp=none --identifier "$(BUNDLE_ID)" \
		--entitlements Resources/JarvisVoice.entitlements \
		--sign "$(SIGNING_IDENTITY)" "$(APP_DIR)"

verify: app
	@plutil -lint "$(APP_DIR)/Contents/Info.plist"
	@test -x "$(APP_DIR)/Contents/MacOS/$(APP_NAME)"
	@codesign --verify --deep --strict --verbose=2 "$(APP_DIR)"
	@rm -f "$(BUILD_DIR)/verified-entitlements.plist"
	@codesign -d --entitlements "$(BUILD_DIR)/verified-entitlements.plist" --xml "$(APP_DIR)" 2>/dev/null
	@/usr/libexec/PlistBuddy -c "Print :com.apple.security.device.audio-input" \
		"$(BUILD_DIR)/verified-entitlements.plist" | grep -qx true

install: verify
	@rm -rf "$(INSTALL_DIR)/$(BUNDLE_NAME)"
	@ditto "$(APP_DIR)" "$(INSTALL_DIR)/$(BUNDLE_NAME)"

# Every Tests/*.m file is an independent focused test executable with its own main.
test: $(TEST_BINARIES) script-test
	@set -e; for test_binary in $(TEST_BINARIES); do "$$test_binary"; done

script-test:
	@set -e; for script_test in $(SCRIPT_TESTS); do python3 "$$script_test"; done

clean:
	@rm -rf "$(BUILD_DIR)"

-include $(DEPENDENCY_FILES)
