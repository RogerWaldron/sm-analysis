-- Retain the original measurements and scope for displaced checks, while keeping
-- exactly one active check for each canonical idempotency key.
CREATE TABLE IF NOT EXISTS superseded_window_check (
    check_id INTEGER PRIMARY KEY REFERENCES account_check(id) ON DELETE CASCADE,
    original_scope TEXT NOT NULL
);
CREATE TEMP TABLE accepted_check (
    scope TEXT,checked INTEGER,session_mode TEXT,session_key TEXT,
    PRIMARY KEY(scope,checked,session_mode,session_key)
) WITHOUT ROWID;
INSERT INTO accepted_check SELECT 'post:'||post||':window:'||length(window)||':'||window||':'||source_term,
    scraped_at,session_mode,catalog_session_key(session_mode,session_label) FROM accepted_position;

INSERT OR IGNORE INTO superseded_window_check
    SELECT c.id,c.scope FROM account_check c JOIN rejected_scope r USING(scope,checked,session_mode,session_key);
UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT check_id FROM superseded_window_check)
    AND scope LIKE 'post:%:window:%';

CREATE TEMP TABLE check_choice AS
WITH candidates AS (
    SELECT c.*,canonical_window_scope(c.scope) AS canonical,
        EXISTS (SELECT 1 FROM accepted_check a WHERE (a.scope,a.checked,a.session_mode,a.session_key)=
            (c.scope,c.checked,c.session_mode,c.session_key)) AS accepted
    FROM account_check c WHERE EXISTS (SELECT 1 FROM affected_term) AND scope LIKE 'post:%:window:%'
      AND NOT EXISTS (SELECT 1 FROM superseded_window_check WHERE check_id=c.id)
)
SELECT id,scope,canonical,FIRST_VALUE(id) OVER (
    PARTITION BY platform,handle,checked,canonical,session_mode,session_key
    ORDER BY accepted DESC,(scope=canonical) DESC,scope,id) AS winner FROM candidates;

INSERT INTO superseded_window_check SELECT id,scope FROM check_choice WHERE id!=winner;
UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT id FROM check_choice WHERE id!=winner);
UPDATE account_check AS c SET scope=k.canonical FROM check_choice k WHERE c.id=k.id AND k.id=k.winner AND c.scope!=k.canonical;
UPDATE rank_snapshot AS r SET check_id=k.winner FROM check_choice k WHERE r.check_id=k.id AND k.id!=k.winner;
DROP TABLE check_choice;
DROP TABLE rejected_scope;
DROP TABLE accepted_check;

DROP VIEW observed_video;
CREATE VIEW observed_video AS
SELECT o.*,c.checked,c.session_mode,c.session_label FROM observation o JOIN account_check c ON c.id=o.check_id
WHERE NOT EXISTS (SELECT 1 FROM superseded_window_check WHERE check_id=c.id)
  AND (NOT EXISTS (SELECT 1 FROM rank_snapshot r WHERE r.check_id=c.id AND r.frozen=1)
       OR EXISTS (SELECT 1 FROM rank_snapshot r WHERE r.check_id=c.id AND r.frozen=0));

-- v17 may have pruned a winning rank while another topic kept its measurement.
CREATE TEMP TABLE recover_rank AS
SELECT a.*,v.platform,CASE WHEN v.favorite THEN c.id END AS check_id
FROM accepted_position a JOIN account_check c
    ON c.scope='post:'||a.post||':window:'||length(a.window)||':'||a.window||':'||a.term
    AND c.checked=a.scraped_at AND c.session_mode=a.session_mode
    AND c.session_key=catalog_session_key(a.session_mode,a.session_label)
JOIN observation o ON o.check_id=c.id AND o.post=a.post
JOIN video v ON (v.platform,v.post)=(o.platform,o.post)
WHERE (SELECT user_version FROM pragma_user_version)=17
  AND NOT EXISTS (SELECT 1 FROM rank_snapshot r WHERE
    (r.term,r.window,r.session_mode,r.session_label,r.post,r.scraped_at)=
    (a.term,a.window,a.session_mode,a.session_label,a.post,a.scraped_at))
  AND NOT EXISTS (SELECT 1 FROM completed_ranking later WHERE
    (later.term,later.window,later.session_mode,later.session_label)=(a.term,a.window,a.session_mode,a.session_label)
    AND later.scraped_at>a.scraped_at AND NOT EXISTS (SELECT 1 FROM json_each(later.assignments) WHERE key=a.post))
  AND NOT EXISTS (SELECT 1 FROM window_removal later WHERE
    (later.term,later.window,later.session_mode,later.session_label,later.post)=(a.term,a.window,a.session_mode,a.session_label,a.post)
    AND later.removed_at>=a.scraped_at);
INSERT OR IGNORE INTO rank_snapshot(term,window,session_mode,session_label,platform,post,scraped_at,rank,check_id)
    SELECT term,window,session_mode,session_label,platform,post,scraped_at,rank,check_id FROM recover_rank;
INSERT OR IGNORE INTO window_membership(term,window,session_mode,session_label,platform,post,
    status,current_rank,first_seen_at,last_seen_at)
    SELECT term,window,session_mode,session_label,platform,post,
        CASE WHEN rank<=50 THEN 'top50' ELSE 'top100' END,rank,scraped_at,scraped_at
    FROM recover_rank ORDER BY scraped_at;
DROP TABLE recover_rank;
