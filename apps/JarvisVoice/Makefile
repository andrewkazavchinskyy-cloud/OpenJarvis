APP_NAME := JarvisVoice
BUNDLE_NAME := Jarvis Voice.app
BUILD_DIR := .build
OBJ_DIR := $(BUILD_DIR)/objects
APP_DIR := $(BUILD_DIR)/$(BUNDLE_NAME)
SOURCES := $(wildcard Sources/*.m)
OBJECTS := $(patsubst Sources/%.m,$(OBJ_DIR)/%.o,$(SOURCES))
TEST_SOURCES := $(filter-out Sources/main.m,$(SOURCES)) $(wildcard Tests/*.m)
TEST_BIN := $(BUILD_DIR)/JarvisVoiceTests
SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)
CC := xcrun --sdk macosx clang
CFLAGS := -fobjc-arc -fblocks -fmodules -Wall -Wextra -Werror -mmacosx-version-min=13.0 -isysroot $(SDKROOT) -ISources
FRAMEWORKS := -framework AppKit -framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework CoreGraphics -framework Foundation -framework ServiceManagement -framework Speech -framework UserNotifications
SIGN_IDENTITY ?= -

.PHONY: all app test clean install

all: app

$(OBJ_DIR)/%.o: Sources/%.m
	@mkdir -p $(OBJ_DIR)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD_DIR)/$(APP_NAME): $(OBJECTS)
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(OBJECTS) $(FRAMEWORKS) -o $@

app: $(BUILD_DIR)/$(APP_NAME) Resources/Info.plist
	@rm -rf "$(APP_DIR)"
	@mkdir -p "$(APP_DIR)/Contents/MacOS" "$(APP_DIR)/Contents/Resources"
	@cp "$(BUILD_DIR)/$(APP_NAME)" "$(APP_DIR)/Contents/MacOS/$(APP_NAME)"
	@cp Resources/Info.plist "$(APP_DIR)/Contents/Info.plist"
	@codesign --force --options runtime --timestamp=none --sign "$(SIGN_IDENTITY)" "$(APP_DIR)"
	@codesign --verify --strict --verbose=1 "$(APP_DIR)"

$(TEST_BIN): $(TEST_SOURCES)
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(TEST_SOURCES) $(FRAMEWORKS) -o $(TEST_BIN)

test: $(TEST_BIN)
	$(TEST_BIN)

install: app
	@ditto "$(APP_DIR)" "/Applications/$(BUNDLE_NAME)"

clean:
	@rm -rf $(BUILD_DIR)
