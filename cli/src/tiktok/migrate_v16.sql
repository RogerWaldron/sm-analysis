-- Keep the authoritative post -> rank assignment even when a later prune removes its observations.
CREATE TABLE IF NOT EXISTS completed_ranking (
    term TEXT NOT NULL, window TEXT NOT NULL, session_mode TEXT NOT NULL,
    session_label TEXT NOT NULL, scraped_at INTEGER NOT NULL, assignments TEXT NOT NULL,
    PRIMARY KEY(term, window, session_mode, session_label, scraped_at)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS legacy_ranking_cutoff (
    term TEXT NOT NULL, window TEXT NOT NULL, session_mode TEXT NOT NULL,
    session_label TEXT NOT NULL, cutoff INTEGER NOT NULL,
    PRIMARY KEY(term, window, session_mode, session_label)
) WITHOUT ROWID;
INSERT OR IGNORE INTO legacy_ranking_cutoff
SELECT term,window,session_mode,session_label,last_pruned_at FROM window_sync_time WHERE last_pruned_at>0;
INSERT OR IGNORE INTO completed_ranking
SELECT t.term,t.window,t.session_mode,t.session_label,t.last_pruned_at,
       (SELECT json_group_object(r.post,r.rank) FROM rank_snapshot r
        WHERE (r.term,r.window,r.session_mode,r.session_label,r.scraped_at)=
              (t.term,t.window,t.session_mode,t.session_label,t.last_pruned_at)
        AND NOT EXISTS (SELECT 1 FROM favorite_drop d WHERE
            (d.term,d.window,d.session_mode,d.session_label,d.platform,d.post,d.dropped_at)=
            (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at)))
FROM window_sync_time t WHERE last_pruned_at>0;
-- A retained shared lesson is not authority to undo an explicit catalog deletion.
CREATE TABLE IF NOT EXISTS disk_import_exclusion (
    platform TEXT NOT NULL, post TEXT NOT NULL,
    PRIMARY KEY(platform,post)
) WITHOUT ROWID;
PRAGMA user_version=16;
