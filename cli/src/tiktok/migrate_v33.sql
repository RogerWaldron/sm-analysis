-- Version 32 still admitted imported marketing styles into the platform format.
UPDATE video AS v
SET creative_style = COALESCE(creative_style, creative_format),
    (creative_format, format_observed_at, format_confirmed) = (
        WITH best AS (
            SELECT format, checked, confirmed FROM format_observation
            WHERE platform = 'youtube' AND post = v.post
            ORDER BY confirmed DESC, checked DESC, (format = 'YouTube Long-Form') DESC LIMIT 1
        )
        SELECT (SELECT format FROM best), (SELECT checked FROM best), COALESCE((SELECT confirmed FROM best), 0)
    )
WHERE platform = 'youtube' AND format_observed_at IS NOT NULL
  AND instr(lower(creative_format), 'short') = 0 AND instr(lower(creative_format), 'long') = 0;

-- A request may finish after the same term has been deleted and saved again.
CREATE TABLE IF NOT EXISTS topic_refresh_revision (
    term TEXT PRIMARY KEY REFERENCES topic_state(term) ON DELETE CASCADE,
    revision TEXT NOT NULL DEFAULT (hex(randomblob(16)))
);
INSERT OR IGNORE INTO topic_refresh_revision(term) SELECT term FROM topic_state;
CREATE TRIGGER IF NOT EXISTS start_topic_revision AFTER INSERT ON topic_state
BEGIN
    INSERT OR REPLACE INTO topic_refresh_revision(term) VALUES (NEW.term);
END;
CREATE TRIGGER IF NOT EXISTS change_topic_revision AFTER UPDATE OF status ON topic_state
WHEN NEW.status <> OLD.status
BEGIN
    INSERT OR REPLACE INTO topic_refresh_revision(term) VALUES (NEW.term);
END;

PRAGMA user_version = 33;
