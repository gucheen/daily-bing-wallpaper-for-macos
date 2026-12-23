.PHONY: build install run test

INSTALL_DIR ?= /Applications

build:
	python3 scripts/build.py

install: build
	@pkill -x DailyWallpaper 2>/dev/null || true
	rm -rf "$(INSTALL_DIR)/Daily Wallpaper.app"
	ditto "build/Daily Wallpaper.app" "$(INSTALL_DIR)/Daily Wallpaper.app"

run: build
	open "build/Daily Wallpaper.app"

test:
	@output=$$(mktemp -d); \
	trap 'rm -rf "$$output"' EXIT; \
	swiftc -parse-as-library -D WALLPAPER_TESTING \
		DailyWallpaper.swift Tests/WallpaperStoreTests.swift \
		-framework AppKit -framework CoreImage \
		-o "$$output/tests" && "$$output/tests"
