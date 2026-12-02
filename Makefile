export MACOSX_DEPLOYMENT_TARGET := 26.0
HASHTAG_SOURCE = mac/Shared/HashtagText.swift
APP_BUNDLE = target/SM Analysis.app/Contents

.PHONY: build app catalog-app check check-playlist test-swift

build: target/debug/sm-analysis-playlist
	cargo build

target/debug/sm-analysis-playlist: $(wildcard mac/Playlist/*.swift) $(HASHTAG_SOURCE)
	mkdir -p target/debug target/swift-modules
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o $@ $^

app: catalog-app

catalog-app: target/debug/sm-analysis-playlist
	cargo build
	mkdir -p "$(APP_BUNDLE)/MacOS" "$(APP_BUNDLE)/Resources" target/swift-modules
	cp mac/Catalog/Info.plist "$(APP_BUNDLE)/Info.plist"
	cp mac/Catalog/AppIcon.icns "$(APP_BUNDLE)/Resources/AppIcon.icns"
	cp target/debug/sm-analysis "$(APP_BUNDLE)/MacOS/sm-analysis"
	cp target/debug/sm-analysis-playlist "$(APP_BUNDLE)/MacOS/sm-analysis-playlist"
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o "$(APP_BUNDLE)/MacOS/SMAnalysis" $(filter-out mac/Catalog/generate_icon.swift,$(wildcard mac/Catalog/*.swift)) $(HASHTAG_SOURCE)
	codesign --force --sign - "target/SM Analysis.app"

check: check-playlist test-swift

check-playlist: target/debug/playlist-probe
	target/debug/playlist-probe
	cargo test --test tiktok

test-swift: target/debug/catalog-tests target/debug/sm-analysis-playlist
	cargo build --locked --bin sm-analysis
	target/debug/catalog-tests

CATALOG_LIB_SOURCES = $(filter-out mac/Catalog/CatalogApp.swift mac/Catalog/generate_icon.swift,$(wildcard mac/Catalog/*.swift)) $(HASHTAG_SOURCE)

target/debug/catalog-tests: tests/CatalogTests.swift tests/CatalogObservationTests.swift tests/CatalogMutationTests.swift tests/unit/ManualObservationTests.swift $(CATALOG_LIB_SOURCES)
	mkdir -p target/debug target/swift-modules
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o $@ $^

target/debug/playlist-probe: tests/PlaylistProbe.swift mac/Playlist/TikTokPlaylist.swift $(HASHTAG_SOURCE)
	mkdir -p target/debug target/swift-modules
	xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macosx26.0 -module-cache-path target/swift-modules -parse-as-library -o $@ $^
