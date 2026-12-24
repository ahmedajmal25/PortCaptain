# Builds with the Command Line Tools only. Swift Package Manager and full Xcode are not needed.
CLT      := /Library/Developer/CommandLineTools
# The macOS 27 SDK needs a SwiftUI plugin that ships only with Xcode, so an older SDK is preferred.
SDK      ?= $(firstword $(wildcard $(CLT)/SDKs/MacOSX26.5.sdk $(CLT)/SDKs/MacOSX26.sdk) $(shell xcrun --show-sdk-path))
SWIFTC   := swiftc -swift-version 5 -sdk $(SDK) -target arm64-apple-macos14.0 -parse-as-library
CORE     := $(wildcard Sources/PortCore/*.swift)
APP_SRC  := $(wildcard Sources/PortCaptain/*.swift)
TEST_SRC := $(wildcard Tests/*.swift)
APP      := build/PortCaptain.app
BIN_DIR  ?= $(HOME)/.local/bin
APP_DIR  ?= /Applications
FW       := $(CLT)/Library/Developer/Frameworks

.PHONY: all test live-test app-test group-test snapshots demo icon install dist
all: build/port $(APP)

# One shared module, linked into the app, the command and the tests.
build/libPortCore.a: $(CORE) Makefile
	@mkdir -p build
	@$(SWIFTC) -O -enable-testing -wmo -module-name PortCore -emit-module -emit-module-path build/PortCore.swiftmodule -emit-library -static $(CORE) -o $@

build/port: build/libPortCore.a $(wildcard Sources/port/*.swift)
	@$(SWIFTC) -O -module-name port -I build -L build -lPortCore Sources/port/*.swift -o $@
	@codesign --force --sign - $@

$(APP): build/libPortCore.a $(APP_SRC) Resources/Info.plist Resources/AppIcon.icns LICENSE
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@$(SWIFTC) -O -module-name PortCaptain -I build -L build -lPortCore $(APP_SRC) -o $(APP)/Contents/MacOS/PortCaptain
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp LICENSE $(APP)/Contents/Resources/LICENSE
	@codesign --force --sign - $(APP)

build/tests: build/libPortCore.a $(TEST_SRC)
	@$(SWIFTC) -module-name PortTests -I build -L build -lPortCore -F $(FW) -framework Testing \
	  -plugin-path $(CLT)/usr/lib/swift/host/plugins/testing -Xlinker -rpath -Xlinker $(FW) \
	  -Xlinker -rpath -Xlinker $(CLT)/Library/Developer/usr/lib $(TEST_SRC) -o $@

test: build/tests
	./build/tests

# Starts its own throwaway servers in temp folders, about 30 seconds.
live-test: build/port
	/usr/bin/python3 Tests/live_kill_test.py build/port

# Pictures of the app's views with sample data, in build/snapshots
build/snapshot: build/libPortCore.a $(APP_SRC) Tests/Snapshot/Snapshot.swift
	@$(SWIFTC) -module-name PortCaptainSnapshot -I build -L build -lPortCore $(filter-out %/App.swift,$(APP_SRC)) Tests/Snapshot/Snapshot.swift -o $@

snapshots: build/snapshot
	@mkdir -p build/snapshots
	./build/snapshot build/snapshots

# The animation in the README. Needs Python with Pillow.
demo: snapshots
	python3 Tests/Snapshot/demo.py build/snapshots docs/demo-animation.gif

# Draws Resources/AppIcon.icns again, after a change to Logo.swift
icon:
	@mkdir -p build/AppIcon.iconset
	@$(SWIFTC) -module-name Icon Sources/PortCaptain/Logo.swift Resources/Icon/icon.swift -o build/icon-tool
	./build/icon-tool build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns

# Drives the app's real stop logic against throwaway servers.
build/apptest: build/libPortCore.a $(APP_SRC) Tests/AppFlow/AppFlow.swift
	@$(SWIFTC) -module-name PortCaptainFlow -I build -L build -lPortCore $(filter-out %/App.swift,$(APP_SRC)) Tests/AppFlow/AppFlow.swift -o $@

app-test: build/apptest
	./build/apptest

# Starts, stops and switches groups of throwaway servers.
build/grouptest: build/libPortCore.a $(APP_SRC) Tests/GroupFlow/GroupFlow.swift
	@$(SWIFTC) -module-name PortCaptainGroups -I build -L build -lPortCore $(filter-out %/App.swift,$(APP_SRC)) Tests/GroupFlow/GroupFlow.swift -o $@

group-test: build/grouptest
	./build/grouptest

# The files for a GitHub release, in build/dist
# After publishing one, put the new version and checksums in ahmedajmal25/homebrew-tap.
dist: all
	@mkdir -p build/dist
	ditto -c -k --norsrc --noextattr --keepParent $(APP) build/dist/PortCaptain.zip
	ditto -c -k --norsrc --noextattr build/port build/dist/port-command.zip
	cd build/dist && shasum -a 256 PortCaptain.zip port-command.zip > SHA256SUMS.txt

# Stops if a different "port" command exists, such as the one from MacPorts.
install: all
	@other=$$(command -v port || true); \
	if [ -n "$$other" ] && [ "$$other" != "$(BIN_DIR)/port" ]; then echo "Another port command exists at $$other. Nothing was installed."; exit 1; fi
	@if [ -e "$(BIN_DIR)/port" ] && ! grep -qE "PortCaptain|PortPilot" "$(BIN_DIR)/port"; then echo "$(BIN_DIR)/port is a different program. Nothing was installed."; exit 1; fi
	@mkdir -p "$(BIN_DIR)"
	@pkill -x PortCaptain && sleep 1 || true
	ditto $(APP) "$(APP_DIR)/PortCaptain.app"
	install -m 755 build/port "$(BIN_DIR)/port"
	open "$(APP_DIR)/PortCaptain.app"
