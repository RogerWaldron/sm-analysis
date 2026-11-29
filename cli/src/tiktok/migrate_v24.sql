-- Bind the spelling used by a surviving observation before a later topic deletion can clear it.
UPDATE window_recovery AS b SET digest_topic=(
    SELECT o.topic FROM account_check c JOIN observation o ON o.check_id=c.id
    WHERE (c.platform,c.handle,c.checked,c.session_mode,c.session_key,c.digest)=
          (b.platform,b.handle,b.checked,b.session_mode,b.session_key,b.digest)
      AND (c.scope=b.scope OR c.scope='post:'||o.post)
    ORDER BY c.id LIMIT 1
) WHERE digest_topic IS NULL;

-- Normalize ownership only. Original observation paths are part of their replay digests.
-- Disagreeing historical claims require a new explicit attachment to authorize removal.
CREATE TEMP TABLE normalized_media_claim AS
SELECT platform,post,catalog_media_path(path) AS location,MAX(root) AS root,
       MIN(discovered) AS discovered,MAX(discovery_active) AS discovery_active,
       CASE WHEN COUNT(identity)=COUNT(*) AND MIN(identity)=MAX(identity) THEN MIN(identity) END AS identity
FROM managed_media_file GROUP BY platform,post,location;
DELETE FROM managed_media_file;
INSERT INTO managed_media_file(platform,post,path,root,discovered,discovery_active,identity)
SELECT platform,post,location,root,discovered,discovery_active,identity FROM normalized_media_claim;
DROP TABLE normalized_media_claim;

CREATE TABLE IF NOT EXISTS used_default_media_root(path TEXT PRIMARY KEY) WITHOUT ROWID;
PRAGMA user_version=24;
