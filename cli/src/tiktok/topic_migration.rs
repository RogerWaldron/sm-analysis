use super::window_post::WindowPost;
use anyhow::{Result, ensure};
use rusqlite::{Connection, params};

pub(super) fn migrate(tx: &Connection) -> Result<()> {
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
    tx.execute_batch(
        "UPDATE OR IGNORE account_check SET scope=canonical_window_scope(scope)
        WHERE scope LIKE 'post:%:window:%' AND scope!=canonical_window_scope(scope);",
    )?;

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
        INSERT INTO window_removal SELECT term,window,session_mode,session_label,platform,post,last_seen_at FROM lost_rank WHERE true
            ON CONFLICT DO UPDATE SET removed_at=MAX(removed_at,excluded.removed_at);
        DELETE FROM window_membership WHERE rowid IN (SELECT id FROM lost_rank);
        DROP TABLE lost_rank;
        DROP TABLE rank_bounds;")?;
    tx.execute_batch("DROP TABLE affected_term; PRAGMA user_version=17;")?;
    ensure!(
        !tx.prepare("PRAGMA foreign_key_check")?.exists([])?,
        "topic migration left broken references"
    );
    Ok(())
}
