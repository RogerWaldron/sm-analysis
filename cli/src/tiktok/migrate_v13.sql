-- Keep check IDs stable for every observation and hashtag that references them.
DROP VIEW observed_video;
CREATE TABLE account_check_new (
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
    session_key TEXT NOT NULL DEFAULT '',
    FOREIGN KEY(platform, handle) REFERENCES creator_account(platform, handle),
    UNIQUE(platform, handle, checked, scope, session_mode, session_key)
);
INSERT INTO account_check_new
SELECT id,platform,handle,checked,scope,status,reason,source,digest,session_mode,session_label,
       catalog_session_key(session_mode, session_label) FROM account_check;
DROP TABLE account_check;
ALTER TABLE account_check_new RENAME TO account_check;

-- Each refresh replaces a whole suggestions or creators list. If earlier versions
-- split one account across spellings, retain its newest complete list per table.
ALTER TABLE niche_suggestion ADD COLUMN session_key TEXT NOT NULL DEFAULT '';
ALTER TABLE niche_creator ADD COLUMN session_key TEXT NOT NULL DEFAULT '';
UPDATE niche_suggestion SET session_key=catalog_session_key(session_mode,session_label);
UPDATE niche_creator SET session_key=catalog_session_key(session_mode,session_label);
DELETE FROM niche_suggestion WHERE rowid IN (
    SELECT rowid FROM (
        SELECT rowid, session_label, FIRST_VALUE(session_label) OVER (
            PARTITION BY platform, query, session_mode, session_key ORDER BY scraped_at DESC, rowid DESC
        ) AS newest_label FROM niche_suggestion
    ) WHERE session_label != newest_label COLLATE BINARY
);
DELETE FROM niche_creator WHERE rowid IN (
    SELECT rowid FROM (
        SELECT rowid, session_label, FIRST_VALUE(session_label) OVER (
            PARTITION BY platform, query, session_mode, session_key ORDER BY scraped_at DESC, rowid DESC
        ) AS newest_label FROM niche_creator
    ) WHERE session_label != newest_label COLLATE BINARY
);

CREATE UNIQUE INDEX niche_suggestion_scope ON niche_suggestion(platform,query,session_mode,session_key,suggestion);
CREATE UNIQUE INDEX niche_creator_scope ON niche_creator(platform,query,session_mode,session_key,handle);

-- Only favorite observations depend on future replay of a freeze or re-entry.
ALTER TABLE window_membership ADD COLUMN removed_through INTEGER NOT NULL DEFAULT 0;
ALTER TABLE rank_snapshot ADD COLUMN check_id INTEGER REFERENCES account_check(id);
ALTER TABLE rank_snapshot ADD COLUMN frozen INTEGER NOT NULL DEFAULT 0 CHECK(frozen IN (0,1));
CREATE INDEX rank_snapshot_by_check ON rank_snapshot(check_id, frozen) WHERE check_id IS NOT NULL;
CREATE TABLE favorite_drop (
    term TEXT NOT NULL, window TEXT NOT NULL, session_mode TEXT NOT NULL, session_label TEXT NOT NULL,
    platform TEXT NOT NULL, post TEXT NOT NULL, dropped_at INTEGER NOT NULL,
    PRIMARY KEY(term,window,session_mode,session_label,platform,post,dropped_at),
    FOREIGN KEY(platform,post) REFERENCES video(platform,post) ON DELETE CASCADE
);
INSERT INTO favorite_drop
SELECT m.term,m.window,m.session_mode,m.session_label,m.platform,m.post,t.last_pruned_at
FROM window_membership m JOIN window_sync_time t USING(term,window,session_mode,session_label)
WHERE m.status='dropped';

CREATE VIEW observed_video AS
SELECT o.*, c.checked, c.session_mode, c.session_label
FROM observation o JOIN account_check c ON c.id=o.check_id
WHERE NOT EXISTS (SELECT 1 FROM rank_snapshot r WHERE r.check_id=o.check_id AND r.frozen=1)
   OR EXISTS (SELECT 1 FROM rank_snapshot r WHERE r.check_id=o.check_id AND r.frozen=0);
PRAGMA user_version = 13;
