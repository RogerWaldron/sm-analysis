-- Older non-favorite ranks did not store a check ID. A prior single-post check
-- could have supplied the rank even if its observation had a different topic.
CREATE TEMP TABLE rank_candidate AS
WITH ranks AS (
    SELECT r.*, 'post:'||r.post||':window:'||length(r.window)||':'||r.window||':'||r.term AS scope,
        catalog_session_key(r.session_mode,r.session_label) AS session_key
    FROM rank_snapshot r
)
SELECT r.term,r.scope,c.platform,c.checked,c.session_mode,c.session_key,c.id,c.digest,
       r.check_id AS linked, c.scope!=r.scope AS single_post
FROM ranks r JOIN account_check c ON c.platform=r.platform AND c.checked=r.scraped_at
    AND c.session_mode=r.session_mode AND c.session_key=r.session_key AND c.status='complete'
    AND c.scope IN (r.scope,'post:'||r.post)
JOIN observation o ON o.check_id=c.id AND o.post=r.post;
CREATE INDEX rank_candidate_identity ON rank_candidate(platform,scope,checked,session_mode,session_key,id);

-- A dedicated check that already existed when a single-post check was created
-- takes precedence on every replay. A linked rank identifies its source directly.
DELETE FROM rank_candidate AS s WHERE single_post AND linked IS NULL AND EXISTS (
    SELECT 1 FROM rank_candidate w WHERE (s.platform,s.scope,s.checked,s.session_mode,s.session_key)=
        (w.platform,w.scope,w.checked,w.session_mode,w.session_key) AND NOT w.single_post AND w.id<s.id
);
CREATE TEMP TABLE rank_choice AS
WITH candidates AS (
    SELECT c.*,b.digest AS bound_digest FROM rank_candidate c LEFT JOIN window_recovery b
        USING(platform,scope,checked,session_mode,session_key)
)
SELECT term,platform,scope,checked,session_mode,session_key,
    CASE WHEN MAX(linked) IS NOT NULL THEN MAX(CASE WHEN id=linked THEN id END)
         WHEN COUNT(DISTINCT bound_digest)=1 THEN MIN(CASE WHEN digest=bound_digest THEN id END)
         WHEN COUNT(DISTINCT digest)=1 THEN MIN(id) END AS winner
FROM candidates GROUP BY term,platform,scope,checked,session_mode,session_key
HAVING MAX(single_post);

-- Preserve evidence left by older migrations for a check that no longer exists.
DELETE FROM rank_choice AS r WHERE EXISTS (
    SELECT 1 FROM window_recovery b WHERE (b.platform,b.scope,b.checked,b.session_mode,b.session_key)=
        (r.platform,r.scope,r.checked,r.session_mode,r.session_key) AND NOT EXISTS (
        SELECT 1 FROM rank_candidate c WHERE (c.platform,c.scope,c.checked,c.session_mode,c.session_key,c.digest)=
            (b.platform,b.scope,b.checked,b.session_mode,b.session_key,b.digest)))
    OR (EXISTS (SELECT 1 FROM unverifiable_window_entry u WHERE (u.scope,u.checked,u.session_mode,u.session_key)=
        (r.scope,r.checked,r.session_mode,r.session_key)) AND NOT EXISTS (
        SELECT 1 FROM rank_candidate c WHERE (c.platform,c.scope,c.checked,c.session_mode,c.session_key,c.id)=
            (r.platform,r.scope,r.checked,r.session_mode,r.session_key,c.linked)));

-- Replace inferred bindings only where the original checks still survive. An
-- ambiguous entry remains sealed and both observations remain available for review.
DELETE FROM window_recovery WHERE (platform,scope,checked,session_mode,session_key) IN
    (SELECT platform,scope,checked,session_mode,session_key FROM rank_choice);
INSERT OR IGNORE INTO unverifiable_window_entry SELECT term,scope,checked,session_mode,session_key
    FROM rank_choice WHERE winner IS NULL;
INSERT OR IGNORE INTO window_check_review SELECT c.id FROM rank_candidate c
    JOIN rank_choice r USING(platform,scope,checked,session_mode,session_key) WHERE r.winner IS NULL;
INSERT INTO window_recovery(term,platform,scope,checked,session_mode,session_key,handle,session_label,digest)
    SELECT r.term,c.platform,r.scope,c.checked,c.session_mode,c.session_key,c.handle,c.session_label,c.digest
    FROM rank_choice r JOIN account_check c ON c.id=r.winner;

-- A favorite linked directly to its single-post check provides positive evidence
-- against an additional window-scoped replay.
INSERT OR IGNORE INTO superseded_window_check
    SELECT c.id,c.scope FROM rank_candidate c JOIN rank_choice r USING(platform,scope,checked,session_mode,session_key)
    WHERE NOT c.single_post AND c.linked=r.winner AND c.id!=r.winner;
INSERT OR IGNORE INTO pending_hashtag_export
    SELECT catalog_export_term(o.topic),o.platform FROM observation o JOIN observation changed USING(platform,post)
    WHERE changed.check_id IN (SELECT id FROM rank_candidate WHERE NOT single_post AND linked IS NOT NULL AND id!=linked)
    UNION SELECT m.term,m.platform FROM window_membership m JOIN observation changed USING(platform,post)
    WHERE changed.check_id IN (SELECT id FROM rank_candidate WHERE NOT single_post AND linked IS NOT NULL AND id!=linked);
UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT check_id FROM superseded_window_check)
    AND scope LIKE 'post:%:window:%';
DROP TABLE rank_choice;
DROP TABLE rank_candidate;
