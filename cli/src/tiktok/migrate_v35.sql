-- Keep topic identities and outstanding refresh revisions while extending the status check.
CREATE TEMP TABLE topic_state_backup AS
SELECT s.term, s.status, s.updated_at, r.revision
FROM topic_state s LEFT JOIN topic_refresh_revision r USING (term);

DROP TABLE topic_refresh_revision;
DROP TABLE topic_state;

CREATE TABLE topic_state (
    term TEXT PRIMARY KEY,
    status TEXT NOT NULL CHECK(status IN ('active', 'saved', 'archived')),
    updated_at INTEGER NOT NULL
);
CREATE TABLE topic_refresh_revision (
    term TEXT PRIMARY KEY REFERENCES topic_state(term) ON DELETE CASCADE,
    revision TEXT NOT NULL DEFAULT (hex(randomblob(16)))
);
INSERT INTO topic_state SELECT term, status, updated_at FROM topic_state_backup;
INSERT INTO topic_refresh_revision SELECT term, COALESCE(revision, hex(randomblob(16))) FROM topic_state_backup;
DROP TABLE topic_state_backup;

CREATE TRIGGER start_topic_revision AFTER INSERT ON topic_state
BEGIN
    INSERT INTO topic_refresh_revision(term) VALUES (NEW.term);
END;
CREATE TRIGGER change_topic_revision AFTER UPDATE OF status ON topic_state
WHEN NEW.status <> OLD.status
BEGIN
    UPDATE topic_refresh_revision SET revision = hex(randomblob(16)) WHERE term = NEW.term;
END;

PRAGMA user_version = 35;
