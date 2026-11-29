CREATE TABLE ranking_account (
    session_mode TEXT NOT NULL,
    session_key TEXT NOT NULL,
    session_label TEXT NOT NULL,
    PRIMARY KEY(session_mode,session_key)
) WITHOUT ROWID;
INSERT OR IGNORE INTO ranking_account
SELECT session_mode,catalog_session_key(session_mode,session_label),session_label FROM (
    SELECT session_mode,session_label FROM window_sync_time
    UNION SELECT session_mode,session_label FROM window_membership
    UNION SELECT session_mode,session_label FROM rank_snapshot
    UNION SELECT session_mode,session_label FROM window_removal
    UNION SELECT session_mode,session_label FROM favorite_drop
) ORDER BY session_mode,session_label;

-- Historical complete scrapes are identifiable when every tracked slot survives.
CREATE TEMP TABLE complete_windows AS
SELECT t.term,t.window,t.session_mode,t.session_label,t.last_pruned_at
FROM window_sync_time t JOIN rank_snapshot r USING(term,window,session_mode,session_label)
WHERE r.scraped_at=t.last_pruned_at AND t.last_pruned_at>0
GROUP BY t.term,t.window,t.session_mode,t.session_label
HAVING COUNT(*)=100 AND COUNT(DISTINCT r.rank)=100;
