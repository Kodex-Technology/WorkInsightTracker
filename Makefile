ifeq ($(OS),Windows_NT)
SHELL := cmd.exe
.SHELLFLAGS := /C
FLUTTER := flutter
else
SHELL := /bin/zsh

FVM_BIN := $(HOME)/.pub-cache/bin/fvm

# Use FVM when available, otherwise fallback to global Flutter.
FLUTTER := $(shell if [ -x "$(FVM_BIN)" ]; then echo '$(FVM_BIN) flutter'; elif command -v fvm >/dev/null 2>&1; then echo 'fvm flutter'; else echo 'flutter'; fi)
endif

BUILD_DIR := build/macos/Build/Products/Release
DIST_DIR := dist
DMG_NAME ?= WorkInsightTracker.dmg
DMG_PATH := $(DIST_DIR)/$(DMG_NAME)
BUMP ?= patch
VERSION ?=

.PHONY: help install cleare clean run-mac create-dmg create-exe create-windows

help:
	@echo "Available targets:"
	@echo "  make install     - Run flutter pub get"
	@echo "  make cleare      - Clear Flutter/Dart caches and clean build outputs"
	@echo "  make run-mac     - Run app on macOS"
	@echo "  make create-dmg  - Build macOS release app and package DMG"
	@echo "  make create-exe  - Build Windows release app and package installer (Windows only)"
	@echo "  make create-windows - Alias for create-exe"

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
	@set -e; \
	backup=""; \
	if [ -n "$(VERSION)" ]; then \
		python3 tool/version.py set "$(VERSION)"; \
	elif [ "$(BUMP)" != "none" ]; then \
		backup=$$(mktemp); \
		cp pubspec.yaml "$$backup"; \
		trap 'exit_code=$$?; if [ $$exit_code -ne 0 ]; then cp "$$backup" pubspec.yaml; echo "Build failed; restored pubspec.yaml" >&2; fi; rm -f "$$backup"' EXIT; \
		python3 tool/version.py bump "$(BUMP)"; \
	else \
		python3 tool/version.py show; \
	fi; \
	$(FLUTTER) build macos --release --dart-define-from-file=.env.production; \
	bash tool/create_dmg.sh "$(BUILD_DIR)" "$(DMG_PATH)"; \
	python3 tool/version.py release mac --file "$(DMG_PATH)" --app "$(BUILD_DIR)/WorkInsight Tracker.app"

create-windows: create-exe

ifeq ($(OS),Windows_NT)
create-exe:
	powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_windows_installer.ps1
else
create-exe:
	@printf '%s\n' 'Windows installers can only be built on Windows. Run `make create-exe` on a Windows PC.'
	@exit 1
endif
