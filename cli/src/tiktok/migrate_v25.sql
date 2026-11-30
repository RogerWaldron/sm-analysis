CREATE TABLE IF NOT EXISTS format_observation (
    platform TEXT NOT NULL, post TEXT NOT NULL, checked INTEGER NOT NULL,
    format TEXT NOT NULL, confirmed INTEGER NOT NULL,
    PRIMARY KEY(platform,post,checked,format),
    FOREIGN KEY(platform,post) REFERENCES video ON DELETE CASCADE
) WITHOUT ROWID;
-- Seed dated ranking evidence and the surviving format projection. The migration
-- also verifies recoverable formats against the original check digests.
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

PRAGMA user_version=25;
