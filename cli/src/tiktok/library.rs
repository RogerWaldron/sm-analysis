use super::{OpportunityCategoryArg, OutreachStatus, Platform, RankingWindowArg};
use anyhow::Result;
use rusqlite::Connection;
use serde::Serialize;
use std::{collections::{BTreeMap, BTreeSet}, path::Path};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct CreatorAccount {
    platform: Platform,
    handle: String,
    follower_count: Option<i64>,
    last_attempt: Option<i64>,
    last_status: Option<String>,
    last_scope: Option<String>,
    last_reason: Option<String>,
    last_account_check: Option<i64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Creator {
    id: String,
    display_name: String,
    tracked: bool,
    track_content: bool,
    track_ads: bool,
    outreach_status: OutreachStatus,
    outreach_notes: Option<String>,
    accounts: Vec<CreatorAccount>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct SavedComment {
    comment_id: String,
    author: Option<String>,
    text: String,
    likes: Option<i64>,
    scraped_at: i64,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct VideoSnapshot {
    checked_at: i64,
    views: Option<i64>,
    likes: Option<i64>,
    comments: Option<i64>,
    shares: Option<i64>,
}

impl VideoSnapshot {
    fn measured(&self) -> bool {
        self.views.is_some() || self.likes.is_some() || self.comments.is_some() || self.shares.is_some()
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DatedCount {
    checked_at: i64,
    value: i64,
}

#[derive(Default, Serialize)]
struct LatestTotals {
    views: Option<DatedCount>,
    likes: Option<DatedCount>,
    comments: Option<DatedCount>,
    shares: Option<DatedCount>,
}

fn latest_totals<'a>(
    rows: impl DoubleEndedIterator<Item = &'a SessionObservation> + Clone,
) -> LatestTotals {
    let last = |field: fn(&VideoSnapshot) -> Option<i64>| {
        rows.clone().rev().find_map(|row| {
            field(&row.snapshot).map(|value| DatedCount {
                value,
                checked_at: row.snapshot.checked_at,
            })
        })
    };
    LatestTotals {
        views: last(|s| s.views),
        likes: last(|s| s.likes),
        comments: last(|s| s.comments),
        shares: last(|s| s.shares),
    }
}

struct SessionObservation {
    snapshot: VideoSnapshot,
    mode: String,
    label: Option<String>,
    published: Option<i64>,
    title: Option<String>,
    topic: Option<String>,
    tags: Option<Vec<String>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ScopedMetrics {
    latest_totals: LatestTotals,
    all_accounts: bool,
    session_mode: String,
    session_label: Option<String>,
    first_observed_at: i64,
    last_observed_at: i64,
    ad_disclosed_at: Option<i64>,
    observation_count: usize,
    previous_views: Option<i64>,
    previous_views_at: Option<i64>,
    views_per_day: Option<f64>,
    published_at: Option<i64>,
    title: Option<String>,
    topic: Option<String>,
    hashtags: Vec<String>,
    snapshots: Vec<VideoSnapshot>,
}

// Missing metadata keeps its previous value. Date the transition into the current disclosed state.
fn ad_disclosed_at<'a>(rows: impl Iterator<Item = &'a SessionObservation>) -> Option<i64> {
    let mut title = None;
    let mut tags: &[String] = &[];
    let mut since = None;
    for row in rows {
        if row.title.is_none() && row.tags.is_none() {
            continue;
        }
        title = row.title.as_deref().or(title);
        tags = row.tags.as_deref().unwrap_or(tags);
        if super::playlist::discloses_ad(title, tags) {
            since.get_or_insert(row.snapshot.checked_at);
        } else {
            since = None;
        }
    }
    since
}

// Rows arrive in (checked, check_id) order. Compute each scope before limiting its chart history.
fn metrics_by_scope(history: &[SessionObservation], now: i64) -> Vec<ScopedMetrics> {
    let mut groups: BTreeMap<(&str, String), Vec<&SessionObservation>> = BTreeMap::new();
    for row in history {
        let label = super::session_identity(&row.mode, row.label.as_deref());
        groups.entry((&row.mode, label)).or_default().push(row);
    }
    if groups.len() <= 1 {
        return Vec::new(); // The global metrics already describe this single scope.
    }
    let accounts = history
        .iter()
        .filter(|row| row.mode == "authenticated")
        .collect();
    groups.insert(("allAccounts", String::new()), accounts);
    groups
        .into_iter()
        .filter_map(|((mode, _), rows)| {
            let first = rows.first()?.snapshot.checked_at;
            let last = rows.last()?.snapshot.checked_at;
            let latest_index = rows.iter().rposition(|row| row.snapshot.measured()).unwrap_or(rows.len() - 1);
            let latest = rows[latest_index];
            let first_views = rows
                .iter()
                .map(|row| &row.snapshot)
                .find(|s| s.views.is_some());
            let view_index = rows.iter().rposition(|row| row.snapshot.views.is_some());
            let latest_view = view_index.map(|i| &rows[i].snapshot);
            let previous = rows[..view_index.unwrap_or(0)]
                .iter()
                .rev()
                .map(|row| &row.snapshot)
                .find(|s| s.views.is_some());
            let published = rows.iter().rev().find_map(|row| row.published);
            Some(ScopedMetrics {
                latest_totals: latest_totals(rows.iter().copied()),
                all_accounts: mode == "allAccounts",
                session_mode: latest.mode.clone(),
                session_label: latest.label.clone(),
                first_observed_at: first,
                last_observed_at: last,
                ad_disclosed_at: ad_disclosed_at(rows.iter().copied()),
                observation_count: rows.len(),
                previous_views: previous.and_then(|s| s.views),
                previous_views_at: previous.map(|s| s.checked_at),
                views_per_day: compute_views_per_day(
                    latest_view.and_then(|s| s.views),
                    published,
                    first_views.and_then(|s| s.views),
                    first_views.map(|s| s.checked_at),
                    latest_view.map_or(last, |s| s.checked_at),
                    now,
                ),
                published_at: published,
                title: rows
                    .iter()
                    .rev()
                    .find_map(|row| row.title.as_ref())
                    .cloned(),
                topic: rows
                    .iter()
                    .rev()
                    .find_map(|row| row.topic.as_ref().filter(|topic| !topic.trim().is_empty()))
                    .cloned(),
                hashtags: rows
                    .iter()
                    .rev()
                    .find_map(|row| row.tags.as_ref())
                    .cloned()
                    .unwrap_or_default(),
                snapshots: chart_snapshots(rows.iter().copied()),
            })
        })
        .collect()
}

// Metadata updates change titles and publish dates without adding a point to the engagement chart.
fn chart_snapshots<'a>(rows: impl DoubleEndedIterator<Item = &'a SessionObservation> + Clone) -> Vec<VideoSnapshot> {
    // Keep the latest engagement snapshots and the latest view history. The last row
    // must still be the latest measured observation for scoped rate calculations.
    let mut measured = Vec::new();
    let mut view_count = 0;
    for snapshot in rows.clone().rev().map(|row| &row.snapshot).filter(|s| s.measured()) {
        if measured.len() >= 60 && view_count >= 60 { break; }
        if measured.len() < 60 || snapshot.views.is_some() {
            measured.push(snapshot.clone());
            view_count += usize::from(snapshot.views.is_some());
        }
    }
    if measured.is_empty() {
        measured.extend(rows.rev().next().map(|row| row.snapshot.clone()));
    }
    measured.reverse();
    measured
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct ObservedSession {
    session_mode: String,
    session_label: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct RankSnapshot {
    term: String,
    window: RankingWindowArg,
    session_mode: String,
    session_label: Option<String>,
    scraped_at: i64,
    rank: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct WindowRemoval {
    term: String,
    window: RankingWindowArg,
    session_mode: String,
    session_label: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct WindowMembership {
    term: String,
    window: RankingWindowArg,
    session_mode: String,
    session_label: Option<String>,
    status: String,
    current_rank: Option<i64>,
    previous_rank: Option<i64>,
    rank_delta: Option<i64>,
    best_rank: Option<i64>,
    first_seen_at: i64,
    last_seen_at: i64,
    days_seen: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Video {
    latest_totals: LatestTotals,
    platform: Platform,
    post_id: String,
    creator_id: String,
    handle: String,
    checked_at: i64,
    first_observed_at: i64,
    last_observed_at: i64,
    ad_disclosed_at: Option<i64>,
    days_active: i64,
    observation_count: i64,
    views_per_day: Option<f64>,
    previous_views: Option<i64>,
    previous_views_at: Option<i64>,
    views_delta: Option<i64>,
    views_delta_percent: Option<f64>,
    ad_override: Option<bool>,
    favorite: bool,
    session_mode: String,
    session_label: Option<String>,
    published_at: Option<i64>,
    title: Option<String>,
    topic: Option<String>,
    brand: Option<String>,
    creative_format: Option<String>,
    creative_style: Option<String>,
    hook_type: Option<String>,
    cta_text: Option<String>,
    deconstruction_json: Option<String>,
    thumbnail_path: Option<String>,
    thumbnail_url: Option<String>,
    movie_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    movie_identity: Option<String>,
    downloaded: bool,
    hashtags: Vec<String>,
    likes: Option<i64>,
    comments: Option<i64>,
    shares: Option<i64>,
    views: Option<i64>,
    saved_comments: Vec<SavedComment>,
    snapshots: Vec<VideoSnapshot>,
    observed_sessions: Vec<ObservedSession>,
    scoped_metrics: Vec<ScopedMetrics>,
    window_memberships: Vec<WindowMembership>,
    window_removals: Vec<WindowRemoval>,
    rank_history: Vec<RankSnapshot>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Outlier {
    platform: Platform,
    creator_id: String,
    handle: String,
    topic: String,
    kind: &'static str,
    metric: &'static str,
    age: &'static str,
    median: f64,
    peer_median: f64,
    peer_count: usize,
    posts: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct NicheSuggestion {
    platform: Platform,
    query: String,
    session_mode: String,
    session_label: Option<String>,
    suggestion: String,
    position: i64,
    scraped_at: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct NicheCreator {
    platform: Platform,
    query: String,
    session_mode: String,
    session_label: Option<String>,
    handle: String,
    display_name: Option<String>,
    followers: Option<String>,
    bio: Option<String>,
    position: i64,
    scraped_at: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct OpportunityKeyword {
    term: String,
    category: OpportunityCategoryArg,
    phrase: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Library {
    media_folder: Option<std::path::PathBuf>,
    playlists: Vec<super::playlist::Playlist>,
    creators: Vec<Creator>,
    videos: Vec<Video>,
    outliers: Vec<Outlier>,
    niche_suggestions: Vec<NicheSuggestion>,
    niche_creators: Vec<NicheCreator>,
    active_topics: Vec<String>,
    saved_niches: Vec<String>,
    saved_topic_revisions: BTreeMap<String, String>,
    batch_topic_revisions: BTreeMap<String, String>,
    archived_topics: Vec<String>,
    opportunity_keywords: Vec<OpportunityKeyword>,
}

fn parse_platform_col(row: &rusqlite::Row<'_>, idx: usize) -> rusqlite::Result<Platform> {
    let raw: String = row.get(idx)?;
    Platform::parse_db(&raw).map_err(|e| {
        rusqlite::Error::FromSqlConversionFailure(idx, rusqlite::types::Type::Text, e.into())
    })
}

fn parse_outreach_col(row: &rusqlite::Row<'_>, idx: usize) -> rusqlite::Result<OutreachStatus> {
    let raw: String = row.get(idx)?;
    OutreachStatus::parse_db(&raw).map_err(|e| {
        rusqlite::Error::FromSqlConversionFailure(idx, rusqlite::types::Type::Text, e.into())
    })
}

fn compute_views_per_day(
    views: Option<i64>,
    published_at: Option<i64>,
    first_views: Option<i64>,
    first_views_at: Option<i64>,
    checked_at: i64,
    now_ts: i64,
) -> Option<f64> {
    match (views, published_at) {
        (Some(latest_v), Some(pub_t)) if now_ts >= pub_t => {
            let age_days = ((now_ts - pub_t) as f64 / 86400.0).max(1.0);
            Some((latest_v as f64) / age_days)
        }
        (Some(latest_v), None) => match (first_views, first_views_at) {
            (Some(first_v), Some(first_t)) if checked_at - first_t >= 3600 => {
                let elapsed_days = (checked_at - first_t) as f64 / 86400.0;
                Some(((latest_v - first_v).max(0) as f64) / elapsed_days)
            }
            _ => None,
        },
        _ => None,
    }
}

pub(super) fn read(db: &Connection) -> Result<Library> {
    let now_ts = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    read_at(db, now_ts)
}

pub(super) fn read_at(db: &Connection, now_ts: i64) -> Result<Library> {
    let mut creator_stmt = db.prepare(
        "SELECT id, display_name, tracked, track_content, track_ads, outreach_status, outreach_notes FROM creator ORDER BY display_name, id",
    )?;
    let mut creators = creator_stmt
        .query_map([], |r| {
            Ok(Creator {
                id: r.get(0)?,
                display_name: r.get(1)?,
                tracked: r.get::<_, i64>(2)? != 0,
                track_content: r.get::<_, i64>(3)? != 0,
                track_ads: r.get::<_, i64>(4)? != 0,
                outreach_status: parse_outreach_col(r, 5)?,
                outreach_notes: r.get(6)?,
                accounts: Vec::new(),
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let mut account_stmt = db.prepare(
        "SELECT a.creator_id, a.platform, a.handle, a.follower_count, c.checked, c.status, c.scope, c.reason,
            (SELECT MAX(checked) FROM account_check WHERE platform=a.platform AND handle=a.handle AND scope='' AND status='complete')
         FROM creator_account a
         LEFT JOIN account_check c ON c.id=(
             SELECT id FROM account_check
             WHERE platform=a.platform AND handle=a.handle AND NOT EXISTS
                (SELECT 1 FROM superseded_window_check WHERE check_id=account_check.id)
             ORDER BY checked DESC, id DESC LIMIT 1
         )
         ORDER BY a.platform, a.handle",
    )?;
    let accounts_by_creator = account_stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                CreatorAccount {
                    platform: parse_platform_col(r, 1)?,
                    handle: r.get(2)?,
                    follower_count: r.get(3)?,
                    last_attempt: r.get(4)?,
                    last_status: r.get(5)?,
                    last_scope: r.get(6)?,
                    last_reason: r.get(7)?,
                    last_account_check: r.get(8)?,
                },
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut account_map: BTreeMap<String, Vec<CreatorAccount>> = BTreeMap::new();
    for (creator_id, account) in accounts_by_creator {
        account_map.entry(creator_id).or_default().push(account);
    }
    for creator in &mut creators {
        if let Some(list) = account_map.remove(&creator.id) {
            creator.accounts = list;
        }
    }

    // Missing optional metadata leaves the last known value in place. Counts always
    // come from one observation, and every lookup is scoped by (platform, post).
    let latest = |column: &str| {
        format!(
            "(SELECT {column} FROM observed_video WHERE platform=v.platform AND post=v.post AND {column} IS NOT NULL ORDER BY checked DESC,check_id DESC LIMIT 1)"
        )
    };
    let query = format!(
        "SELECT v.platform,v.post,a.creator_id,v.handle,o.checked,{},{},{},{},{},
            (SELECT json_group_array(tag ORDER BY tag) FROM hashtag WHERE platform=v.platform AND post=v.post AND check_id=(
                SELECT check_id FROM observed_video WHERE platform=v.platform AND post=v.post AND tags_known ORDER BY checked DESC,check_id DESC LIMIT 1)),
            o.likes,o.comments,o.shares,o.views,{},o.session_mode,o.session_label,
            v.brand,v.creative_format,v.hook_type,v.cta_text,v.deconstruction_json,
            (SELECT MIN(checked) FROM observed_video WHERE platform=v.platform AND post=v.post),
            (SELECT COUNT(*) FROM observed_video WHERE platform=v.platform AND post=v.post),
            (SELECT views FROM observed_video WHERE platform=v.platform AND post=v.post AND views IS NOT NULL ORDER BY checked ASC, check_id ASC LIMIT 1),
            (SELECT checked FROM observed_video WHERE platform=v.platform AND post=v.post AND views IS NOT NULL ORDER BY checked ASC, check_id ASC LIMIT 1),
            (SELECT views FROM observed_video WHERE platform=v.platform AND post=v.post AND views IS NOT NULL ORDER BY checked DESC, check_id DESC LIMIT 1 OFFSET 1),
            (SELECT checked FROM observed_video WHERE platform=v.platform AND post=v.post AND views IS NOT NULL ORDER BY checked DESC, check_id DESC LIMIT 1 OFFSET 1),
            v.ad_override,
            v.favorite,v.creative_style,v.format_observed_at
         FROM video v
         JOIN creator_account a ON a.platform=v.platform AND a.handle=v.handle
         JOIN observed_video o ON o.platform=v.platform AND o.post=v.post
           AND o.check_id=(SELECT check_id FROM observed_video WHERE platform=v.platform AND post=v.post
               ORDER BY (views IS NOT NULL OR likes IS NOT NULL OR comments IS NOT NULL OR shares IS NOT NULL) DESC,
                        checked DESC,check_id DESC LIMIT 1)
         ORDER BY o.checked DESC,v.platform,v.post",
        latest("published"),
        latest("title"),
        "(SELECT topic FROM observed_video WHERE platform=v.platform AND post=v.post AND catalog_term(topic)!=''
            ORDER BY checked DESC,check_id DESC LIMIT 1)",
        latest("thumbnail"),
        super::media::LIBRARY_MOVIE,
        latest("cover_url")
    );
    let mut list = db.prepare(&query)?;
    let mut videos = list
        .query_map([], |r| {
            let checked_at: i64 = r.get(4)?;
            let published_at: Option<i64> = r.get(5)?;
            let movie_path: Option<String> = r.get(9)?;
            let tags: String = r.get(10)?;
            let views: Option<i64> = r.get(14)?;
            let first_observed_at: i64 = r.get::<_, Option<i64>>(23)?.unwrap_or(checked_at);
            let observation_count: i64 = r.get::<_, Option<i64>>(24)?.unwrap_or(1);
            let first_views: Option<i64> = r.get(25)?;
            let first_views_at: Option<i64> = r.get(26)?;
            let previous_views: Option<i64> = r.get(27)?;
            let previous_views_at: Option<i64> = r.get(28)?;
            let ad_override: Option<bool> = r.get::<_, Option<i64>>(29)?.map(|n| n != 0);
            let favorite: bool = r.get::<_, i64>(30)? != 0;
            let days_active = ((checked_at - first_observed_at).max(0)) / 86400;
            let views_delta = match (views, previous_views) {
                (Some(latest_v), Some(prev_v)) => Some(latest_v - prev_v),
                _ => None,
            };
            let views_delta_percent = match (views_delta, previous_views) {
                (Some(delta), Some(prev_v)) if prev_v > 0 => Some(delta as f64 / prev_v as f64),
                _ => None,
            };
            let effective_now = if now_ts > 0 { now_ts } else { checked_at };
            let views_per_day = compute_views_per_day(
                views,
                published_at,
                first_views,
                first_views_at,
                checked_at,
                effective_now,
            );
            let hashtags = serde_json::from_str(&tags).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(
                    10,
                    rusqlite::types::Type::Text,
                    Box::new(e),
                )
            })?;
            let platform = parse_platform_col(r, 0)?;
            let deconstruction_json: Option<String> = r.get(22)?;
            let copies = deconstruction_json.as_deref().and_then(|raw| serde_json::from_str(raw).ok())
                .as_ref().map(super::legacy_tag_copies).unwrap_or_default();
            let annotation = |column, key: &str| -> rusqlite::Result<Option<String>> {
                let value: Option<String> = r.get(column)?;
                Ok(value.filter(|text| copies.get(key).and_then(|v| v.as_str()) != Some(text.as_str())))
            };
            Ok(Video {
                latest_totals: LatestTotals::default(),
                platform,
                post_id: r.get(1)?,
                creator_id: r.get(2)?,
                handle: r.get(3)?,
                checked_at,
                first_observed_at,
                last_observed_at: checked_at,
                ad_disclosed_at: None,
                days_active,
                observation_count,
                views_per_day,
                previous_views,
                previous_views_at,
                views_delta,
                views_delta_percent,
                ad_override,
                favorite,
                session_mode: r.get(16)?,
                session_label: r.get(17)?,
                published_at,
                title: r.get(6)?,
                topic: r.get(7)?,
                brand: r.get(18)?,
                creative_format: if platform == Platform::Tiktok && r.get::<_, Option<i64>>(32)?.is_none() {
                    annotation(19, "creativeFormat")?
                } else { r.get(19)? },
                creative_style: annotation(31, "creativeFormat")?,
                hook_type: annotation(20, "hookType")?,
                cta_text: annotation(21, "cta")?,
                deconstruction_json,
                thumbnail_path: r.get(8)?,
                thumbnail_url: r.get(15)?,
                movie_identity: None,
                downloaded: false,
                movie_path,
                hashtags,
                likes: r.get(11)?,
                comments: r.get(12)?,
                shares: r.get(13)?,
                views,
                saved_comments: Vec::new(),
                snapshots: Vec::new(),
                observed_sessions: Vec::new(),
                scoped_metrics: Vec::new(),
                window_memberships: Vec::new(),
                window_removals: Vec::new(),
                rank_history: Vec::new(),
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let mut snap_stmt = db.prepare(
        "SELECT platform,post,checked,views,likes,comments,shares,session_mode,session_label,published,title,topic,
                CASE WHEN tags_known THEN (SELECT json_group_array(tag ORDER BY tag) FROM hashtag h
                     WHERE h.check_id=o.check_id AND h.platform=o.platform AND h.post=o.post) END
         FROM observed_video o ORDER BY checked ASC, check_id ASC",
    )?;
    let mut snapshots_by_video: BTreeMap<(Platform, String), Vec<SessionObservation>> = BTreeMap::new();
    for row in snap_stmt.query_map([], |r| {
        Ok((
            parse_platform_col(r, 0)?,
            r.get::<_, String>(1)?,
            SessionObservation {
                snapshot: VideoSnapshot {
                    checked_at: r.get(2)?, views: r.get(3)?, likes: r.get(4)?,
                    comments: r.get(5)?, shares: r.get(6)?,
                },
                mode: r.get(7)?, label: r.get(8)?, published: r.get(9)?,
                title: r.get(10)?, topic: r.get(11)?,
                tags: r.get::<_, Option<String>>(12)?.map(|json| serde_json::from_str(&json))
                    .transpose().map_err(|e| rusqlite::Error::FromSqlConversionFailure(
                        12, rusqlite::types::Type::Text, Box::new(e)))?,
            },
        ))
    })? {
        let (plat, post, snap) = row?;
        snapshots_by_video.entry((plat, post)).or_default().push(snap);
    }

    let mut comment_stmt = db.prepare(
        "SELECT platform,post,comment_id,author,text,likes,scraped_at FROM video_comment
         ORDER BY platform, post, likes DESC, scraped_at DESC, comment_id",
    )?;
    let mut comments_by_video: BTreeMap<(Platform, String), Vec<SavedComment>> = BTreeMap::new();
    for row in comment_stmt.query_map([], |r| {
        Ok((
            parse_platform_col(r, 0)?,
            r.get::<_, String>(1)?,
            SavedComment {
                comment_id: r.get(2)?,
                author: r.get(3)?,
                text: r.get(4)?,
                likes: r.get(5)?,
                scraped_at: r.get(6)?,
            },
        ))
    })? {
        let (plat, post, comment) = row?;
        let bucket = comments_by_video.entry((plat, post)).or_default();
        if bucket.len() < 30 {
            bucket.push(comment);
        }
    }
    let mut sessions_stmt = db.prepare(
        "SELECT DISTINCT platform, post, session_mode, COALESCE(session_label, '') FROM observed_video",
    )?;
    let mut sessions_by_video: BTreeMap<(Platform, String), BTreeSet<(String, String)>> = BTreeMap::new();
    for row in sessions_stmt.query_map([], |r| {
        Ok((
            parse_platform_col(r, 0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
        ))
    })? {
        let (plat, post, mode, label) = row?;
        sessions_by_video.entry((plat, post)).or_default().insert((mode, label));
    }

    let mut rank_stmt = db.prepare(
        "SELECT platform,post,term,window,session_mode,session_label,scraped_at,rank FROM rank_snapshot WHERE frozen=0 ORDER BY scraped_at ASC",
    )?;
    let mut ranks_by_video: BTreeMap<(Platform, String), Vec<RankSnapshot>> = BTreeMap::new();
    for row in rank_stmt.query_map([], |r| {
        let raw_win: String = r.get(3)?;
        let win = RankingWindowArg::parse_db(&raw_win).map_err(|e| {
            rusqlite::Error::FromSqlConversionFailure(3, rusqlite::types::Type::Text, e.into())
        })?;
        let raw_label: String = r.get(5)?;
        Ok((
            parse_platform_col(r, 0)?,
            r.get::<_, String>(1)?,
            RankSnapshot {
                term: r.get(2)?,
                window: win,
                session_mode: r.get(4)?,
                session_label: if raw_label.is_empty() { None } else { Some(raw_label) },
                scraped_at: r.get(6)?,
                rank: r.get(7)?,
            },
        ))
    })? {
        let (plat, post, snap) = row?;
        ranks_by_video.entry((plat, post)).or_default().push(snap);
    }

    let mut mem_stmt = db.prepare(
        "SELECT platform,post,term,window,session_mode,session_label,status,current_rank,first_seen_at,last_seen_at FROM window_membership ORDER BY term,window,session_mode,session_label",
    )?;
    let mut memberships_by_video: BTreeMap<(Platform, String), Vec<(String, RankingWindowArg, String, String, String, Option<i64>, i64, i64)>> = BTreeMap::new();
    for row in mem_stmt.query_map([], |r| {
        let raw_win: String = r.get(3)?;
        let win = RankingWindowArg::parse_db(&raw_win).map_err(|e| {
            rusqlite::Error::FromSqlConversionFailure(3, rusqlite::types::Type::Text, e.into())
        })?;
        Ok((
            parse_platform_col(r, 0)?,
            r.get::<_, String>(1)?,
            (
                r.get::<_, String>(2)?,
                win,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, String>(6)?,
                r.get::<_, Option<i64>>(7)?,
                r.get::<_, i64>(8)?,
                r.get::<_, i64>(9)?,
            ),
        ))
    })? {
        let (plat, post, entry) = row?;
        memberships_by_video.entry((plat, post)).or_default().push(entry);
    }

    let mut removals_by_video: BTreeMap<(Platform, String), Vec<WindowRemoval>> = BTreeMap::new();
    let mut removal_stmt = db.prepare(
        "SELECT platform,post,term,window,session_mode,session_label FROM window_removal"
    )?;
    for row in removal_stmt.query_map([], |r| {
        let raw: String = r.get(3)?;
        let window = RankingWindowArg::parse_db(&raw).map_err(|e|
            rusqlite::Error::FromSqlConversionFailure(3, rusqlite::types::Type::Text, e.into()))?;
        let label: String = r.get(5)?;
        Ok((parse_platform_col(r,0)?,r.get::<_,String>(1)?,WindowRemoval {
            term:r.get(2)?,window,session_mode:r.get(4)?,
            session_label:if label.is_empty() { None } else { Some(label) }
        }))
    })? {
        let (platform,post,removal) = row?;
        removals_by_video.entry((platform,post)).or_default().push(removal);
    }

    for v in &mut videos {
        let key = (v.platform, v.post_id.clone());
        v.window_removals = removals_by_video.remove(&key).unwrap_or_default();
        if let Some(list) = comments_by_video.remove(&key) {
            v.saved_comments = list;
        }
        if let Some(history) = snapshots_by_video.remove(&key) {
            if let Some(last) = history.last() {
                v.last_observed_at = last.snapshot.checked_at;
                v.days_active = (v.last_observed_at - v.first_observed_at) / 86_400;
            }
            v.ad_disclosed_at = ad_disclosed_at(history.iter());
            v.latest_totals = latest_totals(history.iter());
            if let Some(latest) = &v.latest_totals.views && v.views.is_none() {
                let mut views = history.iter().map(|r| &r.snapshot).filter(|s| s.views.is_some());
                let first = views.clone().next();
                let previous = views.nth_back(1);
                v.previous_views = previous.and_then(|s| s.views);
                v.previous_views_at = previous.map(|s| s.checked_at);
                v.views_delta = v.previous_views.map(|val| latest.value - val);
                v.views_delta_percent = v.previous_views.filter(|&val| val > 0)
                    .and_then(|val| v.views_delta.map(|delta| delta as f64 / val as f64));
                v.views_per_day = compute_views_per_day(Some(latest.value), v.published_at,
                    first.and_then(|s| s.views), first.map(|s| s.checked_at), latest.checked_at, now_ts);
            }
            v.scoped_metrics = metrics_by_scope(&history, now_ts);
            v.snapshots = chart_snapshots(history.iter());
        }
        let mut session_set = sessions_by_video.remove(&key).unwrap_or_default();
        let mut rank_list = ranks_by_video.remove(&key).unwrap_or_default();
        if let Some(raw_memberships) = memberships_by_video.remove(&key) {
            v.window_memberships = raw_memberships
                .into_iter()
                .map(|(term, window, session_mode, session_label_key, status, current_rank, first_seen_at, last_seen_at)| {
                    session_set.insert((session_mode.clone(), session_label_key.clone()));
                    let opt_label = if session_label_key.is_empty() { None } else { Some(session_label_key) };
                    let slice: Vec<&RankSnapshot> = rank_list
                        .iter()
                        .filter(|s| {
                            s.term == term
                                && s.window == window
                                && s.session_mode == session_mode
                                && s.session_label == opt_label
                        })
                        .collect();
                    let best_rank = slice.iter().map(|s| s.rank).min().or(current_rank);
                    let previous_rank = if slice.len() >= 2 {
                        Some(slice[slice.len() - 2].rank)
                    } else {
                        None
                    };
                    let rank_delta = match (previous_rank, current_rank) {
                        (Some(prev), Some(curr)) => Some(prev - curr),
                        _ => None,
                    };
                    let distinct_days: BTreeSet<i64> = slice.iter().map(|s| s.scraped_at / 86400).collect();
                    let days_seen = (distinct_days.len() as i64).max(1);
                    WindowMembership {
                        term,
                        window,
                        session_mode,
                        session_label: opt_label,
                        status,
                        current_rank,
                        previous_rank,
                        rank_delta,
                        best_rank,
                        first_seen_at,
                        last_seen_at,
                        days_seen,
                    }
                })
                .collect();
        }
        v.observed_sessions = session_set
            .into_iter()
            .map(|(mode, label)| ObservedSession {
                session_mode: mode,
                session_label: if label.is_empty() { None } else { Some(label) },
            })
            .collect();
        if rank_list.len() > 120 {
            let mut series_counts = BTreeMap::new();
            rank_list.reverse();
            rank_list.retain(|point| {
                let key = (point.term.clone(), point.window.as_str(), point.session_mode.clone(), point.session_label.clone());
                let count = series_counts.entry(key).or_insert(0);
                *count += 1;
                *count <= 120
            });
            rank_list.reverse();
        }
        v.rank_history = rank_list;
    }

    // Isolate filesystem existence checks and media-folder discovery in a single post-query effect phase.
    for v in &mut videos {
        v.downloaded = false;
        if let Some(path) = v.movie_path.as_deref().map(Path::new).filter(|p| p.is_file()) {
            let key = (v.platform.as_str().to_owned(), v.post_id.clone());
            v.movie_identity = super::media::playable_movie_identity(db, &key, path)?;
            v.downloaded = v.movie_identity.is_some();
            if !v.downloaded { v.movie_path = None; }
        }
    }
    let media_folder = super::media::configured(db)?;
    let discovery_root = super::playlist::selected_root(db)?;
    if discovery_root.is_dir() {
        let missing = videos.iter().filter(|v| !v.downloaded)
            .map(|v| (v.platform.as_str().to_owned(), v.post_id.clone())).collect();
        let mut sources = super::media::discover_and_remember(db, &discovery_root, &missing, &missing)?;
        for v in videos.iter_mut().filter(|v| !v.downloaded) {
            let key = (v.platform.as_str().to_owned(), v.post_id.clone());
            if let Some(Some(path)) = sources.remove(&key)
                && let Some(identity) = super::media::playable_movie_identity(db, &key, &path)? {
                v.movie_identity = Some(identity);
                v.movie_path = Some(path.to_string_lossy().into_owned());
                v.downloaded = true;
            }
        }
    }

    let outliers = outliers(&videos);
    let mut sug_stmt = db.prepare(
        "SELECT platform,query,session_mode,NULLIF(session_label,''),suggestion,position,scraped_at FROM niche_suggestion ORDER BY platform,query,session_mode,session_label,position",
    )?;
    let niche_suggestions = sug_stmt
        .query_map([], |r| {
            Ok(NicheSuggestion {
                platform: parse_platform_col(r, 0)?,
                query: r.get(1)?,
                session_mode: r.get(2)?,
                session_label: r.get(3)?,
                suggestion: r.get(4)?,
                position: r.get(5)?,
                scraped_at: r.get(6)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut creator_niche_stmt = db.prepare(
        "SELECT platform,query,session_mode,NULLIF(session_label,''),handle,display_name,followers,bio,position,scraped_at FROM niche_creator ORDER BY platform,query,session_mode,session_label,position",
    )?;
    let niche_creators = creator_niche_stmt
        .query_map([], |r| {
            Ok(NicheCreator {
                platform: parse_platform_col(r, 0)?,
                query: r.get(1)?,
                session_mode: r.get(2)?,
                session_label: r.get(3)?,
                handle: r.get(4)?,
                display_name: r.get(5)?,
                followers: r.get(6)?,
                bio: r.get(7)?,
                position: r.get(8)?,
                scraped_at: r.get(9)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    let mut topic_state_stmt = db.prepare(
        "SELECT term, status, revision FROM topic_state LEFT JOIN topic_refresh_revision USING(term) ORDER BY term",
    )?;
    let mut active_topics = Vec::new();
    let mut saved_niches = Vec::new();
    let mut saved_topic_revisions = BTreeMap::new();
    let mut batch_topic_revisions = BTreeMap::new();
    let mut archived_topics = Vec::new();
    for row in topic_state_stmt.query_map([], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, Option<String>>(2)?))
    })? {
        let (term, status, revision) = row?;
        if status != "archived" && let Some(revision) = revision.filter(|value| !value.is_empty()) {
            if status == "saved" { saved_topic_revisions.insert(term.clone(), revision.clone()); }
            batch_topic_revisions.insert(term.clone(), revision);
        }
        if status == "saved" {
            saved_niches.push(term);
        } else if status == "archived" {
            archived_topics.push(term);
        } else if status == "active" {
            active_topics.push(term);
        }
    }

    let mut kw_stmt = db.prepare(
        "SELECT term, category, phrase FROM opportunity_keyword ORDER BY term, category, phrase",
    )?;
    let opportunity_keywords = kw_stmt
        .query_map([], |r| {
            let raw_cat: String = r.get(1)?;
            let category = OpportunityCategoryArg::parse_db(&raw_cat).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(1, rusqlite::types::Type::Text, e.into())
            })?;
            Ok(OpportunityKeyword {
                term: r.get(0)?,
                category,
                phrase: r.get(2)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    // Use the topic evidence visible to CatalogTopics, including scoped observations.
    let explicit: BTreeSet<_> = archived_topics.iter().chain(&active_topics).chain(&saved_niches).collect();
    let evidence = videos.iter().flat_map(|video| {
        video.topic.iter()
            .chain(video.scoped_metrics.iter().filter(|scope| !scope.all_accounts).filter_map(|scope| scope.topic.as_ref()))
            .chain(video.window_memberships.iter().map(|membership| &membership.term))
    }).chain(niche_suggestions.iter().map(|row| &row.query))
      .chain(niche_creators.iter().map(|row| &row.query));
    for raw in evidence {
        let term = super::topic_key(raw);
        if term.is_empty() || explicit.contains(&term) { continue; }
        if let std::collections::btree_map::Entry::Vacant(entry) = batch_topic_revisions.entry(term) {
            let revision = super::research_topic_revision(db, entry.key())?;
            entry.insert(revision);
        }
    }
    Ok(Library {
        media_folder,
        playlists: super::playlist::all(db)?,
        creators,
        videos,
        outliers,
        niche_suggestions,
        niche_creators,
        active_topics,
        saved_niches,
        saved_topic_revisions,
        batch_topic_revisions,
        archived_topics,
        opportunity_keywords,
    })
}

/// Total linear-interpolated quantile over a sorted slice.
/// Returns `None` for empty inputs and clamps `fraction` to `[0.0, 1.0]`.
fn quantile(sorted: &[i64], fraction: f64) -> Option<f64> {
    if sorted.is_empty() {
        return None;
    }
    let clamped = fraction.clamp(0.0, 1.0);
    let index = (sorted.len() - 1) as f64 * clamped;
    let lower = sorted[index.floor() as usize] as f64;
    let upper = sorted[index.ceil() as usize] as f64;
    Some(lower + (upper - lower) * index.fract())
}

fn outliers(videos: &[Video]) -> Vec<Outlier> {
    // Cohorts are strictly separated by (platform, creator, age, metric) because
    // engagement scales differently across platforms like TikTok and YouTube.
    let mut cohorts = BTreeMap::new();
    for video in videos {
        let Some(published) = video.published_at else {
            continue;
        };
        let mut labels: Vec<_> = video
            .hashtags
            .iter()
            .map(|tag| ("hashtag", tag.clone()))
            .collect();
        if let Some(topic) = video
            .topic
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            labels.push(("topic", super::topic_key(topic)));
        }
        for (metric, measurement) in [
            ("likes", &video.latest_totals.likes),
            ("comments", &video.latest_totals.comments),
            ("shares", &video.latest_totals.shares),
            ("views", &video.latest_totals.views),
        ] {
            if let Some(measurement) = measurement {
                let age = match (measurement.checked_at - published) / 86400 {
                    0 => "under 1 day",
                    1..=6 => "1–6 days",
                    7..=29 => "7–29 days",
                    _ => "30+ days",
                };
                cohorts
                    .entry((video.platform, &video.creator_id, &video.handle, age, metric))
                    .or_insert_with(Vec::new)
                    .push((labels.clone(), &video.post_id, measurement.value));
            }
        }
    }
    let mut results = Vec::new();
    for ((platform, creator_id, handle, age, metric), mut entries) in cohorts {
        entries.sort_by_key(|entry| entry.2);
        let mut groups = BTreeMap::new();
        for (labels, id, count) in &entries {
            for label in labels {
                groups
                    .entry(label)
                    .or_insert_with(Vec::new)
                    .push((*id, *count));
            }
        }
        for (label, group) in groups {
            let peers: Vec<_> = entries
                .iter()
                .filter(|(labels, _, _)| !labels.contains(label))
                .map(|row| row.2)
                .collect();
            if peers.len() < 5 {
                continue;
            }
            let counts: Vec<_> = group.iter().map(|row| row.1).collect();
            let (Some(median), Some(q1), Some(peer_median), Some(q3)) = (
                quantile(&counts, 0.5),
                quantile(&peers, 0.25),
                quantile(&peers, 0.5),
                quantile(&peers, 0.75),
            ) else {
                continue;
            };
            if median > q3 + 1.5 * (q3 - q1) {
                results.push(Outlier {
                    platform,
                    creator_id: creator_id.clone(),
                    handle: handle.clone(),
                    topic: label.1.clone(),
                    kind: label.0,
                    metric,
                    age,
                    median,
                    peer_median,
                    peer_count: peers.len(),
                    posts: group.into_iter().map(|row| row.0.clone()).collect(),
                });
            }
        }
    }
    results
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quantile_is_total_for_empty_single_and_clamped_fractions() {
        assert_eq!(quantile(&[], 0.5), None);
        assert_eq!(quantile(&[42], 0.5), Some(42.0));
        assert_eq!(quantile(&[10, 20, 30, 40], 0.5), Some(25.0));
        assert_eq!(quantile(&[10, 20, 30, 40], -1.0), Some(10.0));
        assert_eq!(quantile(&[10, 20, 30, 40], 2.0), Some(40.0));
    }

    #[test]
    fn compute_views_per_day_uses_posted_age_with_1d_clamp_and_observation_fallback() {
        let now = 1_795_850_000_i64;
        // Posted 100 days ago with 1,000,000 views -> 10,000/day even if multi-check delta differs.
        let vpd = compute_views_per_day(
            Some(1_000_000),
            Some(now - 100 * 86_400),
            Some(900_000),
            Some(now - 86_400),
            now,
            now,
        );
        assert_eq!(vpd, Some(10_000.0));

        // Posted 2 hours ago -> clamped to 1.0 day minimum so velocity equals views (not 12x).
        let clamped = compute_views_per_day(
            Some(5_000),
            Some(now - 7_200),
            None,
            None,
            now,
            now,
        );
        assert_eq!(clamped, Some(5_000.0));

        // Missing posted date -> falls back to multi-observation delta over elapsed days.
        let fallback = compute_views_per_day(
            Some(30_000),
            None,
            Some(10_000),
            Some(now - 2 * 86_400),
            now,
            now,
        );
        assert_eq!(fallback, Some(10_000.0));

        // Missing both -> None.
        assert_eq!(compute_views_per_day(Some(30_000), None, None, None, now, now), None);
    }
}
