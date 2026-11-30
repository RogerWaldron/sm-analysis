-- Playback evidence for an explicit external attachment conveys no cleanup ownership.
CREATE TABLE IF NOT EXISTS playback_identity (
    platform TEXT NOT NULL, post TEXT NOT NULL, path TEXT NOT NULL, identity TEXT,
    PRIMARY KEY(platform,post,path),
    FOREIGN KEY(platform,post) REFERENCES video ON DELETE CASCADE
) WITHOUT ROWID;

-- Older external links have no acquisition fingerprint. Pin their first available playback.
INSERT OR IGNORE INTO playback_identity(platform,post,path)
SELECT platform,post,path FROM (
    SELECT platform,post,movie AS path FROM observation WHERE movie IS NOT NULL
    UNION SELECT platform,post,attached_movie FROM video WHERE attached_movie IS NOT NULL
) AS linked WHERE NOT EXISTS (SELECT 1 FROM managed_media_file m
    WHERE (m.platform,m.post)=(linked.platform,linked.post) AND (m.path=linked.path OR catalog_media_path(m.path)=linked.path));

-- Keep the evidence for automatic removals based on inferred YouTube membership.
-- These rows are invisible to catalog readers until an earlier correction invalidates the removal.
CREATE TABLE IF NOT EXISTS pruned_legacy_sample (
    post TEXT NOT NULL, term TEXT NOT NULL, window TEXT NOT NULL, removed_at INTEGER NOT NULL,
    handle TEXT NOT NULL, checked INTEGER NOT NULL, scope TEXT NOT NULL, mode TEXT NOT NULL,
    label TEXT, session_key TEXT NOT NULL, digest TEXT NOT NULL, status TEXT NOT NULL,
    reason TEXT, source TEXT NOT NULL, sample TEXT NOT NULL, tags TEXT NOT NULL,
    formats TEXT NOT NULL, movie_identity TEXT,
    PRIMARY KEY(post,term,window,removed_at,digest)
);
PRAGMA user_version=28;
