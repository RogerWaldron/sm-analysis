use super::TOP_VISIBLE_RANK;
use anyhow::Result;
use rusqlite::{Connection, params};

/// One post in a single topic, ranking window and research session.
pub(super) struct WindowPost<'a> {
    pub(super) term: &'a str,
    pub(super) window: &'a str,
    pub(super) mode: &'a str,
    pub(super) label: &'a str,
    pub(super) platform: &'a str,
    pub(super) post: &'a str,
}

impl WindowPost<'_> {
    fn key(&self) -> [&str; 6] {
        [
            self.term,
            self.window,
            self.mode,
            self.label,
            self.platform,
            self.post,
        ]
    }

    /// Remove this membership through the complete scrape's observation time.
    /// A later sighting starts a new membership with its own rank history.
    pub(super) fn prune(&self, tx: &Connection, at: i64, legacy: bool) -> Result<bool> {
        let recoverable = legacy && self.platform == "youtube";
        if recoverable { super::legacy_prune::preserve(tx, self, at)?; }
        tx.execute("INSERT INTO window_removal(term,window,session_mode,session_label,platform,post,removed_at)
            VALUES (?1,?2,?3,?4,?5,?6,?7)
            ON CONFLICT(term,window,session_mode,session_label,platform,post) DO UPDATE SET removed_at=MAX(removed_at,excluded.removed_at)",
            params![self.term,self.window,self.mode,self.label,self.platform,self.post,at])?;
        let timed_key = params![
            self.term,
            self.window,
            self.mode,
            self.label,
            self.platform,
            self.post,
            at
        ];
        tx.execute("DELETE FROM rank_snapshot WHERE
            (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6) AND scraped_at<=?7", timed_key)?;
        tx.execute("DELETE FROM window_membership WHERE
            (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6) AND last_seen_at<=?7", timed_key)?;
        tx.execute("UPDATE window_membership SET removed_through=MAX(removed_through,?7),
            first_seen_at=COALESCE((SELECT MIN(scraped_at) FROM rank_snapshot WHERE
                (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6)),last_seen_at)
            WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6)", timed_key)?;

        let shared: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM window_membership WHERE platform=?5 AND post=?6 AND
                 (term,window,session_mode,session_label)!=(?1,?2,?3,?4))
             OR EXISTS(SELECT 1 FROM playlist_entry WHERE platform=?5 AND post=?6)
             OR EXISTS(SELECT 1 FROM active_observation o JOIN account_check c ON c.id=o.check_id
                 WHERE o.platform=?5 AND o.post=?6 AND
                 (catalog_term(o.topic),c.session_mode,catalog_session_key(c.session_mode,c.session_label))!=(?1,?3,catalog_session_key(?3,?4)))",
            self.key(), |row| row.get(0))?;
        if shared {
            return Ok(false);
        }

        let cutoff = params![self.platform, self.post, at];
        tx.execute("DELETE FROM hashtag WHERE platform=?1 AND post=?2 AND check_id IN
            (SELECT c.id FROM account_check c JOIN observation o ON c.id=o.check_id WHERE o.platform=?1 AND o.post=?2 AND c.checked<=?3)", cutoff)?;
        tx.execute("DELETE FROM observation WHERE platform=?1 AND post=?2 AND check_id IN
            (SELECT c.id FROM account_check c JOIN observation o ON c.id=o.check_id WHERE o.platform=?1 AND o.post=?2 AND c.checked<=?3)", cutoff)?;
        let remains: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM active_observation WHERE platform=?1 AND post=?2)
                OR EXISTS(SELECT 1 FROM rank_snapshot WHERE platform=?1 AND post=?2)
                OR EXISTS(SELECT 1 FROM window_membership WHERE platform=?1 AND post=?2)",
            [self.platform, self.post],
            |r| r.get(0),
        )?;
        if remains {
            return Ok(false);
        }
        if recoverable { super::legacy_prune::preserve_video(tx, self.post)?; }
        tx.execute("DELETE FROM hashtag WHERE platform=?1 AND post=?2", [self.platform,self.post])?;
        tx.execute("DELETE FROM observation WHERE platform=?1 AND post=?2", [self.platform,self.post])?;
        tx.execute(
            "DELETE FROM video_comment WHERE platform=?1 AND post=?2",
            [self.platform, self.post],
        )?;
        tx.execute("INSERT OR IGNORE INTO disk_import_exclusion VALUES (?1,?2)", [self.platform,self.post])?;
        Ok(tx.execute(
            "DELETE FROM video WHERE platform=?1 AND post=?2",
            [self.platform, self.post],
        )? > 0)
    }

    pub(super) fn record_drop(&self, tx: &Connection, at: i64) -> Result<()> {
        tx.execute(
            "INSERT OR IGNORE INTO favorite_drop VALUES (?1,?2,?3,?4,?5,?6,?7)",
            params![
                self.term,
                self.window,
                self.mode,
                self.label,
                self.platform,
                self.post,
                at
            ],
        )?;
        Ok(())
    }

    pub(super) fn record_later_absences(&self, tx: &Connection, since: i64) -> Result<()> {
        tx.execute("INSERT OR IGNORE INTO favorite_drop
            SELECT term,window,session_mode,session_label,?5,?6,scraped_at FROM completed_ranking
            WHERE (term,window,session_mode,session_label)=(?1,?2,?3,?4) AND scraped_at>?7
              AND NOT EXISTS (SELECT 1 FROM json_each(assignments) WHERE key=?6)",
            params![self.term,self.window,self.mode,self.label,self.platform,self.post,since])?;
        Ok(())
    }

    /// A complete absence freezes a favorite until its next top-50 sighting in event time.
    pub(super) fn reconcile(&self, tx: &Connection, at: i64) -> Result<bool> {
        let mut stmt = tx.prepare(
            "SELECT scraped_at, rank, check_id IS NOT NULL, frozen FROM rank_snapshot
             WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6)
             UNION ALL SELECT dropped_at,NULL,0,0 FROM favorite_drop
             WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6)
             ORDER BY 1,2",
        )?;
        let events = stmt
            .query_map(self.key(), |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, bool>(2)?,
                    r.get::<_, bool>(3)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut dropped_at = None;
        let mut frozen_at_input = false;
        let mut current_rank = None;
        let mut first_seen = None;
        let mut last_seen = None;
        for (time, rank, favorite_check, was_frozen) in events {
            let Some(rank) = rank else {
                dropped_at = Some(time);
                current_rank = None;
                continue;
            };
            let frozen = dropped_at == Some(time) || (dropped_at.is_some() && favorite_check && rank > TOP_VISIBLE_RANK);
            if frozen != was_frozen {
                tx.execute("UPDATE rank_snapshot SET frozen=?8 WHERE
                     (term,window,session_mode,session_label,platform,post,scraped_at)=(?1,?2,?3,?4,?5,?6,?7)",
                     params![self.term,self.window,self.mode,self.label,self.platform,self.post,time,frozen])?;
            }
            if time == at {
                frozen_at_input = frozen;
            }
            if !frozen {
                dropped_at = None;
                current_rank = Some(rank);
                first_seen.get_or_insert(time);
                last_seen = Some(time);
            }
        }

        // Pre-window observations may have no rank snapshots at all.
        let (legacy_first, legacy_last): (Option<i64>, Option<i64>) = tx.query_row(
            "SELECT MIN(checked),MAX(checked) FROM observed_video WHERE platform=?1 AND post=?2
             AND session_mode=?3 AND catalog_session_key(session_mode,session_label)=catalog_session_key(?3,?4) AND catalog_term(topic)=?5
             AND NOT EXISTS (SELECT 1 FROM rank_snapshot r WHERE r.platform=?1 AND r.post=?2
                             AND r.scraped_at=observed_video.checked AND r.term=?5 AND r.window=?6
                             AND r.session_mode=?3 AND r.session_label=?4)",
            params![
                self.platform,
                self.post,
                self.mode,
                self.label,
                self.term,
                self.window
            ],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let first = first_seen
            .into_iter()
            .chain(legacy_first)
            .min()
            .unwrap_or(at);
        let last = last_seen
            .into_iter()
            .chain(legacy_last)
            .max()
            .unwrap_or(first);
        let status = match current_rank {
            Some(rank) if rank <= TOP_VISIBLE_RANK => "top50",
            Some(_) => "top100",
            None => "dropped",
        };
        tx.execute("INSERT INTO window_membership(term,window,session_mode,session_label,platform,post,
                    status,current_rank,first_seen_at,last_seen_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)
                    ON CONFLICT(term,window,session_mode,session_label,platform,post) DO UPDATE SET
                    status=excluded.status,current_rank=excluded.current_rank,
                    first_seen_at=excluded.first_seen_at,last_seen_at=excluded.last_seen_at",
            params![self.term,self.window,self.mode,self.label,self.platform,self.post,status,current_rank,first,last])?;
        Ok(frozen_at_input)
    }
}
