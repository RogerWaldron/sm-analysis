CREATE INDEX IF NOT EXISTS account_check_window_identity
    ON account_check(platform,scope,checked,session_mode,session_key,id);

-- Schema 19 allowed the same window entry to be submitted again under another
-- handle. The first accepted check owns this identity, including on replay.
CREATE TEMP TABLE duplicate_window_check AS
WITH checks AS (
    SELECT id,scope,MIN(id) OVER (
        PARTITION BY platform,scope,checked,session_mode,session_key) AS original_id
    FROM account_check WHERE scope LIKE 'post:%:window:%'
)
SELECT id,scope,original_id FROM checks WHERE id!=original_id;
INSERT INTO superseded_window_check SELECT id,scope FROM duplicate_window_check;
UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT id FROM duplicate_window_check);
UPDATE rank_snapshot AS r SET check_id=d.original_id FROM duplicate_window_check d WHERE r.check_id=d.id;

-- Some older rank snapshots reused an identical single-post observation.
WITH legacy AS (
    SELECT r.*, 'post:'||r.post||':window:'||length(r.window)||':'||r.window||':'||r.term AS scope,
        catalog_session_key(r.session_mode,r.session_label) AS session_key
    FROM rank_snapshot r
)
INSERT OR IGNORE INTO window_recovery
SELECT r.term,c.platform,r.scope,c.checked,c.session_mode,c.session_key,c.handle,c.session_label,c.digest
FROM legacy r JOIN account_check c ON c.platform=r.platform AND c.checked=r.scraped_at
    AND c.scope='post:'||r.post AND c.session_mode=r.session_mode AND c.session_key=r.session_key
JOIN observation o ON o.check_id=c.id AND o.post=r.post
    AND (r.check_id=c.id OR (r.check_id IS NULL AND catalog_term(o.topic)=r.term))
WHERE NOT EXISTS (SELECT 1 FROM account_check w WHERE w.platform=c.platform AND w.scope=r.scope
    AND w.checked=c.checked AND w.session_mode=c.session_mode AND w.session_key=c.session_key);

-- Undo a promotion whose only supporting check was retired. Keep independently
-- observed confirmed handles and explicit resolutions to a different handle.
CREATE TEMP TABLE owner_repair AS
SELECT v.platform,v.post,(SELECT c.handle FROM observation o JOIN account_check c ON c.id=o.check_id
    WHERE (o.platform,o.post)=(v.platform,v.post) AND c.id NOT IN (SELECT check_id FROM superseded_window_check)
    ORDER BY (c.handle NOT IN ('youtube_creator','youtube_shorts','unknown')) DESC,c.checked DESC,c.id DESC LIMIT 1) AS handle
FROM video v WHERE v.platform='youtube' AND EXISTS (
    SELECT 1 FROM observation o JOIN account_check c ON c.id=o.check_id JOIN superseded_window_check s ON c.id=s.check_id
    WHERE (o.platform,o.post,c.handle)=(v.platform,v.post,v.handle))
    AND NOT EXISTS (SELECT 1 FROM observation o JOIN account_check c ON c.id=o.check_id
        WHERE (o.platform,o.post,c.handle)=(v.platform,v.post,v.handle) AND c.id NOT IN (SELECT check_id FROM superseded_window_check));
UPDATE video AS v SET handle=r.handle FROM owner_repair r
WHERE (r.platform,r.post)=(v.platform,v.post) AND r.handle IS NOT NULL;

WITH changed(platform,post) AS (
    SELECT platform,post FROM owner_repair UNION
    SELECT platform,post FROM observation WHERE check_id IN window_check_review UNION
    SELECT platform,post FROM observation WHERE check_id IN (SELECT id FROM duplicate_window_check)
)
INSERT OR IGNORE INTO pending_hashtag_export
SELECT catalog_term(COALESCE(NULLIF(TRIM(topic),''),'Uncategorized')),platform
    FROM observation JOIN changed USING(platform,post)
UNION SELECT term,platform FROM window_membership JOIN changed USING(platform,post);
DROP TABLE owner_repair;
DROP TABLE duplicate_window_check;
PRAGMA user_version=20;
