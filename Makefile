PROJECT := XcodeBuildMonitor
DD := .build/Xcode
XCODE := xcodebuild -project $(PROJECT).xcodeproj -scheme $(PROJECT) -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath $(DD)
APP := $(DD)/Build/Products/Release/$(PROJECT).app

.PHONY: build test run

build:
	$(XCODE) -configuration Release build
	@echo "App: $(APP)"

run: build
	open "$(APP)"

test:
	$(XCODE) -configuration Debug test
