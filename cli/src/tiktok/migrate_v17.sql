-- Remember prior spellings so regeneration can retire only exports owned by this topic.
CREATE TABLE IF NOT EXISTS topic_export_alias (
    term TEXT NOT NULL, alias TEXT NOT NULL, PRIMARY KEY(term,alias)
) WITHOUT ROWID;
WITH spellings(raw) AS (
    SELECT term FROM window_membership UNION SELECT term FROM rank_snapshot
    UNION SELECT term FROM favorite_drop UNION SELECT term FROM window_removal
    UNION SELECT term FROM completed_ranking UNION SELECT term FROM legacy_ranking_cutoff
    UNION SELECT term FROM window_sync_time UNION SELECT topic FROM observation
    UNION SELECT query FROM niche_suggestion UNION SELECT query FROM niche_creator
    UNION SELECT term FROM opportunity_keyword UNION SELECT term FROM topic_state
)
INSERT OR IGNORE INTO topic_export_alias
SELECT catalog_term(raw),raw FROM spellings WHERE raw!=catalog_term(raw);

CREATE TEMP TABLE affected_term(term TEXT PRIMARY KEY);
INSERT INTO affected_term
SELECT catalog_term(term) FROM (
    SELECT term FROM window_membership UNION SELECT term FROM rank_snapshot UNION SELECT term FROM favorite_drop
    UNION SELECT term FROM window_removal UNION SELECT term FROM completed_ranking
    UNION SELECT term FROM window_sync_time UNION SELECT term FROM legacy_ranking_cutoff
) WHERE term!=catalog_term(term) GROUP BY catalog_term(term);

-- v17 catalogs may already have merged ranking keys. Legacy observations can
-- also be the only record of the spelling which previously escaped a prune.
INSERT OR IGNORE INTO affected_term SELECT term FROM topic_export_alias WHERE legacy_term(alias)!=term;

INSERT INTO topic_state SELECT catalog_term(term),status,updated_at FROM topic_state
WHERE term!=catalog_term(term) ORDER BY updated_at,term
ON CONFLICT(term) DO UPDATE SET status=excluded.status,updated_at=excluded.updated_at
WHERE excluded.updated_at>topic_state.updated_at;
DELETE FROM topic_state WHERE term!=catalog_term(term);

INSERT INTO opportunity_keyword SELECT catalog_term(term),category,phrase,created_at FROM opportunity_keyword
WHERE term!=catalog_term(term)
ON CONFLICT(term,category,phrase) DO UPDATE SET created_at=MAX(created_at,excluded.created_at);
DELETE FROM opportunity_keyword WHERE term!=catalog_term(term);

INSERT INTO window_sync_time SELECT catalog_term(term),window,session_mode,session_label,latest_at,last_pruned_at
FROM window_sync_time WHERE term!=catalog_term(term)
ON CONFLICT DO UPDATE SET latest_at=MAX(latest_at,excluded.latest_at),last_pruned_at=MAX(last_pruned_at,excluded.last_pruned_at);
DELETE FROM window_sync_time WHERE term!=catalog_term(term);

INSERT INTO legacy_ranking_cutoff SELECT catalog_term(term),window,session_mode,session_label,cutoff
FROM legacy_ranking_cutoff WHERE term!=catalog_term(term)
ON CONFLICT DO UPDATE SET cutoff=MAX(cutoff,excluded.cutoff);
DELETE FROM legacy_ranking_cutoff WHERE term!=catalog_term(term);

-- For competing complete payloads at the same instant, prefer the already canonical spelling.
CREATE TEMP TABLE accepted_position (
    term TEXT,window TEXT,session_mode TEXT,session_label TEXT,scraped_at INTEGER,
    post TEXT,rank INTEGER,source_term TEXT,
    PRIMARY KEY(term,window,session_mode,session_label,scraped_at,post)
) WITHOUT ROWID;
WITH completions AS (
    SELECT *,ROW_NUMBER() OVER (PARTITION BY catalog_term(term),window,session_mode,session_label,scraped_at
        ORDER BY (term=catalog_term(term)) DESC,term) AS winner
    FROM completed_ranking WHERE catalog_term(term) IN affected_term
)
INSERT INTO accepted_position SELECT catalog_term(c.term),c.window,c.session_mode,c.session_label,
    c.scraped_at,j.key,j.value,c.term FROM completions c,json_each(c.assignments) j WHERE c.winner=1;
INSERT OR IGNORE INTO completed_ranking SELECT catalog_term(term),window,session_mode,session_label,scraped_at,assignments
FROM completed_ranking WHERE term!=catalog_term(term) ORDER BY term;
DELETE FROM completed_ranking WHERE term!=catalog_term(term);

-- Absence in a competing window cannot override a positive assignment in the winner.
DELETE FROM window_removal AS r WHERE EXISTS (
    SELECT 1 FROM accepted_position WHERE (term,window,session_mode,session_label,scraped_at,post)=
        (catalog_term(r.term),r.window,r.session_mode,r.session_label,r.removed_at,r.post));
DELETE FROM favorite_drop AS d WHERE EXISTS (
    SELECT 1 FROM accepted_position WHERE (term,window,session_mode,session_label,scraped_at,post)=
        (catalog_term(d.term),d.window,d.session_mode,d.session_label,d.dropped_at,d.post));
UPDATE window_membership AS m SET removed_through=COALESCE((
    SELECT MAX(c.scraped_at) FROM completed_ranking c WHERE
        (c.term,c.window,c.session_mode,c.session_label)=(catalog_term(m.term),m.window,m.session_mode,m.session_label)
        AND c.scraped_at<m.removed_through AND NOT EXISTS (
            SELECT 1 FROM accepted_position a WHERE (a.term,a.window,a.session_mode,a.session_label,a.scraped_at,a.post)=
                (c.term,c.window,c.session_mode,c.session_label,c.scraped_at,m.post))
),0) WHERE EXISTS (
    SELECT 1 FROM accepted_position WHERE (term,window,session_mode,session_label,scraped_at,post)=
        (catalog_term(m.term),m.window,m.session_mode,m.session_label,m.removed_through,m.post));

INSERT OR IGNORE INTO favorite_drop SELECT catalog_term(term),window,session_mode,session_label,platform,post,dropped_at
FROM favorite_drop WHERE term!=catalog_term(term);
DELETE FROM favorite_drop WHERE term!=catalog_term(term);

INSERT INTO window_removal SELECT catalog_term(term),window,session_mode,session_label,platform,post,removed_at
FROM window_removal WHERE term!=catalog_term(term)
ON CONFLICT DO UPDATE SET removed_at=MAX(removed_at,excluded.removed_at);
DELETE FROM window_removal WHERE term!=catalog_term(term);

INSERT INTO window_membership(term,window,session_mode,session_label,platform,post,status,current_rank,first_seen_at,last_seen_at,removed_through)
SELECT catalog_term(term),window,session_mode,session_label,platform,post,status,current_rank,first_seen_at,last_seen_at,removed_through
FROM window_membership WHERE term!=catalog_term(term) ORDER BY term
ON CONFLICT DO UPDATE SET
    first_seen_at=MIN(first_seen_at,excluded.first_seen_at),last_seen_at=MAX(last_seen_at,excluded.last_seen_at),
    removed_through=MAX(removed_through,excluded.removed_through),
    status=CASE WHEN excluded.last_seen_at>last_seen_at THEN excluded.status ELSE status END,
    current_rank=CASE WHEN excluded.last_seen_at>last_seen_at THEN excluded.current_rank ELSE current_rank END;
DELETE FROM window_membership WHERE term!=catalog_term(term);

-- Resolve each timestamp against its saved completion, then keep one post per position.
-- A frozen same-time absence is historical evidence and does not own a position.
CREATE TEMP TABLE merged_ranks AS
WITH candidates AS (
    SELECT r.*,catalog_term(r.term) AS canonical,r.rowid AS original_id,
        a.source_term,
        EXISTS (SELECT 1 FROM favorite_drop d WHERE
            (d.term,d.window,d.session_mode,d.session_label,d.platform,d.post,d.dropped_at)=
            (catalog_term(r.term),r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at)) AS absent
    FROM rank_snapshot r
    LEFT JOIN accepted_position a ON (a.term,a.window,a.session_mode,a.session_label,a.scraped_at,a.post)=
        (catalog_term(r.term),r.window,r.session_mode,r.session_label,r.scraped_at,r.post)
    LEFT JOIN completed_ranking c ON (c.term,c.window,c.session_mode,c.session_label,c.scraped_at)=
        (catalog_term(r.term),r.window,r.session_mode,r.session_label,r.scraped_at)
    WHERE catalog_term(r.term) IN affected_term AND
        (c.assignments IS NULL OR a.rank=r.rank OR absent)
), by_post AS (
    SELECT *,ROW_NUMBER() OVER (PARTITION BY canonical,window,session_mode,session_label,post,scraped_at
        ORDER BY (term=source_term) DESC,(term=canonical) DESC,term,original_id) AS post_choice FROM candidates
), by_rank AS (
    SELECT *,ROW_NUMBER() OVER (PARTITION BY canonical,window,session_mode,session_label,scraped_at,rank,CASE WHEN absent THEN post END
        ORDER BY (term=source_term) DESC,(term=canonical) DESC,term,original_id) AS rank_choice FROM by_post WHERE post_choice=1
)
SELECT canonical,window,session_mode,session_label,platform,post,scraped_at,rank,check_id,frozen FROM by_rank WHERE rank_choice=1;
DELETE FROM rank_snapshot WHERE catalog_term(term) IN affected_term;
INSERT INTO rank_snapshot(term,window,session_mode,session_label,platform,post,scraped_at,rank,check_id,frozen)
SELECT * FROM merged_ranks;
DROP TABLE merged_ranks;
