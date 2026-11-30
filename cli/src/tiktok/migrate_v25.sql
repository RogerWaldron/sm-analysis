CREATE TABLE IF NOT EXISTS format_observation (
    platform TEXT NOT NULL, post TEXT NOT NULL, checked INTEGER NOT NULL,
    format TEXT NOT NULL, confirmed INTEGER NOT NULL,
    PRIMARY KEY(platform,post,checked,format),
    FOREIGN KEY(platform,post) REFERENCES video ON DELETE CASCADE
) WITHOUT ROWID;
-- Seed dated ranking evidence and the surviving format projection. The migration
-- also verifies recoverable single-post formats against the original check digests.
INSERT OR IGNORE INTO format_observation
SELECT platform,post,format_observed_at,creative_format,format_confirmed FROM video
WHERE platform='youtube' AND format_observed_at IS NOT NULL AND creative_format IN ('YouTube Short','YouTube Long-Form');
INSERT OR IGNORE INTO format_observation
SELECT platform,post,scraped_at,CASE window WHEN 'youtube_shorts' THEN 'YouTube Short' ELSE 'YouTube Long-Form' END,0
FROM rank_snapshot WHERE platform='youtube' AND window IN ('youtube_shorts','youtube_long');

CREATE TABLE IF NOT EXISTS window_digest_topic (
    check_id INTEGER PRIMARY KEY REFERENCES account_check(id) ON DELETE CASCADE,
    topic TEXT NOT NULL
);
INSERT OR IGNORE INTO window_digest_topic
SELECT c.id,o.topic FROM account_check c JOIN observation o ON c.id=o.check_id
WHERE c.scope LIKE 'post:%:window:%' AND o.topic IS NOT NULL;

-- Pin legacy aliases only when the current location already has a catalog claim.
UPDATE observation AS o SET movie=catalog_media_path(movie) WHERE movie!=catalog_media_path(movie)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(o.platform,o.post,catalog_media_path(o.movie)));
UPDATE observation AS o SET thumbnail=catalog_media_path(thumbnail) WHERE thumbnail!=catalog_media_path(thumbnail)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(o.platform,o.post,catalog_media_path(o.thumbnail)));
UPDATE video AS v SET attached_movie=catalog_media_path(attached_movie) WHERE attached_movie!=catalog_media_path(attached_movie)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(v.platform,v.post,catalog_media_path(v.attached_movie)));

PRAGMA user_version=25;
