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

