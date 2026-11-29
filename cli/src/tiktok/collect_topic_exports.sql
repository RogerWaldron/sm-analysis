-- Capture dependencies before pruning can remove their last observation.
CREATE TEMP TABLE changed_post(platform TEXT,post TEXT,PRIMARY KEY(platform,post)) WITHOUT ROWID;
INSERT OR IGNORE INTO changed_post
    SELECT platform,post FROM window_membership WHERE catalog_term(term) IN affected_term
    UNION SELECT platform,post FROM window_removal WHERE catalog_term(term) IN affected_term
    UNION SELECT platform,post FROM rank_snapshot WHERE catalog_term(term) IN affected_term
    UNION SELECT platform,post FROM observation WHERE catalog_term(topic) IN affected_term
    UNION SELECT CASE w.window WHEN 'tiktok' THEN 'tiktok' ELSE 'youtube' END,j.key
        FROM completed_ranking w,json_each(w.assignments) j WHERE catalog_term(w.term) IN affected_term;
INSERT OR IGNORE INTO pending_hashtag_export
    SELECT catalog_term(COALESCE(NULLIF(trim(topic),''),'Uncategorized')),platform
        FROM observation JOIN changed_post USING(platform,post)
    UNION SELECT catalog_term(term),platform FROM window_membership JOIN changed_post USING(platform,post);

