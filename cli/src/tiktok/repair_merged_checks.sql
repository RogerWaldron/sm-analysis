-- A merged absence can describe either a rejected completion or an accepted partial.
-- The old heuristic archived some of these after canonicalizing their original scope.
INSERT OR IGNORE INTO window_check_review
SELECT c.id FROM observation o JOIN account_check c ON c.id=o.check_id
LEFT JOIN superseded_window_check s ON s.check_id=c.id
JOIN completed_ranking w ON w.term=catalog_term(o.topic) AND w.scraped_at=c.checked
    AND c.session_mode=w.session_mode AND c.session_key=catalog_session_key(w.session_mode,w.session_label)
WHERE legacy_term(o.topic)!=w.term AND EXISTS (
    SELECT 1 FROM topic_export_alias WHERE term=w.term AND legacy_term(alias)!=term)
    AND COALESCE(s.original_scope,c.scope)='post:'||o.post||':window:'||length(w.window)||':'||w.window||':'||w.term
    AND NOT EXISTS (SELECT 1 FROM json_each(w.assignments) WHERE key=o.post)
    AND (s.check_id IS NOT NULL OR EXISTS (SELECT 1 FROM window_removal r WHERE
        (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.removed_at)=
        (w.term,w.window,w.session_mode,w.session_label,o.platform,o.post,c.checked)))
    AND NOT EXISTS (SELECT 1 FROM rank_snapshot WHERE check_id=c.id);

-- Keep both records when another check already occupies the original identity.
UPDATE account_check AS c SET scope=s.original_scope FROM superseded_window_check s
WHERE c.id=s.check_id AND c.id IN window_check_review AND NOT EXISTS (
    SELECT 1 FROM account_check other WHERE (other.platform,other.handle,other.scope,other.checked,other.session_mode,other.session_key)=
        (c.platform,c.handle,s.original_scope,c.checked,c.session_mode,c.session_key) AND other.id!=c.id);
DELETE FROM superseded_window_check AS s WHERE check_id IN window_check_review
    AND EXISTS (SELECT 1 FROM account_check WHERE id=s.check_id AND scope=s.original_scope);
