-- Bootstrap through v12. connect applies migrate_v13.sql to both new and existing catalogs.
CREATE TABLE creator (
    id TEXT PRIMARY KEY,
    display_name TEXT NOT NULL,
    tracked INTEGER NOT NULL DEFAULT 1 CHECK(tracked IN (0, 1)),
    track_content INTEGER NOT NULL DEFAULT 1 CHECK(track_content IN (0, 1)),
    track_ads INTEGER NOT NULL DEFAULT 1 CHECK(track_ads IN (0, 1)),
    outreach_status TEXT NOT NULL DEFAULT 'prospect' CHECK(outreach_status IN ('prospect','contacted','negotiating','active','passed')),
    outreach_notes TEXT
);

CREATE TABLE creator_account (
    platform TEXT NOT NULL CHECK(platform IN ('tiktok','youtube')),
    handle TEXT NOT NULL,
    creator_id TEXT NOT NULL REFERENCES creator(id),
    follower_count INTEGER CHECK(follower_count >= 0),
    PRIMARY KEY(platform, handle)
);
CREATE INDEX creator_account_by_creator ON creator_account(creator_id);

CREATE TABLE account_check (
    id INTEGER PRIMARY KEY,
    platform TEXT NOT NULL,
    handle TEXT NOT NULL,
    checked INTEGER NOT NULL,
    scope TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('complete','partial','failed')),
    reason TEXT,
    source TEXT NOT NULL,
    digest TEXT NOT NULL,
    session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
    session_label TEXT,
    FOREIGN KEY(platform, handle) REFERENCES creator_account(platform, handle),
    UNIQUE(platform, handle, checked, scope)
);

CREATE TABLE video (
    platform TEXT NOT NULL,
    post TEXT NOT NULL,
    handle TEXT NOT NULL,
    attached_movie TEXT,
    brand TEXT,
    creative_format TEXT,
    hook_type TEXT,
    cta_text TEXT,
    deconstruction_json TEXT,
    ad_override INTEGER CHECK(ad_override IN (0, 1)),
    favorite INTEGER NOT NULL DEFAULT 0 CHECK(favorite IN (0, 1)),
    PRIMARY KEY(platform, post),
    FOREIGN KEY(platform, handle) REFERENCES creator_account(platform, handle)
);

CREATE TABLE observation (
    check_id INTEGER NOT NULL REFERENCES account_check(id),
    platform TEXT NOT NULL,
    post TEXT NOT NULL,
    published INTEGER,
    title TEXT,
    topic TEXT,
    thumbnail TEXT,
    cover_url TEXT,
    movie TEXT,
    tags_known INTEGER NOT NULL,
    likes INTEGER CHECK(likes >= 0),
    comments INTEGER CHECK(comments >= 0),
    shares INTEGER CHECK(shares >= 0),
    views INTEGER CHECK(views >= 0),
    PRIMARY KEY(check_id, platform, post),
    FOREIGN KEY(platform, post) REFERENCES video(platform, post)
);
CREATE INDEX observation_by_post ON observation(platform, post, check_id);

CREATE TABLE hashtag (
    check_id INTEGER NOT NULL,
    platform TEXT NOT NULL,
    post TEXT NOT NULL,
    tag TEXT NOT NULL,
    PRIMARY KEY(check_id, platform, post, tag),
    FOREIGN KEY(check_id, platform, post) REFERENCES observation(check_id, platform, post)
);

CREATE VIEW observed_video AS
SELECT o.*, c.checked, c.session_mode, c.session_label FROM observation o JOIN account_check c ON c.id = o.check_id;

CREATE TABLE playlist (
    platform TEXT NOT NULL DEFAULT 'tiktok',
    id TEXT NOT NULL,
    handle TEXT NOT NULL,
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    checked INTEGER NOT NULL,
    PRIMARY KEY(platform, id),
    FOREIGN KEY(platform, handle) REFERENCES creator_account(platform, handle)
);

CREATE TABLE playlist_entry (
    platform TEXT NOT NULL DEFAULT 'tiktok',
    playlist TEXT NOT NULL,
    position INTEGER NOT NULL,
    post TEXT NOT NULL,
    cursor TEXT NOT NULL,
    save_available INTEGER NOT NULL CHECK(save_available IN (0,1)),
    PRIMARY KEY(platform, playlist, position),
    UNIQUE(platform, playlist, post),
    FOREIGN KEY(platform, playlist) REFERENCES playlist(platform, id),
    FOREIGN KEY(platform, post) REFERENCES video(platform, post)
);

CREATE TABLE media_folder (
    id INTEGER PRIMARY KEY CHECK(id = 1),
    path TEXT NOT NULL
);

CREATE TABLE niche_suggestion (
    platform TEXT NOT NULL DEFAULT 'tiktok',
    query TEXT NOT NULL,
    session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
    session_label TEXT NOT NULL DEFAULT '' COLLATE NOCASE,
    suggestion TEXT NOT NULL,
    position INTEGER NOT NULL,
    scraped_at INTEGER NOT NULL,
    PRIMARY KEY(platform, query, session_mode, session_label, suggestion)
);

CREATE TABLE niche_creator (
    platform TEXT NOT NULL DEFAULT 'tiktok',
    query TEXT NOT NULL,
    session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
    session_label TEXT NOT NULL DEFAULT '' COLLATE NOCASE,
    handle TEXT NOT NULL,
    display_name TEXT,
    followers TEXT,
    bio TEXT,
    position INTEGER NOT NULL,
    scraped_at INTEGER NOT NULL,
    PRIMARY KEY(platform, query, session_mode, session_label, handle)
);

CREATE TABLE video_comment (
    platform TEXT NOT NULL,
    post TEXT NOT NULL,
    comment_id TEXT NOT NULL,
    author TEXT,
    text TEXT NOT NULL,
    likes INTEGER CHECK(likes >= 0),
    scraped_at INTEGER NOT NULL,
    PRIMARY KEY(platform, post, comment_id),
    FOREIGN KEY(platform, post) REFERENCES video(platform, post)
);
CREATE INDEX video_comment_by_post ON video_comment(platform, post, likes DESC);

CREATE TABLE topic_state (
    term TEXT PRIMARY KEY,
    status TEXT NOT NULL CHECK(status IN ('saved', 'archived')),
    updated_at INTEGER NOT NULL
);

CREATE TABLE opportunity_keyword (
    term TEXT NOT NULL,
    category TEXT NOT NULL CHECK(category IN ('frustration', 'request', 'mention')),
    phrase TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY(term, category, phrase)
);

CREATE TABLE rank_snapshot (
    term TEXT NOT NULL,
    window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
    session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
    session_label TEXT NOT NULL DEFAULT '',
    platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
    post TEXT NOT NULL,
    scraped_at INTEGER NOT NULL,
    rank INTEGER NOT NULL CHECK(rank >= 1 AND rank <= 100),
    PRIMARY KEY(term, window, session_mode, session_label, platform, post, scraped_at),
    FOREIGN KEY(platform, post) REFERENCES video(platform, post)
);
CREATE INDEX rank_snapshot_by_post ON rank_snapshot(platform, post, scraped_at);
CREATE INDEX rank_snapshot_by_window ON rank_snapshot(term, window, session_mode, session_label, scraped_at DESC);

CREATE TABLE window_membership (
    term TEXT NOT NULL,
    window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
    session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
    session_label TEXT NOT NULL DEFAULT '',
    platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
    post TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('top50', 'top100', 'dropped')),
    current_rank INTEGER CHECK(current_rank >= 1 AND current_rank <= 100),
    first_seen_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    PRIMARY KEY(term, window, session_mode, session_label, platform, post),
    FOREIGN KEY(platform, post) REFERENCES video(platform, post)
);
CREATE INDEX window_membership_lookup ON window_membership(term, window, session_mode, session_label, status, current_rank);

PRAGMA application_id = 1397576780;
CREATE TABLE window_sync_time (
    term TEXT NOT NULL,
    window TEXT NOT NULL,
    session_mode TEXT NOT NULL,
    session_label TEXT NOT NULL,
    latest_at INTEGER NOT NULL,
    last_pruned_at INTEGER NOT NULL,
    PRIMARY KEY(term, window, session_mode, session_label)
);

PRAGMA user_version = 12;
