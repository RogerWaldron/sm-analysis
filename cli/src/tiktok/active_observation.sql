-- Retain the original measurements and scope for displaced checks, while keeping
-- exactly one active check for each canonical idempotency key.
CREATE TABLE IF NOT EXISTS superseded_window_check (
    check_id INTEGER PRIMARY KEY REFERENCES account_check(id) ON DELETE CASCADE,
    original_scope TEXT NOT NULL
);
CREATE VIEW IF NOT EXISTS active_observation AS SELECT o.* FROM observation o
WHERE NOT EXISTS (SELECT 1 FROM superseded_window_check s WHERE s.check_id=o.check_id);
