# SM Analysis

Local-first macOS SwiftUI + Rust CLI + SQLite research app for TikTok and YouTube (Shorts & Long-Form) niche discovery, outlier detection, competitor ad analysis, creator tracking, UGC CRM, hook pattern breakdown, and creative brief generation.

## Local Data

- SQLite database: `~/Library/Application Support/SMAnalysis/creators.sqlite3`
- Optional Firecrawl key: `~/Library/Application Support/SMAnalysis/firecrawl.key`

## Build & Run

```zsh
make app && open "target/SM Analysis.app"
```

## Tests

```zsh
make check
```
