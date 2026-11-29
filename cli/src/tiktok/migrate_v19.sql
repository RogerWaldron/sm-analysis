CREATE TABLE IF NOT EXISTS pending_hashtag_export (
    term TEXT NOT NULL, platform TEXT NOT NULL,
    PRIMARY KEY(term, platform)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS pending_media_cleanup (
    root TEXT NOT NULL, path TEXT NOT NULL, recording TEXT NOT NULL,
    PRIMARY KEY(root, path, recording)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS deferred_root_export (
    root TEXT NOT NULL, term TEXT NOT NULL, platform TEXT NOT NULL,
    PRIMARY KEY(root, term, platform)
) WITHOUT ROWID;

-- Older migrations can leave the check digest as the only evidence for a sealed entry.
CREATE TABLE IF NOT EXISTS window_recovery (
    term TEXT NOT NULL, platform TEXT NOT NULL, scope TEXT NOT NULL, checked INTEGER NOT NULL,
    session_mode TEXT NOT NULL, session_key TEXT NOT NULL, handle TEXT NOT NULL,
    session_label TEXT, digest TEXT NOT NULL,
    PRIMARY KEY(platform, scope, checked, session_mode, session_key, handle)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS unverifiable_window_entry (
    term TEXT NOT NULL, scope TEXT NOT NULL, checked INTEGER NOT NULL,
    session_mode TEXT NOT NULL, session_key TEXT NOT NULL,
    PRIMARY KEY(scope, checked, session_mode, session_key)
) WITHOUT ROWID;
