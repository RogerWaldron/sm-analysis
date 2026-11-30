-- Version 28 could archive two payloads for the same immutable check. Keep its
-- live digest when available, otherwise the first digest accepted into the archive.
DELETE FROM pruned_legacy_sample WHERE rowid IN (
    SELECT sample_id FROM (
        SELECT s.rowid AS sample_id,s.digest,
            COALESCE(c.digest,FIRST_VALUE(s.digest) OVER (
                PARTITION BY s.handle,s.checked,s.scope,s.mode,s.session_key ORDER BY s.rowid)) AS accepted
        FROM pruned_legacy_sample s LEFT JOIN account_check c
        ON (c.platform,c.handle,c.checked,c.scope,c.session_mode,c.session_key)=
           ('youtube',s.handle,s.checked,s.scope,s.mode,s.session_key))
    WHERE digest!=accepted);
CREATE TABLE IF NOT EXISTS pruned_format (
    post TEXT NOT NULL, checked INTEGER NOT NULL, format TEXT NOT NULL, confirmed INTEGER NOT NULL,
    PRIMARY KEY(post,checked,format)
) WITHOUT ROWID;
INSERT INTO pruned_format SELECT post,value->>0,value->>1,MAX(value->>2)
FROM pruned_legacy_sample,json_each(formats) GROUP BY post,value->>0,value->>1
ON CONFLICT(post,checked,format) DO UPDATE SET confirmed=MAX(confirmed,excluded.confirmed);
UPDATE pruned_legacy_sample SET formats='[]' WHERE formats!='[]';
CREATE INDEX IF NOT EXISTS pruned_check_key ON pruned_legacy_sample(handle,checked,scope,mode,session_key);

-- Capture user edits and acquisition evidence once, when the last live row is retired.
CREATE TABLE IF NOT EXISTS pruned_video (
    post TEXT PRIMARY KEY, handle TEXT NOT NULL, attached_movie TEXT, brand TEXT,
    manual_format TEXT, hook_type TEXT, cta_text TEXT, deconstruction_json TEXT, ad_override INTEGER,
    managed TEXT NOT NULL, playback TEXT NOT NULL, comments TEXT NOT NULL
) WITHOUT ROWID;
CREATE TRIGGER IF NOT EXISTS forget_pruned_video AFTER DELETE ON pruned_legacy_sample
WHEN NOT EXISTS (SELECT 1 FROM pruned_legacy_sample WHERE post=OLD.post)
BEGIN
    DELETE FROM pruned_format WHERE post=OLD.post;
    DELETE FROM pruned_video WHERE post=OLD.post;
END;
-- A legacy drop has a dated observation and a sealed absence but no earlier ranked
-- presence. Retained complete assignments also prove presence if snapshots were pruned.
CREATE VIEW IF NOT EXISTS inferred_favorite_drop AS
SELECT d.* FROM favorite_drop d JOIN completed_ranking r USING(term,window,session_mode,session_label)
WHERE d.platform='youtube' AND r.scraped_at=d.dropped_at
    AND NOT EXISTS (SELECT 1 FROM json_each(r.assignments) WHERE key=d.post)
    AND EXISTS (SELECT 1 FROM observed_video o WHERE o.platform=d.platform AND o.post=d.post
        AND catalog_term(o.topic)=d.term AND o.session_mode=d.session_mode
        AND catalog_session_key(o.session_mode,o.session_label)=catalog_session_key(d.session_mode,d.session_label)
        AND o.checked<=d.dropped_at)
    AND NOT EXISTS (SELECT 1 FROM completed_ranking prior,json_each(prior.assignments) a
        WHERE (prior.term,prior.window,prior.session_mode,prior.session_label)=(d.term,d.window,d.session_mode,d.session_label)
        AND prior.scraped_at<=d.dropped_at AND a.key=d.post)
    AND NOT EXISTS (SELECT 1 FROM rank_snapshot s WHERE
        (s.term,s.window,s.session_mode,s.session_label,s.platform,s.post)=(d.term,d.window,d.session_mode,d.session_label,d.platform,d.post)
        AND s.scraped_at<=d.dropped_at);
PRAGMA user_version=29;
