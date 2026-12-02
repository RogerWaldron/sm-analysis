DROP TRIGGER change_topic_revision;
CREATE TRIGGER change_topic_revision AFTER UPDATE OF status ON topic_state
WHEN NEW.status <> OLD.status
BEGIN
    UPDATE topic_refresh_revision SET revision = hex(randomblob(16)) WHERE term = NEW.term;
END;

PRAGMA user_version = 34;
