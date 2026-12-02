SHELL := /bin/zsh

FVM_BIN := $(HOME)/.pub-cache/bin/fvm

# Use FVM when available, otherwise fallback to global Flutter.
FLUTTER := $(shell if [ -x "$(FVM_BIN)" ]; then echo '$(FVM_BIN) flutter'; elif command -v fvm >/dev/null 2>&1; then echo 'fvm flutter'; else echo 'flutter'; fi)

BUILD_DIR := build/macos/Build/Products/Release
DIST_DIR := dist
DMG_NAME ?= WorkInsightTracker.dmg
DMG_PATH := $(DIST_DIR)/$(DMG_NAME)

.PHONY: help install cleare clean run-mac create-dmg

help:
	@echo "Available targets:"
	@echo "  make install     - Run flutter pub get"
	@echo "  make cleare      - Clear Flutter/Dart caches and clean build outputs"
	@echo "  make run-mac     - Run app on macOS"
	@echo "  make create-dmg  - Build macOS release app and package DMG"

install:
	$(FLUTTER) pub get

# Keep user's requested name; also provide 'clean' alias.
cleare:
	$(FLUTTER) clean
	@dart pub cache repair >/dev/null 2>&1 || true
	@rm -rf $(DIST_DIR)

clean: cleare

run-mac:
	$(FLUTTER) run -d macos $(if $(wildcard .env),--dart-define-from-file=.env)

create-dmg:
	@python3 tool/validate_release_config.py .env.production
	$(FLUTTER) build macos --release --dart-define-from-file=.env.production
	@bash tool/create_dmg.sh "$(BUILD_DIR)" "$(DMG_PATH)"
