APP      := kvm-switch
SRC_DIR  := Sources/kvm-switch
BIN_DIR  := bin
SWIFT    := $(SRC_DIR)/main.swift
OBJC_SRC := $(SRC_DIR)/HostBridge.m
OBJC_OBJ := $(BIN_DIR)/HostBridge.o
HEADER   := $(SRC_DIR)/HostBridge.h
BINARY   := $(BIN_DIR)/$(APP)
AGENT_SRC := Sources/kvm-switch-agent/main.swift
AGENT_BIN := $(BIN_DIR)/kvm-switch-agent
APPLET   := kvm-switch.app

CFLAGS   := -fobjc-arc -O2 -Wall -Wextra
SWIFTC   := swiftc
FRAMEWORKS := -framework IOKit -framework CoreFoundation -framework Foundation -framework IOUSBHost

.PHONY: all clean install switch dry-run status

all: $(BINARY) $(APPLET)

switch: $(BINARY)
	$(BINARY) --wait --verbose

dry-run: $(BINARY)
	$(BINARY) --dry-run --wait --verbose

status: $(BINARY)
	@$(BINARY) --status --verbose; \
	ec=$$?; \
	if [ $$ec -eq 0 ] || [ $$ec -eq 1 ]; then exit 0; else exit $$ec; fi

$(BIN_DIR):
	mkdir -p $(BIN_DIR)

$(OBJC_OBJ): $(OBJC_SRC) $(HEADER) | $(BIN_DIR)
	$(CC) $(CFLAGS) -c $(OBJC_SRC) -o $(OBJC_OBJ)

$(BINARY): $(SWIFT) $(OBJC_OBJ) $(HEADER) | $(BIN_DIR)
	$(SWIFTC) $(SWIFT) $(OBJC_OBJ) \
		-import-objc-header $(HEADER) \
		$(FRAMEWORKS) \
		-o $(BINARY)

$(AGENT_BIN): $(AGENT_SRC) | $(BIN_DIR)
	$(SWIFTC) $(AGENT_SRC) -framework Foundation -framework AppKit -o $(AGENT_BIN)

# Self-contained Stream Deck app: agent + kvm-switch inside the bundle.
$(APPLET): $(AGENT_BIN) $(BINARY)
	rm -rf $(APPLET)
	mkdir -p $(APPLET)/Contents/MacOS
	cp $(AGENT_BIN) $(APPLET)/Contents/MacOS/kvm-switch-agent
	cp $(BINARY) $(APPLET)/Contents/MacOS/kvm-switch
	printf '%s\n' \
		'<?xml version="1.0" encoding="UTF-8"?>' \
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
		'<plist version="1.0"><dict>' \
		'<key>CFBundleExecutable</key><string>kvm-switch-agent</string>' \
		'<key>CFBundleIdentifier</key><string>com.local.kvm-switch</string>' \
		'<key>CFBundleName</key><string>kvm-switch</string>' \
		'<key>CFBundlePackageType</key><string>APPL</string>' \
		'<key>CFBundleShortVersionString</key><string>1.1</string>' \
		'<key>CFBundleVersion</key><string>3</string>' \
		'<key>LSMinimumSystemVersion</key><string>13.0</string>' \
		'<key>LSUIElement</key><true/>' \
		'<key>NSHighResolutionCapable</key><true/>' \
		'<key>NSRemovableVolumesUsageDescription</key>' \
		'<string>kvm-switch talks to the KVM dock over its USB storage interface to switch hosts.</string>' \
		'</dict></plist>' > $(APPLET)/Contents/Info.plist
	codesign --force --deep -s - $(APPLET)

clean:
	rm -rf $(BIN_DIR) $(APPLET)

install: $(BINARY)
	install -m 755 $(BINARY) /usr/local/bin/$(APP)
