ALTER TABLE niche_suggestion RENAME TO niche_suggestion_v11;
ALTER TABLE niche_creator RENAME TO niche_creator_v11;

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

INSERT INTO niche_suggestion
SELECT platform, query, session_mode,
       CASE WHEN session_mode = 'authenticated' THEN COALESCE(TRIM(session_label), '') ELSE '' END,
       suggestion, position, scraped_at
FROM niche_suggestion_v11;
DROP TABLE niche_suggestion_v11;

INSERT INTO niche_creator
SELECT platform, query, session_mode,
       CASE WHEN session_mode = 'authenticated' THEN COALESCE(TRIM(session_label), '') ELSE '' END,
       handle, display_name, followers, bio, position, scraped_at
FROM niche_creator_v11;
DROP TABLE niche_creator_v11;

CREATE TABLE window_sync_time (
    term TEXT NOT NULL,
    window TEXT NOT NULL,
    session_mode TEXT NOT NULL,
    session_label TEXT NOT NULL,
    latest_at INTEGER NOT NULL,
    last_pruned_at INTEGER NOT NULL,
    PRIMARY KEY(term, window, session_mode, session_label)
);

-- Repair current rankings that v11 may have overwritten with a late observation.
WITH bounds AS (
    SELECT term, window, session_mode, session_label, platform, post,
           MIN(scraped_at) AS first_at, MAX(scraped_at) AS last_at
    FROM rank_snapshot
    GROUP BY term, window, session_mode, session_label, platform, post
)
UPDATE window_membership AS m
SET first_seen_at = MIN(m.first_seen_at, b.first_at),
    last_seen_at = MAX(m.last_seen_at, b.last_at),
    current_rank = CASE WHEN m.status = 'dropped' THEN NULL ELSE r.rank END,
    status = CASE WHEN m.status = 'dropped' THEN 'dropped'
                  WHEN r.rank <= 50 THEN 'top50' ELSE 'top100' END
FROM bounds AS b JOIN rank_snapshot AS r
    USING (term, window, session_mode, session_label, platform, post)
WHERE r.scraped_at = b.last_at AND
      (m.term, m.window, m.session_mode, m.session_label, m.platform, m.post) =
      (b.term, b.window, b.session_mode, b.session_label, b.platform, b.post);

-- v11 did not persist the last pruning decision. Keep the imported membership
-- authoritative through the newest time available for each window.
INSERT INTO window_sync_time
SELECT term, window, session_mode, session_label, MAX(last_seen_at), MAX(last_seen_at)
FROM window_membership GROUP BY term, window, session_mode, session_label;

-- A successful single-post check always owns an observation. Older rejected entries
-- could commit the idempotency record before discovering a conflicting owner.
DELETE FROM account_check WHERE scope LIKE 'post:%'
  AND NOT EXISTS (SELECT 1 FROM observation WHERE check_id = account_check.id);

PRAGMA user_version = 12;
