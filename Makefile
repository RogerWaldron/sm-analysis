export MACOSX_DEPLOYMENT_TARGET := 26.0
APP_BUNDLE = target/SM Analysis.app/Contents

.PHONY: build app catalog-app check check-playlist

build: target/debug/sm-analysis-playlist
	cargo build

target/debug/sm-analysis-playlist: $(wildcard mac/Playlist/*.swift)
	mkdir -p target/debug target/swift-modules
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o $@ $^

app: catalog-app

catalog-app: target/debug/sm-analysis-playlist
	cargo build
	mkdir -p "$(APP_BUNDLE)/MacOS" target/swift-modules
	cp mac/Catalog/Info.plist "$(APP_BUNDLE)/Info.plist"
	cp target/debug/sm-analysis "$(APP_BUNDLE)/MacOS/sm-analysis"
	cp target/debug/sm-analysis-playlist "$(APP_BUNDLE)/MacOS/sm-analysis-playlist"
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o "$(APP_BUNDLE)/MacOS/SMAnalysis" mac/Catalog/*.swift
	codesign --force --sign - "target/SM Analysis.app"

check: check-playlist

check-playlist: target/debug/playlist-probe
	target/debug/playlist-probe
	cargo test --test tiktok

target/debug/playlist-probe: tests/PlaylistProbe.swift mac/Playlist/TikTokPlaylist.swift
	mkdir -p target/debug target/swift-modules
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o $@ $^
