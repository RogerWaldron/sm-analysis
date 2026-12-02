// An unranked YouTube observation is removed using a classification inferred at the
// completion time. Keep its original acquisition evidence outside the live catalog
// so a subsequently delivered historical correction can invalidate that decision.
use super::{Platform, WindowPost, ensure_creator_account, observe_format};
use anyhow::{Result, ensure};
use rusqlite::{Connection, OptionalExtension, params};

pub(super) fn preserve(db: &Connection, post: &WindowPost<'_>, at: i64) -> Result<()> {
    if post.platform != "youtube" {
        return Ok(());
    }
    db.execute("INSERT OR IGNORE INTO pruned_legacy_sample
        SELECT o.post,?1,?2,?3,c.handle,c.checked,c.scope,c.session_mode,c.session_label,c.session_key,c.digest,
               c.status,c.reason,c.source,
               json_object('checkId',c.id,'published',o.published,'title',o.title,'topic',o.topic,'thumbnail',o.thumbnail,
                   'cover',o.cover_url,'movie',o.movie,'known',o.tags_known,'likes',o.likes,
                   'comments',o.comments,'shares',o.shares,'views',o.views),
               (SELECT json_group_array(tag) FROM hashtag WHERE check_id=c.id AND platform=o.platform AND post=o.post),
               '[]',
               (SELECT identity FROM managed_media_file WHERE platform=o.platform AND post=o.post AND path=o.movie
                UNION ALL SELECT identity FROM playback_identity WHERE platform=o.platform AND post=o.post AND path=o.movie LIMIT 1)
        FROM observed_video o JOIN account_check c ON c.id=o.check_id
        WHERE o.platform='youtube' AND o.post=?4 AND o.checked<=?3 AND catalog_term(o.topic)=?1
          AND c.session_mode=?5 AND c.session_key=catalog_session_key(?5,?6)
          AND (c.scope='post:'||o.post OR c.scope NOT LIKE 'post:%')",
        params![post.term,post.window,at,post.post,post.mode,post.label])?;
    db.execute(
        "INSERT INTO pruned_format SELECT post,checked,format,confirmed FROM format_observation
        WHERE platform='youtube' AND post=?1 AND checked<=?2
          AND EXISTS(SELECT 1 FROM pruned_legacy_sample WHERE post=?1)
        ON CONFLICT(post,checked,format) DO UPDATE SET confirmed=MAX(confirmed,excluded.confirmed)",
        params![post.post, at],
    )?;
    Ok(())
}

pub(super) fn preserve_video(db: &Connection, post: &str) -> Result<()> {
    db.execute("INSERT OR IGNORE INTO pruned_video
        SELECT post,handle,attached_movie,brand,CASE WHEN format_observed_at IS NULL THEN creative_format END,
            hook_type,cta_text,deconstruction_json,ad_override,
            (SELECT json_group_array(json_array(path,root,identity,discovered,discovery_active))
                FROM managed_media_file WHERE platform='youtube' AND post=?1),
            (SELECT json_group_array(json_array(path,identity)) FROM playback_identity WHERE platform='youtube' AND post=?1),
            (SELECT json_group_array(json_array(comment_id,author,text,likes,scraped_at))
                FROM video_comment WHERE platform='youtube' AND post=?1), creative_style
        FROM video WHERE platform='youtube' AND post=?1 AND EXISTS(SELECT 1 FROM pruned_legacy_sample WHERE post=?1)", [post])?;
    Ok(())
}

pub(super) fn seed_archived_owner(db: &Connection, post: &str) -> Result<()> {
    let owner: Option<String> = db
        .query_row(
            "SELECT handle FROM (
        SELECT handle,0 AS priority FROM pruned_video WHERE post=?1
        UNION ALL SELECT handle,1 FROM pruned_legacy_sample WHERE post=?1)
        WHERE handle NOT IN ('unknown','youtube_creator','youtube_shorts')
           OR NOT EXISTS (SELECT 1 FROM video WHERE platform='youtube' AND post=?1)
        ORDER BY handle IN ('unknown','youtube_creator','youtube_shorts'),priority,handle LIMIT 1",
            [post],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(owner) = owner {
        ensure_creator_account(db, Platform::Youtube, &owner, None, None, super::TrackingOnEnsure::Preserve)?;
        super::register_video_owner(db, "youtube", post, &owner)?;
    }
    Ok(())
}

pub(super) fn is_archived_replay(
    db: &Connection,
    normalized: &super::NormalizedCheck,
) -> Result<bool> {
    let check = &normalized.check;
    let archived = db.query_row("SELECT digest,label FROM pruned_legacy_sample
        WHERE handle=?1 AND checked=?2 AND scope=?3 AND mode=?4 AND session_key=?5 ORDER BY rowid LIMIT 1",
        params![check.creator,check.checked_at,normalized.scope,check.session_mode.as_str(),
                super::session_identity(check.session_mode.as_str(),check.session_label.as_deref())],
        |r| Ok((r.get::<_,String>(0)?,r.get::<_,Option<String>>(1)?))).optional()?;
    let Some((digest, label)) = archived else {
        return Ok(false);
    };
    if digest == normalized.digest { return Ok(true); }
    let mut check = check.clone();
    check.session_label = label;
    ensure!(
        digest == super::check_digest(&check)?,
        "different data already exists for this creator, scope and check time"
    );
    Ok(true)
}

fn restore_video(db: &Connection, post: &str) -> Result<()> {
    db.execute("UPDATE video AS v SET attached_movie=COALESCE(v.attached_movie,a.attached_movie),
        creative_style=COALESCE(v.creative_style,a.creative_style),
        brand=COALESCE(v.brand,a.brand),hook_type=COALESCE(v.hook_type,a.hook_type),
        cta_text=COALESCE(v.cta_text,a.cta_text),deconstruction_json=COALESCE(v.deconstruction_json,a.deconstruction_json),
        ad_override=COALESCE(v.ad_override,a.ad_override),
        creative_format=CASE WHEN v.format_observed_at IS NULL AND v.creative_format IS NOT NULL
            THEN v.creative_format ELSE COALESCE(a.manual_format,v.creative_format) END,
        format_observed_at=CASE WHEN a.manual_format IS NULL THEN v.format_observed_at END
        FROM pruned_video a WHERE v.platform='youtube' AND v.post=?1 AND a.post=v.post", [post])?;
    db.execute("INSERT OR IGNORE INTO managed_media_file(platform,post,path,root,identity,discovered,discovery_active)
        SELECT 'youtube',post,value->>0,value->>1,value->>2,value->>3,value->>4 FROM pruned_video,json_each(managed)
        WHERE post=?1 AND NOT EXISTS (SELECT 1 FROM playback_identity WHERE platform='youtube' AND post=?1 AND path=value->>0)",
        [post])?;
    db.execute(
        "INSERT OR IGNORE INTO playback_identity SELECT 'youtube',post,value->>0,value->>1
        FROM pruned_video,json_each(playback) WHERE post=?1 AND NOT EXISTS
        (SELECT 1 FROM managed_media_file WHERE platform='youtube' AND post=?1 AND path=value->>0)",
        [post],
    )?;
    db.execute(
        "INSERT OR IGNORE INTO video_comment(platform,post,comment_id,author,text,likes,scraped_at)
        SELECT 'youtube',post,value->>0,value->>1,value->>2,value->>3,value->>4
        FROM pruned_video,json_each(comments) WHERE post=?1",
        [post],
    )?;
    let mut facts =
        db.prepare_cached("SELECT checked,format,confirmed FROM pruned_format WHERE post=?1")?;
    for row in facts.query_map([post], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, bool>(2)?,
        ))
    })? {
        let (time, format, confirmed) = row?;
        observe_format(db, "youtube", post, &format, time, confirmed)?;
    }
    Ok(())
}

pub(super) fn restore_reclassified_samples(db: &Connection, check_id: i64) -> Result<()> {
    let archived_format = format!("CASE WHEN v.format_observed_at IS NULL AND v.creative_format IS NOT NULL
        THEN v.creative_format ELSE COALESCE((SELECT manual_format FROM pruned_video WHERE post=v.post),{}) END",
        super::FORMAT_AT_SCRAPE);
    let classified = super::dated_window_sql(&archived_format, true);
    let mut groups = db.prepare_cached("SELECT DISTINCT s.post,s.term,s.window,s.mode,s.session_key,s.removed_at
        FROM pruned_legacy_sample s JOIN observation o ON o.platform='youtube' AND o.post=s.post AND o.check_id=?1
          JOIN account_check changed ON changed.id=o.check_id AND changed.checked<=s.removed_at ORDER BY s.removed_at")?;
    let groups = groups
        .query_map([check_id], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, i64>(5)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut restored = std::collections::BTreeSet::new();
    for (post, term, window, mode, label, at) in groups {
        let current: String = db.query_row(&format!("WITH format_observation AS (
            SELECT * FROM main.format_observation WHERE platform='youtube' AND post=?1
            UNION ALL SELECT 'youtube',post,checked,format,confirmed FROM pruned_format WHERE post=?1)
            SELECT {classified} FROM video v WHERE v.platform='youtube' AND v.post=?1"),
            params![post,term,mode,label,at], |r| r.get(0))?;
        if current == window {
            continue;
        }
        if restored.insert(post.clone()) {
            restore_video(db, &post)?;
        }
        let mut samples = db.prepare_cached("SELECT rowid,handle FROM pruned_legacy_sample
            WHERE (post,term,window,mode,session_key,removed_at)=(?1,?2,?3,?4,?5,?6) ORDER BY checked,rowid")?;
        let rows = samples
            .query_map(params![post, term, window, mode, label, at], |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (sample, owner) in rows {
            ensure_creator_account(db, Platform::Youtube, &owner, None, None, super::TrackingOnEnsure::Preserve)?;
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
            db.execute("DELETE FROM window_removal AS r WHERE EXISTS (SELECT 1 FROM pruned_legacy_sample s
            WHERE s.rowid=?1 AND (r.platform,r.post,r.term,r.window,r.session_mode,catalog_session_key(r.session_mode,r.session_label),r.removed_at)
            =('youtube',s.post,s.term,s.window,s.mode,s.session_key,s.removed_at))", [sample])?;
            ensure!(db.execute("DELETE FROM pruned_legacy_sample WHERE rowid=?1", [sample])? == 1);
        }
    }
    Ok(())
}

// Only reconsider the first surviving drop of a membership inferred from ordinary
// observations. A prior rank or a still-valid drop already established membership.
pub(super) fn retract_reclassified_drops(db: &Connection, check_id: i64) -> Result<()> {
    let classified = super::dated_window_sql(super::FORMAT_AT_SCRAPE, false);
    let mut stmt = db.prepare_cached(
        "SELECT DISTINCT d.term,d.window,d.session_mode,d.session_label,d.post,d.dropped_at
        FROM inferred_favorite_drop d JOIN observation o USING(platform,post) JOIN account_check c ON c.id=o.check_id
        WHERE o.check_id=?1 AND c.checked<=d.dropped_at ORDER BY d.dropped_at",
    )?;
    let drops = stmt
        .query_map([check_id], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, i64>(5)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (term, window, mode, label, post, at) in drops {
        let current: String = db.query_row(
            &format!(
                "SELECT {classified} FROM video v
            WHERE v.platform='youtube' AND v.post=?1"
            ),
            params![post, term, mode, label, at],
            |r| r.get(0),
        )?;
        if current == window {
            continue;
        }
        let scope = params![term, window, mode, label, post, at];
        let prior = db
            .prepare_cached(
                "SELECT 1 FROM rank_snapshot WHERE platform='youtube' AND
            (term,window,session_mode,session_label,post)=(?1,?2,?3,?4,?5) AND scraped_at<=?6
            UNION ALL SELECT 1 FROM favorite_drop WHERE platform='youtube' AND
            (term,window,session_mode,session_label,post)=(?1,?2,?3,?4,?5) AND dropped_at<?6",
            )?
            .exists(scope)?;
        if prior {
            continue;
        }
        db.execute(
            "DELETE FROM favorite_drop WHERE platform='youtube' AND
            (term,window,session_mode,session_label,post,dropped_at)=(?1,?2,?3,?4,?5,?6)",
            scope,
        )?;
        let key = params![term, window, mode, label, post];
        let survives = db
            .prepare_cached(
                "SELECT 1 FROM rank_snapshot WHERE platform='youtube' AND
            (term,window,session_mode,session_label,post)=(?1,?2,?3,?4,?5)
            UNION ALL SELECT 1 FROM favorite_drop WHERE platform='youtube' AND
            (term,window,session_mode,session_label,post)=(?1,?2,?3,?4,?5)",
            )?
            .exists(key)?;
        if survives {
            WindowPost {
                term: &term,
                window: &window,
                mode: &mode,
                label: &label,
                platform: "youtube",
                post: &post,
            }
            .reconcile(db, at)?;
        } else {
            db.execute(
                "DELETE FROM window_membership WHERE platform='youtube' AND
                (term,window,session_mode,session_label,post)=(?1,?2,?3,?4,?5)",
                key,
            )?;
        }
    }
    Ok(())
}
