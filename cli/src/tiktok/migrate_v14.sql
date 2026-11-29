-- Reconcile equivalent account labels across all ranking tables. Keep one
-- display spelling for each identity and retain chronological rank evidence.
CREATE TEMP TABLE ranking_labels AS
SELECT session_mode, session_label, catalog_session_key(session_mode,session_label) AS session_key,
       MAX(stamp) AS stamp FROM (
 SELECT session_mode,session_label,latest_at AS stamp FROM window_sync_time
 UNION ALL SELECT session_mode,session_label,last_seen_at FROM window_membership
 UNION ALL SELECT session_mode,session_label,scraped_at FROM rank_snapshot
 UNION ALL SELECT session_mode,session_label,dropped_at FROM favorite_drop
) GROUP BY session_mode,session_label;
CREATE TEMP TABLE ranking_aliases AS
SELECT session_mode, session_label,
 FIRST_VALUE(session_label) OVER (
   PARTITION BY session_mode,session_key ORDER BY stamp DESC,session_label COLLATE BINARY
 ) AS canonical_label FROM ranking_labels;

CREATE TEMP TABLE new_sync AS
SELECT t.term,t.window,t.session_mode,a.canonical_label AS session_label,
 MAX(t.latest_at) AS latest_at,MAX(t.last_pruned_at) AS last_pruned_at
FROM window_sync_time t JOIN ranking_aliases a USING(session_mode,session_label)
GROUP BY t.term,t.window,t.session_mode,a.canonical_label;
DELETE FROM window_sync_time;
INSERT INTO window_sync_time SELECT * FROM new_sync;

CREATE TEMP TABLE new_rank AS
SELECT term,window,session_mode,canonical_label AS session_label,platform,post,scraped_at,rank,check_id,frozen
FROM (
 SELECT r.*,a.canonical_label,
 ROW_NUMBER() OVER(PARTITION BY r.term,r.window,r.session_mode,a.canonical_label,r.platform,r.post,r.scraped_at
 ORDER BY r.rowid DESC) AS choice
 FROM rank_snapshot r JOIN ranking_aliases a USING(session_mode,session_label)
) WHERE choice=1;
DELETE FROM rank_snapshot;
INSERT INTO rank_snapshot(term,window,session_mode,session_label,platform,post,scraped_at,rank,check_id,frozen)
SELECT * FROM new_rank;

CREATE TEMP TABLE new_membership AS
SELECT term,window,session_mode,canonical_label AS session_label,platform,post,status,current_rank,
 first_at,last_at,removed_at FROM (
 SELECT m.*,a.canonical_label,
 MIN(m.first_seen_at) OVER w AS first_at, MAX(m.last_seen_at) OVER w AS last_at,
 MAX(m.removed_through) OVER w AS removed_at,
 ROW_NUMBER() OVER (PARTITION BY m.term,m.window,m.session_mode,a.canonical_label,m.platform,m.post
 ORDER BY MAX(m.last_seen_at,m.removed_through) DESC,m.rowid DESC) AS choice
 FROM window_membership m JOIN ranking_aliases a USING(session_mode,session_label)
 WINDOW w AS (PARTITION BY m.term,m.window,m.session_mode,a.canonical_label,m.platform,m.post)
) WHERE choice=1;
DELETE FROM window_membership;
INSERT INTO window_membership(term,window,session_mode,session_label,platform,post,status,current_rank,first_seen_at,last_seen_at,removed_through)
SELECT * FROM new_membership;

CREATE TEMP TABLE new_drop AS
SELECT DISTINCT d.term,d.window,d.session_mode,a.canonical_label,d.platform,d.post,d.dropped_at
FROM favorite_drop d JOIN ranking_aliases a USING(session_mode,session_label);
DELETE FROM favorite_drop;
INSERT INTO favorite_drop SELECT * FROM new_drop;

CREATE TABLE window_removal (
 term TEXT NOT NULL, window TEXT NOT NULL, session_mode TEXT NOT NULL, session_label TEXT NOT NULL,
 platform TEXT NOT NULL, post TEXT NOT NULL, removed_at INTEGER NOT NULL,
 PRIMARY KEY(term,window,session_mode,session_label,platform,post),
 FOREIGN KEY(platform,post) REFERENCES video(platform,post) ON DELETE CASCADE
);
-- An existing shared post with an older observation and no matching membership
-- was already pruned when another window or account kept the video alive.
INSERT OR IGNORE INTO window_removal
SELECT t.term,t.window,t.session_mode,t.session_label,o.platform,o.post,t.last_pruned_at
FROM window_sync_time t JOIN observed_video o ON o.session_mode=t.session_mode
 AND catalog_session_key(o.session_mode,o.session_label)=catalog_session_key(t.session_mode,t.session_label)
 AND LOWER(TRIM(COALESCE(o.topic,'')))=t.term AND o.checked<=t.last_pruned_at
JOIN video v ON v.platform=o.platform AND v.post=o.post
JOIN window_membership other ON other.platform=o.platform AND other.post=o.post
 AND other.term=t.term AND other.window=t.window
 AND (other.session_mode,other.session_label)!=(t.session_mode,t.session_label)
WHERE t.last_pruned_at>0 AND NOT EXISTS (
 SELECT 1 FROM window_membership m WHERE (m.term,m.window,m.session_mode,m.session_label,m.platform,m.post)=
 (t.term,t.window,t.session_mode,t.session_label,o.platform,o.post)
) AND ((t.window='tiktok' AND o.platform='tiktok') OR (t.window='youtube_shorts' AND o.platform='youtube' AND LOWER(COALESCE(v.creative_format,'')) LIKE '%short%')
 OR (t.window='youtube_long' AND o.platform='youtube' AND LOWER(COALESCE(v.creative_format,'')) LIKE '%long%'));

DROP TABLE ranking_labels;
DROP TABLE ranking_aliases;
DROP TABLE new_sync;
DROP TABLE new_rank;
DROP TABLE new_membership;
DROP TABLE new_drop;
PRAGMA user_version=14;
