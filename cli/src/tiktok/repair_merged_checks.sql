-- In previously merged catalogs, a surviving alias observation and a completed
-- window that omitted it can still identify a displaced, unranked measurement.
INSERT OR IGNORE INTO superseded_window_check
SELECT c.id,c.scope FROM observation o JOIN account_check c ON c.id=o.check_id
JOIN completed_ranking w ON w.term=catalog_term(o.topic) AND w.scraped_at=c.checked AND c.session_mode=w.session_mode
    AND c.session_key=catalog_session_key(w.session_mode,w.session_label)
WHERE (SELECT user_version FROM pragma_user_version) IN (17,18)
    AND legacy_term(o.topic)!=w.term AND w.term IN affected_term
    AND canonical_window_scope(c.scope)='post:'||o.post||':window:'||length(w.window)||':'||w.window||':'||w.term
    AND NOT EXISTS (SELECT 1 FROM json_each(w.assignments) WHERE key=o.post)
    AND EXISTS (SELECT 1 FROM window_removal r WHERE
        (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.removed_at)=
        (w.term,w.window,w.session_mode,w.session_label,o.platform,o.post,c.checked))
    AND NOT EXISTS (SELECT 1 FROM rank_snapshot WHERE check_id=c.id);
UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT check_id FROM superseded_window_check)
    AND scope LIKE 'post:%:window:%';

