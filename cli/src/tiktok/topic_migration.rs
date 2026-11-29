use super::window_post::WindowPost;
use anyhow::{Result, ensure};
use rusqlite::{Connection, params};

pub(super) fn migrate(tx: &Connection) -> Result<()> {
    tx.create_scalar_function(
        "legacy_term",
        1,
        rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| Ok(ctx.get::<String>(0)?.trim().to_lowercase()),
    )?;
    // Window scopes embed the window name and term. Keep any colliding check's observations and ID.
    tx.create_scalar_function(
        "canonical_window_scope",
        1,
        rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let scope: String = ctx.get(0)?;
            if let Some((prefix, tail)) = scope.split_once(":window:")
                && let Some((length, tail)) = tail.split_once(':')
                && let Some((window, term)) = tail.split_once(':')
                && prefix.starts_with("post:")
                && !prefix[5..].contains(':')
                && length.parse::<usize>() == Ok(window.len())
                && matches!(window, "youtube_long" | "youtube_shorts" | "tiktok")
            {
                return Ok(format!(
                    "{prefix}:window:{length}:{window}:{}",
                    super::topic_key(term)
                ));
            }
            Ok(scope)
        },
    )?;
    let version: i64 = tx.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if version == 18 {
        tx.execute_batch("CREATE TEMP TABLE affected_term(term TEXT PRIMARY KEY);
            INSERT OR IGNORE INTO affected_term SELECT term FROM topic_export_alias WHERE legacy_term(alias)!=term;")?;
        tx.execute_batch(include_str!("collect_topic_exports.sql"))?;
        tx.execute_batch(include_str!("repair_merged_checks.sql"))?;
        tx.execute_batch("CREATE TEMP TABLE accepted_position AS SELECT c.term,c.window,c.session_mode,c.session_label,
            c.scraped_at,j.key AS post FROM completed_ranking c,json_each(c.assignments) j WHERE c.term IN affected_term;")?;
        return finish_migration(tx);
    }
    tx.execute_batch(include_str!("collect_topic_aliases.sql"))?;
    tx.execute_batch(include_str!("collect_topic_exports.sql"))?;
    tx.execute_batch(include_str!("migrate_v17.sql"))?;
    // A suggestion/creator refresh replaces a whole ordered list. Retain one complete list.
    for table in ["niche_suggestion", "niche_creator"] {
        tx.execute_batch(&format!("DELETE FROM {table} WHERE rowid IN (
            SELECT id FROM (SELECT rowid AS id,query,FIRST_VALUE(query) OVER (
                PARTITION BY platform,catalog_term(query),session_mode,session_key
                ORDER BY scraped_at DESC,(query=catalog_term(query)) DESC,query) AS winner FROM {table}
                WHERE catalog_term(query) IN (SELECT term FROM topic_export_alias)) WHERE query!=winner);
            UPDATE {table} SET query=catalog_term(query) WHERE query!=catalog_term(query);"))?;
    }
    tx.execute_batch(include_str!("migrate_window_checks.sql"))?;

    tx.execute_batch(include_str!("repair_merged_checks.sql"))?;
    let mut stmt = tx.prepare("SELECT m.term,m.window,m.session_mode,m.session_label,m.platform,m.post,
        m.first_seen_at,m.last_seen_at,v.favorite FROM window_membership m JOIN video v USING(platform,post)
        WHERE m.term IN affected_term")?;
    let rows = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, i64>(6)?,
                r.get::<_, i64>(7)?,
                r.get::<_, bool>(8)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (term, window, mode, label, platform, id, first, last, favorite) in rows {
        let post = WindowPost {
            term: &term,
            window: &window,
            mode: &mode,
            label: &label,
            platform: &platform,
            post: &id,
        };
        if favorite {
            post.record_later_absences(tx, first.saturating_sub(1))?;
            post.reconcile(tx, last)?;
        } else {
            let key = params![term, window, mode, label, platform, id, first];
            let cutoff: Option<i64> = tx.query_row("SELECT MAX(at) FROM (
                SELECT scraped_at AS at FROM completed_ranking WHERE (term,window,session_mode,session_label)=(?1,?2,?3,?4)
                  AND scraped_at>=?7 AND NOT EXISTS (SELECT 1 FROM json_each(assignments) WHERE key=?6)
                UNION ALL SELECT removed_at FROM window_removal WHERE
                  (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6))",key, |r| r.get(0))?;
            if let Some(at) = cutoff {
                post.prune(tx, at)?;
            }
        }
    }
    reconcile_legacy_observations(tx)?;
    // Rebuild current state from surviving ranks. A partial that lost its only
    // position must also stay out of the per-account legacy fallback.
    tx.execute_batch("CREATE TEMP TABLE rank_bounds AS
        SELECT term,window,session_mode,session_label,platform,post,
            MIN(scraped_at) AS first_at,MAX(scraped_at) AS last_at
        FROM rank_snapshot WHERE term IN affected_term
        GROUP BY term,window,session_mode,session_label,platform,post;
        UPDATE window_membership AS m SET current_rank=r.rank,
            status=CASE WHEN r.rank<=50 THEN 'top50' ELSE 'top100' END,
            first_seen_at=b.first_at,last_seen_at=b.last_at
        FROM rank_bounds b JOIN rank_snapshot r USING(term,window,session_mode,session_label,platform,post)
            JOIN video v USING(platform,post)
        WHERE NOT v.favorite AND r.scraped_at=b.last_at AND
            (m.term,m.window,m.session_mode,m.session_label,m.platform,m.post)=
            (b.term,b.window,b.session_mode,b.session_label,b.platform,b.post);
        CREATE TEMP TABLE lost_rank AS
            SELECT m.rowid AS id,m.* FROM window_membership m JOIN video v USING(platform,post)
            LEFT JOIN rank_bounds b USING(term,window,session_mode,session_label,platform,post)
            WHERE NOT v.favorite AND m.term IN affected_term AND b.last_at IS NULL;
        INSERT INTO window_removal SELECT term,window,session_mode,session_label,platform,post,last_seen_at FROM lost_rank l
            WHERE NOT EXISTS (SELECT 1 FROM accepted_position a WHERE
                (a.term,a.window,a.session_mode,a.session_label,a.post,a.scraped_at)=
                (l.term,l.window,l.session_mode,l.session_label,l.post,l.last_seen_at))
            ON CONFLICT DO UPDATE SET removed_at=MAX(removed_at,excluded.removed_at);
        DELETE FROM window_membership WHERE rowid IN (SELECT id FROM lost_rank);
        DROP TABLE lost_rank;
        DROP TABLE rank_bounds;")?;
    finish_migration(tx)
}

fn finish_migration(tx: &Connection) -> Result<()> {
    tx.execute_batch(
        "INSERT OR IGNORE INTO window_recovery(term,platform,scope,checked,session_mode,session_key,handle,session_label,digest)
            SELECT a.term,c.platform,c.scope,c.checked,c.session_mode,c.session_key,c.handle,c.session_label,c.digest
            FROM accepted_position a JOIN account_check c ON
                c.scope='post:'||a.post||':window:'||length(a.window)||':'||a.window||':'||a.term
                AND c.checked=a.scraped_at AND c.session_mode=a.session_mode
                AND c.session_key=catalog_session_key(a.session_mode,a.session_label)
            WHERE NOT EXISTS (SELECT 1 FROM observation WHERE check_id=c.id);
        INSERT OR IGNORE INTO unverifiable_window_entry
            SELECT a.term,'post:'||a.post||':window:'||length(a.window)||':'||a.window||':'||a.term,
                a.scraped_at,a.session_mode,catalog_session_key(a.session_mode,a.session_label)
            FROM accepted_position a WHERE (SELECT user_version FROM pragma_user_version) IN (17,18)
                AND NOT EXISTS (SELECT 1 FROM rank_snapshot r WHERE (r.term,r.window,r.session_mode,r.session_label,r.post,r.scraped_at)=
                    (a.term,a.window,a.session_mode,a.session_label,a.post,a.scraped_at))
                AND NOT EXISTS (SELECT 1 FROM account_check c WHERE c.scope='post:'||a.post||':window:'||length(a.window)||':'||a.window||':'||a.term
                    AND c.checked=a.scraped_at AND c.session_mode=a.session_mode AND c.session_key=catalog_session_key(a.session_mode,a.session_label))
                AND NOT EXISTS (SELECT 1 FROM completed_ranking later WHERE
                    (later.term,later.window,later.session_mode,later.session_label)=(a.term,a.window,a.session_mode,a.session_label)
                    AND later.scraped_at>a.scraped_at AND NOT EXISTS (SELECT 1 FROM json_each(later.assignments) WHERE key=a.post));
        DELETE FROM account_check WHERE scope LIKE 'post:%:window:%'
            AND NOT EXISTS (SELECT 1 FROM observation WHERE check_id=account_check.id)
            AND NOT EXISTS (SELECT 1 FROM rank_snapshot WHERE check_id=account_check.id);
        INSERT OR IGNORE INTO pending_hashtag_export
            SELECT term,CASE window WHEN 'tiktok' THEN 'tiktok' ELSE 'youtube' END
            FROM completed_ranking WHERE term IN affected_term;
        DROP TABLE accepted_position;
        DROP TABLE affected_term;
        DROP TABLE changed_post;
        PRAGMA user_version=19;",
    )?;
    ensure!(
        !tx.prepare("PRAGMA foreign_key_check")?.exists([])?,
        "topic migration left broken references"
    );
    Ok(())
}

fn reconcile_legacy_observations(tx: &Connection) -> Result<()> {
    // Apply the same account, time and video-format rules used by a live completion.
    let completions = tx
        .prepare(
            "SELECT term,window,session_mode,session_label,scraped_at,assignments
        FROM completed_ranking WHERE term IN affected_term ORDER BY scraped_at",
        )?
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, i64>(4)?,
                r.get::<_, String>(5)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (term, window, mode, label, at, assignments) in completions {
        let ranking = super::RankingWindowArg::parse_db(&window)?;
        let accepted: std::collections::BTreeMap<String, i64> = serde_json::from_str(&assignments)?;
        for id in super::legacy_window_posts(tx, &term, ranking, &mode, &label, at)? {
            if accepted.contains_key(&id) {
                continue;
            }
            let post = WindowPost {
                term: &term,
                window: &window,
                mode: &mode,
                label: &label,
                platform: ranking.platform().as_str(),
                post: &id,
            };
            let favorite: bool = tx.query_row(
                "SELECT favorite FROM video WHERE platform=?1 AND post=?2",
                [post.platform, post.post],
                |r| r.get(0),
            )?;
            if favorite {
                post.record_drop(tx, at)?;
                post.record_later_absences(tx, at)?;
                post.reconcile(tx, at)?;
            } else {
                post.prune(tx, at)?;
            }
        }
    }
    Ok(())
}
