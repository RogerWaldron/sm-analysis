// An unranked YouTube observation is removed using a classification inferred at the
// completion time. Keep its original acquisition evidence outside the live catalog
// so a subsequently delivered historical correction can invalidate that decision.
use super::{Platform, WindowPost, ensure_creator_account, observe_format};
use anyhow::{Result, ensure};
use rusqlite::{Connection, params};

pub(super) fn preserve(db: &Connection, post: &WindowPost<'_>, at: i64) -> Result<()> {
    if post.platform != "youtube" {
        return Ok(());
    }
    db.execute("INSERT OR IGNORE INTO pruned_legacy_sample
        SELECT o.post,?1,?2,?3,c.handle,c.checked,c.scope,c.session_mode,c.session_label,c.session_key,c.digest,
               c.status,c.reason,c.source,
               json_object('published',o.published,'title',o.title,'topic',o.topic,'thumbnail',o.thumbnail,
                   'cover',o.cover_url,'movie',o.movie,'known',o.tags_known,'likes',o.likes,
                   'comments',o.comments,'shares',o.shares,'views',o.views),
               (SELECT json_group_array(tag) FROM hashtag WHERE check_id=c.id AND platform=o.platform AND post=o.post),
               (SELECT json_group_array(json_array(checked,format,confirmed)) FROM format_observation
                WHERE platform=o.platform AND post=o.post AND checked<=?3),
               (SELECT identity FROM managed_media_file WHERE platform=o.platform AND post=o.post AND path=o.movie
                UNION ALL SELECT identity FROM playback_identity WHERE platform=o.platform AND post=o.post AND path=o.movie LIMIT 1)
        FROM observed_video o JOIN account_check c ON c.id=o.check_id
        WHERE o.platform='youtube' AND o.post=?4 AND o.checked<=?3 AND catalog_term(o.topic)=?1
          AND c.session_mode=?5 AND c.session_key=catalog_session_key(?5,?6)
          AND (c.scope='post:'||o.post OR c.scope NOT LIKE 'post:%')",
        params![post.term,post.window,at,post.post,post.mode,post.label])?;
    Ok(())
}

pub(super) fn restore_reclassified_samples(db: &Connection, check_id: i64) -> Result<()> {
    // Compare both sets of dated evidence. Deleting the last live post also
    // deletes its format rows, so a weaker correction cannot outrank the archive.
    let mut stmt = db.prepare_cached(
        "SELECT s.rowid,s.handle,s.formats,s.post FROM pruned_legacy_sample s
        JOIN observed_video changed ON changed.platform='youtube' AND changed.post=s.post
          AND changed.check_id=?1 AND changed.checked<=s.removed_at
        WHERE (SELECT format FROM (
            SELECT checked,format,confirmed FROM format_observation
              WHERE platform='youtube' AND post=s.post AND checked<=s.removed_at
            UNION ALL SELECT value->>0,value->>1,value->>2 FROM json_each(s.formats))
            ORDER BY confirmed DESC,checked DESC,(format='YouTube Long-Form') DESC LIMIT 1)
           = CASE s.window WHEN 'youtube_shorts' THEN 'YouTube Long-Form' ELSE 'YouTube Short' END
        ORDER BY s.checked,s.rowid",
    )?;
    let rows = stmt
        .query_map([check_id], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (sample, owner, formats, post) in rows {
        ensure_creator_account(db, Platform::Youtube, &owner, None, None, false)?;
        db.execute("INSERT OR IGNORE INTO account_check(platform,handle,checked,scope,session_mode,session_label,session_key,digest,status,reason,source)
            SELECT 'youtube',handle,checked,scope,mode,label,session_key,digest,status,reason,source
            FROM pruned_legacy_sample WHERE rowid=?1", [sample])?;
        let id: i64 = db.query_row("SELECT c.id FROM pruned_legacy_sample s JOIN account_check c
            ON (c.platform,c.handle,c.checked,c.scope,c.session_mode,c.session_key,c.digest)=
               ('youtube',s.handle,s.checked,s.scope,s.mode,s.session_key,s.digest) WHERE s.rowid=?1",
            [sample], |r| r.get(0))?;
        db.execute("INSERT OR IGNORE INTO observation(check_id,platform,post,published,title,topic,thumbnail,cover_url,movie,tags_known,likes,comments,shares,views)
            SELECT ?2,'youtube',post,sample->>'published',sample->>'title',sample->>'topic',sample->>'thumbnail',
                sample->>'cover',sample->>'movie',sample->>'known',sample->>'likes',sample->>'comments',
                sample->>'shares',sample->>'views' FROM pruned_legacy_sample WHERE rowid=?1", [sample,id])?;
        db.execute(
            "INSERT OR IGNORE INTO hashtag SELECT ?2,'youtube',s.post,t.value
            FROM pruned_legacy_sample s,json_each(s.tags) t WHERE s.rowid=?1",
            [sample, id],
        )?;
        db.execute("INSERT OR IGNORE INTO playback_identity SELECT 'youtube',post,sample->>'movie',movie_identity
            FROM pruned_legacy_sample WHERE rowid=?1 AND sample->>'movie' IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM managed_media_file m WHERE m.platform='youtube'
                AND m.post=pruned_legacy_sample.post AND m.path=sample->>'movie')", [sample])?;
        for (time, format, confirmed) in serde_json::from_str::<Vec<(i64, String, i64)>>(&formats)?
        {
            observe_format(db, "youtube", &post, &format, time, confirmed != 0)?;
        }
        db.execute("DELETE FROM window_removal AS r WHERE EXISTS (SELECT 1 FROM pruned_legacy_sample s
            WHERE s.rowid=?1 AND (r.platform,r.post,r.term,r.window,r.session_mode,catalog_session_key(r.session_mode,r.session_label),r.removed_at)
            =('youtube',s.post,s.term,s.window,s.mode,s.session_key,s.removed_at))", [sample])?;
        ensure!(db.execute("DELETE FROM pruned_legacy_sample WHERE rowid=?1", [sample])? == 1);
    }
    Ok(())
}
