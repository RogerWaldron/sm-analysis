use super::{Check, Observation, Platform, SessionMode, Status, store_check};
use anyhow::{Context, Result, ensure};
use reqwest::Url;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
};
use tempfile::{NamedTempFile, tempdir_in};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Entry {
    post: Observation,
    cursor: String,
    save_available: bool,
}

#[derive(Deserialize)]
struct Listing {
    id: String,
    channel: String,
    name: String,
    url: String,
    entries: Vec<Entry>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PreparedDownload {
    #[serde(rename = "downloadURL")]
    download_url: Option<String>,
    subtitle_tracks: Vec<Value>,
    timed_subtitles: Vec<Value>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Member {
    post_id: String,
    save_available: bool,
}
#[derive(Serialize)]
pub(super) struct Playlist {
    id: String,
    channel: String,
    name: String,
    url: String,
    entries: Vec<Member>,
}

fn members(db: &Connection, id: &str) -> Result<Vec<Member>> {
    let mut stmt = db.prepare(
        "SELECT post,save_available FROM playlist_entry WHERE platform='tiktok' AND playlist=? ORDER BY position",
    )?;
    Ok(stmt
        .query_map([id], |row| {
            Ok(Member {
                post_id: row.get(0)?,
                save_available: row.get(1)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?)
}

pub(super) fn all(db: &Connection) -> Result<Vec<Playlist>> {
    let mut stmt = db.prepare(
        "SELECT id,handle,name,url FROM playlist WHERE platform='tiktok' ORDER BY handle,name,id",
    )?;
    let mut playlists = stmt
        .query_map([], |r| {
            Ok(Playlist {
                id: r.get(0)?,
                channel: r.get(1)?,
                name: r.get(2)?,
                url: r.get(3)?,
                entries: vec![],
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for playlist in &mut playlists {
        playlist.entries = members(db, &playlist.id)?;
    }
    Ok(playlists)
}

fn helper<T: DeserializeOwned>(args: &[&str], destination: Option<&Path>) -> Result<T> {
    let helper = std::env::current_exe()?.with_file_name("sm-analysis-playlist");
    let mut cmd = Command::new(helper);
    cmd.args(args);
    if let Some(folder) = destination {
        cmd.arg(folder);
    }
    let output = cmd
        .output()
        .context("starting the playlist client (build with make catalog-app or make build)")?;
    ensure!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr).trim()
    );
    Ok(serde_json::from_slice(&output.stdout)?)
}

fn folder(db: &Connection, database: &Path, id: &str) -> Result<PathBuf> {
    ensure!(
        !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()),
        "invalid numeric ID"
    );
    if let Some(root) = super::media::configured(db)? {
        ensure!(
            root.is_dir(),
            "media folder is unavailable: {}",
            root.display()
        );
        let dir = root.join(id);
        ensure!(
            !dir.is_symlink(),
            "playlist directory is a symbolic link: {}",
            dir.display()
        );
        return Ok(dir);
    }
    let database = fs::canonicalize(database)?;
    // Adjacent catalogs (including test catalogs) must have independent movie libraries.
    let mut name = database
        .file_name()
        .context("invalid database path")?
        .to_os_string();
    name.push(".playlists");
    Ok(database.with_file_name(name).join(id))
}

fn write_json(path: &Path, value: &Value) -> Result<()> {
    let mut staged = NamedTempFile::new_in(path.parent().context("missing parent")?)?;
    serde_json::to_writer_pretty(staged.as_file_mut(), value)?;
    staged.persist(path)?;
    Ok(())
}

pub(super) fn index(db: &mut Connection, database: &Path, id: &str) -> Result<()> {
    // All index writers read the latest committed membership under the same lock.
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    write_index(&tx, database, id)?;
    tx.commit()?;
    Ok(())
}

pub(super) fn write_index(db: &Connection, database: &Path, id: &str) -> Result<()> {
    let dir = folder(db, database, id)?;
    let (url, creator, name): (String, String, String) = db.query_row(
        "SELECT url,handle,name FROM playlist WHERE platform='tiktok' AND id=?",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let mut entries = Vec::new();
    for member in members(db, id)? {
        let lesson = dir.join(&member.post_id);
        let movie = lesson.join("source.mp4");
        let saved = movie.is_file() && !lesson.is_symlink() && !movie.is_symlink()
            && super::media::playable_movie(db, &("tiktok".to_owned(), member.post_id.clone()), &movie)?;
        let outcome = if saved { "downloaded" } else if member.save_available { "available" } else { "saveUnavailable" };
        entries.push(json!({"postId":member.post_id,"path":member.post_id,"outcome":outcome}));
    }
    fs::create_dir_all(&dir)?;
    let index_file = dir.join("index.json");
    if index_file.exists() {
        let existing: Value = crate::read(&index_file)?;
        ensure!(
            existing["playlistId"] == id,
            "existing index belongs to another playlist"
        );
    }
    write_json(
        &index_file,
        &json!({"playlistId":id,"url":url,"creator":creator,"name":name,"entries":entries}),
    )
}

pub(super) fn import(db: &mut Connection, database: &Path, url: &str) -> Result<String> {
    let checked_at: i64 = db.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    let listing: Listing = helper(&["list", url], None)?;
    save_listing(db, database, checked_at, listing)
}

fn save_listing(
    db: &mut Connection,
    database: &Path,
    checked_at: i64,
    listing: Listing,
) -> Result<String> {
    let dir = folder(db, database, &listing.id)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let previous: Option<(i64, String)> = tx
        .query_row(
            "SELECT checked,handle FROM playlist WHERE platform='tiktok' AND id=?",
            [&listing.id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    if let Some((time, owner)) = &previous {
        ensure!(*time <= checked_at, "a newer playlist check already finished");
        ensure!(
            !listing.entries.is_empty() || owner == &listing.channel,
            "an empty playlist listing cannot confirm a change of creator"
        );
    }
    let mut positions = Vec::new();
    let mut videos = Vec::new();
    for item in listing.entries {
        positions.push((item.post.post_id.clone(), item.cursor, item.save_available));
        videos.push(item.post);
    }
    if previous.is_some_and(|(time, _)| time == checked_at) {
        let same_metadata: bool = tx.query_row(
            "SELECT handle=?2 AND name=?3 AND url=?4 FROM playlist WHERE platform='tiktok' AND id=?1",
            params![listing.id, listing.channel, listing.name, listing.url], |row| row.get(0),
        )?;
        let mut stmt = tx.prepare("SELECT post,cursor,save_available FROM playlist_entry
            WHERE platform='tiktok' AND playlist=? ORDER BY position")?;
        let existing = stmt.query_map([&listing.id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
            .collect::<rusqlite::Result<Vec<(String, String, bool)>>>()?;
        ensure!(same_metadata && existing == positions, "different playlist data already exists for this check time");
    }
    store_check(
        &tx,
        Check {
            platform: Platform::Tiktok,
            creator: listing.channel.clone(),
            checked_at,
            playlist_url: Some(listing.url.clone()),
            single_post: false,
            status: Status::Complete,
            reason: None,
            source: "TikTok public playlist".into(),
            session_mode: SessionMode::Anonymous,
            session_label: None,
            videos,
        },
        &dir,
    )?;
    tx.execute("INSERT INTO playlist(platform,id,handle,name,url,checked) VALUES ('tiktok',?,?,?,?,?) ON CONFLICT(platform,id) DO UPDATE SET handle=excluded.handle,name=excluded.name,url=excluded.url,checked=excluded.checked",
        params![listing.id,listing.channel,listing.name,listing.url,checked_at])?;
    tx.execute("DELETE FROM playlist_entry WHERE platform='tiktok' AND playlist=?", [&listing.id])?;
    let mut observed_posts = Vec::with_capacity(positions.len());
    for (i, (post, cursor, available)) in positions.into_iter().enumerate() {
        tx.execute(
            "INSERT INTO playlist_entry(platform,playlist,position,post,cursor,save_available) VALUES ('tiktok',?,?,?,?,?)",
            params![listing.id, i as i64, post, cursor, available],
        )?;
        observed_posts.push(post);
    }
    super::queue_post_exports(&tx, "tiktok", &observed_posts)?;
    tx.commit()?;
    Ok(listing.id)
}

pub(super) fn download(db: &mut Connection, database: &Path, id: &str, post: &str) -> Result<()> {
    ensure!(
        !post.is_empty() && post.bytes().all(|c| c.is_ascii_digit()),
        "invalid post ID"
    );
    let dir = folder(db, database, id)?;
    let catalog_version: i64 = db.query_row("PRAGMA data_version", [], |r| r.get(0))?;
    let lookup = "SELECT p.url,p.handle,e.cursor,e.save_available FROM playlist_entry e JOIN playlist p ON p.platform=e.platform AND p.id=e.playlist WHERE p.platform='tiktok' AND p.id=? AND e.post=?";
    let (url, creator, cursor, previously_offered): (String, String, String, bool) = db
        .query_row(lookup, params![id, post], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })
        .context("post is not in this imported playlist")?;
    let lesson = dir.join(post);
    let movie = lesson.join("source.mp4");
    let mut pending = None;
    if !movie.is_file() {
        fs::create_dir_all(&dir)?;
        let staging = tempdir_in(&dir)?;
        let prepared: PreparedDownload =
            helper(&["prepare", &url, post, &cursor], Some(staging.path()))?;
        let offered = prepared.download_url.is_some();
        if offered != previously_offered {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            // Avoid overwriting a concurrent refresh with an older network response.
            let current_version: i64 = tx.query_row("PRAGMA data_version", [], |r| r.get(0))?;
            ensure!(
                current_version == catalog_version,
                "catalog changed while checking download availability; retry"
            );
            tx.execute(
                "UPDATE playlist_entry SET save_available=? WHERE platform='tiktok' AND playlist=? AND post=?",
                params![offered, id, post],
            )?;
            tx.commit()?;
        }
        let Some(offered_url) = prepared.download_url else {
            const DENIED: &str = "TikTok does not offer Save video for this post";
            // A previous attempt can commit the revocation before publishing its index.
            index(db, database, id)
                .with_context(|| format!("{DENIED}. Could not refresh the offline index"))?;
            anyhow::bail!(DENIED);
        };
        if !previously_offered {
            index(db, database, id)?;
        }
        let staged_movie = staging.path().join("source.mp4");
        super::transfer::download(&offered_url, &url, &staged_movie)?;
        helper::<()>(&["verify"], Some(&staged_movie)).context("checking the downloaded movie")?;
        let data = json!({"postId":post,"creator":creator,"postUrl":format!("https://www.tiktok.com/@{creator}/video/{post}"),
            "recordingId":format!("tiktok:{post}"),"movie":"source.mp4","lessonLabels":[],"demonstrationIntervals":[],
            "subtitleTracks":prepared.subtitle_tracks, "timedSubtitles":prepared.timed_subtitles});
        write_json(&staging.path().join("lesson.json"), &data)?;
        reserve_download(db, "tiktok", post, &movie, &staging)?;
        pending = Some(staging);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    ensure!(
        folder(&tx, database, id)? == dir,
        "media folder changed during download; retry"
    );
    let current: bool = tx
        .query_row(
            "SELECT save_available FROM playlist_entry WHERE platform='tiktok' AND playlist=? AND post=?",
            params![id, post],
            |r| r.get(0),
        )
        .context("playlist membership changed during download")?;
    if lesson.exists() {
        let existing: Value = crate::read(&lesson.join("lesson.json"))
            .context("checking existing lesson identity")?;
        ensure!(
            !lesson.is_symlink()
                && !movie.is_symlink()
                && existing["postId"] == post
                && existing["creator"] == creator
                && existing["recordingId"] == format!("tiktok:{post}"),
            "the existing lesson folder belongs to a different recording"
        );
    }
    ensure!(movie.is_file() || current, "post is no longer downloadable");
    let identity = publish_download(&tx, "tiktok", post, &lesson, pending)?;
    super::media::attach_with_identity(&tx, "tiktok", post, &movie, Some(&identity))?;
    tx.commit()?;
    Ok(())
}

pub(super) struct PostLink {
    url: String,
    channel: String,
    post_id: String,
}

pub(super) fn parse_post_url(raw: &str) -> Result<PostLink> {
    let parsed = Url::parse(raw.trim()).context("invalid TikTok post URL")?;
    ensure!(
        parsed.scheme() == "https"
            && parsed.username().is_empty()
            && parsed.password().is_none()
            && parsed.port().is_none(),
        "expected an https:// TikTok post URL"
    );
    let host = parsed
        .host_str()
        .map(str::to_ascii_lowercase)
        .context("missing host in TikTok post URL")?;
    ensure!(
        matches!(
            host.as_str(),
            "www.tiktok.com" | "tiktok.com" | "m.tiktok.com"
        ),
        "expected a tiktok.com post URL"
    );
    let segments: Vec<&str> = parsed
        .path_segments()
        .context("invalid TikTok post URL path")?
        .filter(|s| !s.is_empty())
        .collect();
    ensure!(
        segments.len() == 3 && segments[0].starts_with('@') && segments[1] == "video",
        "expected a TikTok post URL like https://www.tiktok.com/@creator/video/1234567890"
    );
    let channel = super::handle(segments[0])?;
    let post_id = segments[2];
    ensure!(
        !post_id.is_empty() && post_id.bytes().all(|b| b.is_ascii_digit()),
        "invalid numeric post ID in TikTok URL"
    );
    let url = format!("https://www.tiktok.com/@{channel}/video/{post_id}");
    Ok(PostLink {
        url,
        channel,
        post_id: post_id.to_owned(),
    })
}

fn direct_root(db: &Connection, database: &Path) -> Result<PathBuf> {
    if let Some(root) = super::media::configured(db)? {
        ensure!(
            root.is_dir(),
            "media folder is unavailable: {}",
            root.display()
        );
        return Ok(root);
    }
    adjacent_root(database)
}

fn adjacent_root(database: &Path) -> Result<PathBuf> {
    let database = fs::canonicalize(database)?;
    // Adjacent catalogs (including test catalogs) must have independent movie libraries.
    let mut name = database
        .file_name()
        .context("invalid database path")?
        .to_os_string();
    name.push(".videos");
    Ok(database.with_file_name(name))
}

/// Keep the configured identity available even while the drive is disconnected.
pub(super) fn selected_root(db: &Connection) -> Result<PathBuf> {
    match super::media::configured(db)? {
        Some(root) => Ok(root),
        None => adjacent_root(Path::new(db.path().context("catalog has no database path")?)),
    }
}

/// Automatic exports use an installed library. Direct downloads may create the adjacent default.
pub(super) fn export_root(db: &Connection) -> Result<Option<PathBuf>> {
    let database = db.path().context("catalog has no database path")?;
    let root = direct_root(db, Path::new(database))?;
    Ok(root.is_dir().then_some(root))
}

// Preserve the familiar directory for simple terms. Reserve '~' for hashed names so
// punctuation, Unicode and arbitrarily long terms cannot collide with a simple term.
fn topic_folder(raw: &str) -> String {
    folder_for_topic_key(&super::topic_key(raw))
}

pub(super) fn folder_for_topic_key(term: &str) -> String {
    use sha2::{Digest, Sha256};
    if !term.is_empty() && term.len() <= 180 && term.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return term.to_owned();
    }
    let slug = legacy_topic_folder(term);
    format!(
        "{}~{:x}",
        &slug[..slug.len().min(80)],
        Sha256::digest(term.as_bytes())
    )
}

fn legacy_topic_folder(raw: &str) -> String {
    let mut out = String::new();
    let mut prev_sep = false;
    for ch in raw.trim().chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch);
            prev_sep = false;
        } else if !prev_sep && !out.is_empty() {
            out.push('_');
            prev_sep = true;
        }
    }
    let cleaned = out.trim_end_matches('_');
    if cleaned.is_empty() {
        "Uncategorized".to_owned()
    } else {
        cleaned.to_owned()
    }
}

pub(super) fn sanitize_creator_slug(raw: &str) -> String {
    let mut out = String::new();
    let mut prev_sep = false;
    for ch in raw.trim().trim_start_matches('@').chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            prev_sep = false;
        } else if !prev_sep && !out.is_empty() {
            out.push('-');
            prev_sep = true;
        }
    }
    let cleaned = out.trim_end_matches('-');
    if cleaned.is_empty() {
        "unknown".to_owned()
    } else {
        cleaned.to_owned()
    }
}

fn resolve_creator_slug(db: &Connection, platform: Platform, raw_handle: &str) -> Result<String> {
    let handle = super::handle(raw_handle)?;
    let existing: Option<String> = db.query_row(
        "SELECT creator_id FROM creator_account WHERE platform=?1 AND handle=?2",
        params![platform.as_str(), handle], |row| row.get(0),
    ).optional()?;
    match existing {
        Some(id) => Ok(sanitize_creator_slug(&id)),
        None => super::available_creator_id(db, &handle),
    }
}

/// Ensure `<root>/<search_term>/<platform>` exists for niche-level metadata.
pub(super) fn ensure_niche_platform_folder(
    root: &Path,
    search_term: &str,
    platform: &str,
) -> Result<PathBuf> {
    let term_dir = root.join(topic_folder(search_term));
    let platform_dir = term_dir.join(platform);
    ensure!(
        !term_dir.is_symlink() && !platform_dir.is_symlink(),
        "niche media directory is a symbolic link: {}",
        platform_dir.display()
    );
    fs::create_dir_all(&platform_dir)?;
    Ok(platform_dir)
}

/// Ensure `<root>/<search_term>/<creator_slug>/<platform>/{Content,Ads}` exist.
pub(super) fn ensure_creator_platform_folders(
    root: &Path,
    search_term: &str,
    creator_slug: &str,
    platform: &str,
) -> Result<(PathBuf, PathBuf, PathBuf)> {
    let term_dir = root.join(topic_folder(search_term));
    let creator_dir = term_dir.join(sanitize_creator_slug(creator_slug));
    let platform_dir = creator_dir.join(platform);
    let content_dir = platform_dir.join("Content");
    let ads_dir = platform_dir.join("Ads");
    ensure!(
        !term_dir.is_symlink()
            && !creator_dir.is_symlink()
            && !platform_dir.is_symlink()
            && !content_dir.is_symlink()
            && !ads_dir.is_symlink(),
        "creator media directory is a symbolic link: {}",
        platform_dir.display()
    );
    fs::create_dir_all(&content_dir)?;
    fs::create_dir_all(&ads_dir)?;
    Ok((platform_dir, content_dir, ads_dir))
}

fn saved_topic(db: &Connection, platform: &str, post_id: &str) -> Result<Option<String>> {
    let topic: Option<String> = db
        .query_row(
            "SELECT topic FROM observed_video WHERE platform=?1 AND post=?2 AND catalog_term(topic)!='' ORDER BY checked DESC, check_id DESC LIMIT 1",
            params![platform, post_id],
            |r| r.get(0),
        )
        .optional()?;
    Ok(topic.filter(|t| !t.trim().is_empty()))
}

const AD_TAGS: &[&str] = &[
    "ad",
    "ads",
    "sponsored",
    "partner",
    "paidpartnership",
    "tiktokshop",
    "tiktokmademebuyit",
    "gifted",
    "promo",
    "affiliate",
];

fn detect_is_ad(
    db: &Connection,
    platform: &str,
    post_id: &str,
    ad_override: Option<bool>,
) -> Result<bool> {
    if let Some(explicit) = ad_override {
        return Ok(explicit);
    }
    // Respect persisted SQLite manual override when the caller did not force --ad / --content.
    let saved_override: Option<Option<i64>> = db
        .query_row(
            "SELECT ad_override FROM video WHERE platform=?1 AND post=?2",
            params![platform, post_id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(Some(flag)) = saved_override {
        return Ok(flag != 0);
    }
    let title: Option<String> = db
        .query_row(
            "SELECT title FROM observed_video WHERE platform=?1 AND post=?2 AND title IS NOT NULL ORDER BY checked DESC, check_id DESC LIMIT 1",
            params![platform, post_id],
            |r| r.get(0),
        )
        .optional()?;
    let mut stmt = db.prepare(
        "SELECT tag FROM hashtag WHERE platform=?1 AND post=?2 AND check_id=(
            SELECT check_id FROM observed_video WHERE platform=?1 AND post=?2 AND tags_known ORDER BY checked DESC, check_id DESC LIMIT 1
         )",
    )?;
    let tags = stmt
        .query_map(params![platform, post_id], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(discloses_ad(title.as_deref(), &tags))
}

pub(super) fn discloses_ad(title: Option<&str>, tags: &[String]) -> bool {
    if let Some(title) = title {
        let lower = title.to_lowercase();
        let markers = ["paid partnership", "sponsored by", "tiktok shop"];
        static GIFTED: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
            regex::Regex::new(r"\bgifted\b").expect("valid disclosure pattern")
        });
        if super::title_has_tag(&lower, AD_TAGS)
            || GIFTED.is_match(&lower)
            || markers.iter().any(|m| lower.contains(m))
        {
            return true;
        }
    }
    tags.iter().filter_map(|tag| super::normalized_hashtag(tag)).any(|tag| AD_TAGS.contains(&tag.as_str()))
}

pub(super) fn download_url(
    db: &mut Connection,
    database: &Path,
    link: PostLink,
    cookie: &str,
    topic: Option<&str>,
    ad_override: Option<bool>,
    session_label: Option<&str>,
) -> Result<PathBuf> {
    ensure!(!cookie.trim().is_empty(), "TikTok cookie cannot be empty");
    if session_label.is_some() {
        super::cookies::require_download_login(cookie, &link.url)?;
    }
    let root = direct_root(db, database)?;
    let resolved_topic = topic
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .or(saved_topic(db, "tiktok", &link.post_id)?)
        .unwrap_or_else(|| "Uncategorized".to_owned());
    let is_ad = detect_is_ad(db, "tiktok", &link.post_id, ad_override)?;
    let creator_slug = resolve_creator_slug(db, Platform::Tiktok, &link.channel)?;
    let (_platform_dir, content_dir, ads_dir) =
        ensure_creator_platform_folders(&root, &resolved_topic, &creator_slug, "tiktok")?;
    let bucket_dir = if is_ad { &ads_dir } else { &content_dir };
    let category = if is_ad { "Ads" } else { "Content" };
    let lesson = bucket_dir.join(&link.post_id);
    let movie = lesson.join("source.mp4");
    ensure!(
        !lesson.is_symlink() && !movie.is_symlink(),
        "lesson directory or movie is a symbolic link: {}",
        lesson.display()
    );
    let mut pending = None;
    if !movie.is_file() {
        let staging = tempdir_in(bucket_dir)?;
        let staged_movie = staging.path().join("source.mp4");
        super::transfer::download_post_url(&link.url, &link.post_id, cookie, session_label.is_some(), &staged_movie)?;
        helper::<()>(&["verify"], Some(&staged_movie)).context("checking the downloaded movie")?;
        let data = json!({
            "platform": "tiktok",
            "postId": link.post_id,
            "creatorId": creator_slug,
            "creator": link.channel,
            "postUrl": link.url,
            "recordingId": format!("tiktok:{}", link.post_id),
            "topic": resolved_topic,
            "category": category,
            "movie": "source.mp4",
            "lessonLabels": [],
            "demonstrationIntervals": [],
            "subtitleTracks": [],
            "timedSubtitles": [],
        });
        write_json(&staging.path().join("lesson.json"), &data)?;
        reserve_download(db, "tiktok", &link.post_id, &movie, &staging)?;
        pending = Some(staging);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    ensure!(
        direct_root(&tx, database)? == root,
        "media folder changed during download; retry"
    );
    ensure!(resolve_creator_slug(&tx, Platform::Tiktok, &link.channel)? == creator_slug,
        "creator folder changed during download; retry");
    if lesson.exists() {
        let metadata_path = lesson.join("lesson.json");
        if metadata_path.is_file() {
            let existing: Value =
                crate::read(&metadata_path).context("checking existing lesson identity")?;
            ensure!(
                existing["postId"] == link.post_id
                    && existing["creator"] == link.channel
                    && existing["recordingId"] == format!("tiktok:{}", link.post_id),
                "the existing lesson folder belongs to a different recording"
            );
        }
    }
    let existing_owner: Option<String> = tx
        .query_row(
            "SELECT handle FROM video WHERE platform='tiktok' AND post=?",
            [&link.post_id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(owner) = &existing_owner {
        ensure!(
            owner == &link.channel,
            "post {} already belongs to @{owner}",
            link.post_id
        );
    }
    let identity = publish_download(&tx, "tiktok", &link.post_id, &lesson, pending)?;
    let has_observation: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM observation WHERE platform='tiktok' AND post=?)",
        [&link.post_id],
        |r| r.get(0),
    )?;
    if !has_observation {
        let checked_at: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
        store_check(
            &tx,
            Check {
                platform: Platform::Tiktok,
                creator: link.channel.clone(),
                checked_at,
                playlist_url: None,
                single_post: true,
                status: Status::Complete,
                reason: None,
                source: "TikTok direct download".into(),
                session_mode: SessionMode::Authenticated,
                session_label: session_label.map(str::to_owned),
                videos: vec![Observation {
                    format_confirmed: false,
                    post_id: link.post_id.clone(),
                    published_at: None,
                    title: None,
                    topic: topic
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned),
                    creative_format: None,
                    thumbnail_path: None,
                    thumbnail_url: None,
                    movie_path: Some(movie.clone()),
                    hashtags: None,
                    likes: None,
                    comments: None,
                    shares: None,
                    views: None,
                }],
            },
            &root,
        )?;
    }
    super::media::attach_with_identity(&tx, "tiktok", &link.post_id, &movie, Some(&identity))?;
    super::queue_post_exports(&tx, "tiktok", std::slice::from_ref(&link.post_id))?;
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export VALUES (catalog_term(?1),'tiktok')", [resolved_topic])?;
    tx.commit()?;
    Ok(movie)
}

pub(super) struct YouTubeLink {
    pub(super) post_id: String,
    pub(super) is_short: bool,
    pub(super) url: String,
}

fn is_valid_youtube_id(id: &str) -> bool {
    (6..=20).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

pub(super) fn parse_youtube_url(raw: &str) -> Option<YouTubeLink> {
    let parsed = Url::parse(raw.trim()).ok()?;
    let host = parsed.host_str()?.to_ascii_lowercase();
    let is_yt = host == "youtu.be"
        || host == "youtube.com"
        || host.ends_with(".youtube.com")
        || ((host == "youtube-nocookie.com" || host.ends_with(".youtube-nocookie.com"))
            && parsed.path().starts_with("/embed/"));
    if !is_yt {
        return None;
    }
    let segments: Vec<&str> = parsed
        .path_segments()
        .map(|s| s.filter(|p| !p.is_empty()).collect())
        .unwrap_or_default();

    let (post_id, is_short) = if host == "youtu.be" {
        (segments.first()?.to_string(), false)
    } else if segments.first() == Some(&"shorts") {
        (segments.get(1)?.to_string(), true)
    } else if segments.first() == Some(&"watch") {
        let v = parsed
            .query_pairs()
            .find(|(k, _)| k == "v")
            .map(|(_, v)| v.into_owned())?;
        (v, false)
    } else if segments.first() == Some(&"embed") {
        (segments.get(1)?.to_string(), false)
    } else {
        return None;
    };

    if !is_valid_youtube_id(&post_id) {
        return None;
    }
    let canonical_url = if is_short {
        format!("https://www.youtube.com/shorts/{post_id}")
    } else {
        format!("https://www.youtube.com/watch?v={post_id}")
    };
    Some(YouTubeLink {
        post_id,
        is_short,
        url: canonical_url,
    })
}

// Commit the staged identity before any rename. A competing download can replace the
// reservation only while the destination is absent, under the same writer lock as publication.
fn reserve_download(
    db: &mut Connection, platform: &str, post: &str, movie: &Path, staging: &tempfile::TempDir,
) -> Result<()> {
    let identity = super::media::file_identity(&staging.path().join("source.mp4"))?
        .context("staged movie is unavailable")?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !movie.try_exists()? {
        let path = super::media::file_location(movie).context("cannot resolve movie location")?;
        tx.execute("INSERT INTO pending_movie_publication(platform,post,path,identity) VALUES (?1,?2,?3,?4)
            ON CONFLICT(platform,post,path) DO UPDATE SET identity=excluded.identity,source_identity=NULL,organizer_term=NULL,organizer_root=NULL",
            params![platform, post, path.to_str(), identity])?;
    }
    tx.commit()?;
    Ok(())
}

fn publish_download(
    db: &Connection, platform: &str, post: &str, lesson: &Path, staging: Option<tempfile::TempDir>,
) -> Result<String> {
    let movie = lesson.join("source.mp4");
    let path = super::media::file_location(&movie).context("cannot resolve movie location")?;
    let key = params![platform, post, path.to_str()];
    let reserved: Option<String> = db.query_row(
        "SELECT identity FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3",
        key, |row| row.get(0),
    ).optional()?;
    if movie.is_file() {
        if let Some(identity) = reserved
            && super::media::file_identity(&movie)?.as_ref() == Some(&identity) {
            return Ok(identity);
        }
        return super::media::verify_cached_movie(db, platform, post, &movie);
    }
    let staging = staging.context("movie disappeared during download; retry")?;
    let source = staging.path().join("source.mp4");
    let identity = super::media::file_identity(&source)?.context("staged movie is unavailable")?;
    ensure!(reserved.as_ref() == Some(&identity), "staged movie reservation changed; retry");
    if lesson.exists() {
        // Preserve existing lesson annotations when restoring a missing movie.
        tempfile::TempPath::from_path(source).persist_noclobber(movie)
            .context("installing the movie into the existing lesson")?;
    } else {
        fs::rename(staging.path(), lesson)?;
    }
    Ok(identity)
}

fn find_yt_dlp() -> Result<PathBuf> {
    let candidates = [
        PathBuf::from("/opt/homebrew/bin/yt-dlp"),
        PathBuf::from("/usr/local/bin/yt-dlp"),
        PathBuf::from("yt-dlp"),
    ];
    for candidate in &candidates {
        if candidate.is_absolute() && candidate.is_file() {
            return Ok(candidate.clone());
        }
        if !candidate.is_absolute()
            && Command::new(candidate)
                .arg("--version")
                .output()
                .map(|o| o.status.success())
                .unwrap_or(false)
        {
            return Ok(candidate.clone());
        }
    }
    anyhow::bail!("yt-dlp not found. Install it with: brew install yt-dlp");
}

fn sanitize_youtube_handle(raw: &str) -> Option<String> {
    super::handle(raw).ok().filter(|h| h != "na")
}

pub(super) fn download_youtube_url(
    db: &mut Connection,
    database: &Path,
    link: YouTubeLink,
    cookie_file: Option<&Path>,
    topic: Option<&str>,
    handle_override: Option<&str>,
    ad_override: Option<bool>,
    session_label: Option<&str>,
) -> Result<PathBuf> {
    let root = direct_root(db, database)?;
    let resolved_topic = topic
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .or(saved_topic(db, "youtube", &link.post_id)?)
        .unwrap_or_else(|| "Uncategorized".to_owned());

    let existing_owner: Option<String> = db
        .query_row(
            "SELECT handle FROM video WHERE platform='youtube' AND post=?",
            [&link.post_id],
            |r| r.get(0),
        )
        .optional()?;

    let jar = cookie_file.map(super::cookies::youtube_jar).transpose()?;
    let cookie_file = jar.as_ref().map(|jar| jar.path());
    let check_login = || -> Result<()> {
        if let Some(file) = cookie_file.filter(|_| session_label.is_some()) {
            super::cookies::require_download_login(&fs::read_to_string(file)?, &link.url)?;
        }
        Ok(())
    };
    check_login()?;
    let channel_handle = existing_owner
        .clone()
        .or_else(|| handle_override.and_then(sanitize_youtube_handle))
        .or_else(|| {
            let mut probe = Command::new(find_yt_dlp().ok()?);
            probe.args(["--no-playlist", "--skip-download", "--print", "%(uploader_id)s"]);
            if let Some(cf) = cookie_file {
                probe.arg("--cookies").arg(cf);
            }
            probe.arg(&link.url);
            probe
                .output()
                .ok()
                .filter(|o| o.status.success())
                .and_then(|o| String::from_utf8(o.stdout).ok())
                .and_then(|s| s.lines().next().and_then(sanitize_youtube_handle))
        })
        .unwrap_or_else(|| {
            if link.is_short {
                "youtube_shorts".to_owned()
            } else {
                "youtube_creator".to_owned()
            }
        });

    let is_ad = detect_is_ad(db, "youtube", &link.post_id, ad_override)?;
    let creator_slug = resolve_creator_slug(db, Platform::Youtube, &channel_handle)?;
    let (_platform_dir, content_dir, ads_dir) =
        ensure_creator_platform_folders(&root, &resolved_topic, &creator_slug, "youtube")?;
    let bucket_dir = if is_ad { &ads_dir } else { &content_dir };
    let category = if is_ad { "Ads" } else { "Content" };
    let lesson = bucket_dir.join(&link.post_id);
    let movie = lesson.join("source.mp4");
    ensure!(
        !lesson.is_symlink() && !movie.is_symlink(),
        "lesson directory or movie is a symbolic link: {}",
        lesson.display()
    );

    let mut pending = None;
    if !movie.is_file() {
        let staging = tempdir_in(bucket_dir)?;
        let staged_movie = staging.path().join("source.mp4");
        let mut cmd = Command::new(find_yt_dlp()?);
        cmd.args([
            "--no-playlist",
            "--no-warnings",
            "-f",
            "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/b",
            "--merge-output-format",
            "mp4",
            "-o",
        ])
        .arg(&staged_movie);
        if let Some(cf) = cookie_file {
            cmd.arg("--cookies").arg(cf);
        }
        cmd.arg(&link.url);

        // The metadata probe may have taken time or updated its private cookie jar.
        check_login()?;
        let output = cmd.output().context("running yt-dlp")?;
        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            anyhow::bail!("yt-dlp download failed: {}", stderr.trim());
        }
        ensure!(
            staged_movie.is_file() && fs::metadata(&staged_movie)?.len() > 0,
            "yt-dlp completed without creating a valid MP4 file"
        );
        let data = json!({
            "platform": "youtube",
            "postId": link.post_id,
            "creatorId": creator_slug,
            "creator": channel_handle,
            "postUrl": link.url,
            "recordingId": format!("youtube:{}", link.post_id),
            "topic": resolved_topic,
            "category": category,
            "movie": "source.mp4",
            "lessonLabels": [],
            "demonstrationIntervals": [],
            "subtitleTracks": [],
            "timedSubtitles": [],
        });
        write_json(&staging.path().join("lesson.json"), &data)?;
        reserve_download(db, "youtube", &link.post_id, &movie, &staging)?;
        pending = Some(staging);
    }

    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    ensure!(
        direct_root(&tx, database)? == root,
        "media folder changed during download; retry"
    );
    ensure!(resolve_creator_slug(&tx, Platform::Youtube, &channel_handle)? == creator_slug,
        "creator folder changed during download; retry");
    let identity = publish_download(&tx, "youtube", &link.post_id, &lesson, pending)?;
    let has_observation: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM observation WHERE platform='youtube' AND post=?)",
        [&link.post_id],
        |r| r.get(0),
    )?;
    let checked_at: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    if has_observation && link.is_short {
        super::observe_format(&tx, "youtube", &link.post_id, "YouTube Short", checked_at, true)?;
    }
    if !has_observation {
        store_check(
            &tx,
            Check {
                platform: Platform::Youtube,
                creator: channel_handle.clone(),
                checked_at,
                playlist_url: None,
                single_post: true,
                status: Status::Complete,
                reason: None,
                source: "yt-dlp direct download".into(),
                session_mode: if cookie_file.is_some() {
                    SessionMode::Authenticated
                } else {
                    SessionMode::Anonymous
                },
                session_label: session_label.map(str::to_owned),
                videos: vec![Observation {
                    format_confirmed: link.is_short,
                    post_id: link.post_id.clone(),
                    published_at: None,
                    title: None,
                    topic: topic
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned),
                    creative_format: Some(
                        if link.is_short {
                            "YouTube Short"
                        } else {
                            "YouTube Long-Form"
                        }
                        .to_owned(),
                    ),
                    thumbnail_path: None,
                    thumbnail_url: None,
                    movie_path: Some(movie.clone()),
                    hashtags: None,
                    likes: None,
                    comments: None,
                    shares: None,
                    views: None,
                }],
            },
            &root,
        )?;
    }
    super::media::attach_with_identity(&tx, "youtube", &link.post_id, &movie, Some(&identity))?;
    super::queue_post_exports(&tx, "youtube", std::slice::from_ref(&link.post_id))?;
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export VALUES (catalog_term(?1),'youtube')", [resolved_topic])?;
    tx.commit()?;
    Ok(movie)
}

/// Discover `<post_id>/{lesson.json,source.mp4}` folders on disk that aren't yet
/// registered in `creators.sqlite3` (e.g. after switching to a fresh creator DB)
/// and register them so `organize-media` can migrate them cleanly.
fn import_disk_lessons(db: &mut Connection, root: &Path) -> Result<()> {
    let mut pending = vec![root.to_path_buf()];
    let mut discovered = Vec::new();
    while let Some(dir) = pending.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(entries) => entries,
            Err(_) => continue,
        };
        if dir != root && dir.join("index.json").is_file() {
            continue;
        }
        let lesson_file = dir.join("lesson.json");
        let movie_file = dir.join("source.mp4");
        if lesson_file.is_file() && movie_file.is_file() {
            discovered.push((lesson_file, movie_file));
            continue;
        }
        for entry in entries.flatten() {
            if entry.file_name().as_encoded_bytes().starts_with(b".") {
                continue;
            }
            if entry.file_type().is_ok_and(|t| t.is_dir()) {
                pending.push(entry.path());
            }
        }
    }

    for (lesson_file, movie_file) in discovered {
        let Ok(meta) = crate::read::<Value>(&lesson_file) else {
            continue;
        };
        let Some(post_id) = meta["postId"].as_str().map(str::trim).filter(|s| !s.is_empty()) else {
            continue;
        };
        let Some(creator) = meta["creator"].as_str().map(str::trim).filter(|s| !s.is_empty()) else {
            continue;
        };
        let platform = match meta["platform"].as_str() {
            Some("youtube") => Platform::Youtube,
            _ => Platform::Tiktok,
        };
        let platform_str = platform.as_str();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if tx.prepare("SELECT 1 FROM video WHERE platform=?1 AND post=?2
            UNION ALL SELECT 1 FROM disk_import_exclusion WHERE platform=?1 AND post=?2")?
            .exists(params![platform_str,post_id])? {
            continue;
        }
        let key = (platform_str.to_owned(), post_id.to_owned());
        let Some(identity) = super::media::verified_source(&tx, &key, &movie_file)? else {
            continue;
        };
        let topic = meta["topic"]
            .as_str()
            .map(str::trim)
            .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("uncategorized"))
            .map(str::to_owned);
        let checked_at: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
        if store_check(
            &tx,
            Check {
                platform,
                creator: creator.to_owned(),
                checked_at,
                playlist_url: None,
                single_post: true,
                status: Status::Complete,
                reason: None,
                source: "disk lesson import".into(),
                session_mode: SessionMode::Anonymous,
                session_label: None,
                videos: vec![Observation {
                    format_confirmed: false,
                    post_id: post_id.to_owned(),
                    published_at: None,
                    title: None,
                    topic,
                    creative_format: None,
                    thumbnail_path: None,
                    thumbnail_url: None,
                    movie_path: Some(movie_file.clone()),
                    hashtags: None,
                    likes: None,
                    comments: None,
                    shares: None,
                    views: None,
                }],
            },
            root,
        ).is_err() { continue; }
        super::media::attach_with_identity(&tx, platform_str, post_id, &movie_file, Some(&identity))?;
        tx.commit()?;
    }
    Ok(())
}

/// Migrate existing saved movies under `<media-folder>` into
/// `<search_term>/<creator_id>/<platform>/{Content,Ads}/<post_id>/source.mp4`
/// and refresh both niche-wide and creator-level `hashtags.json` files.
pub(super) fn organize_media(db: &mut Connection, database: &Path) -> Result<usize> {
    let root = direct_root(db, database)?;
    ensure!(root.is_dir(), "media folder is unavailable: {}", root.display());
    super::media::finish_pending_cleanup(db)?;
    queue_existing_exports(db, &root)?;
    import_disk_lessons(db, &root)?;
    let data_version: i64 = db.query_row("PRAGMA data_version", [], |r| r.get(0))?;
    let mut stmt = db.prepare(
        "SELECT v.platform, v.post, a.creator_id, v.handle, COALESCE(v.attached_movie,
             (SELECT movie FROM observed_video o WHERE o.platform=v.platform AND o.post=v.post AND movie IS NOT NULL
              ORDER BY checked DESC,check_id DESC LIMIT 1))
         FROM video v
         JOIN creator_account a ON a.platform = v.platform AND a.handle = v.handle",
    )?;
    let rows = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, Option<String>>(4)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);

    // Also discover local movies in `<media-folder>` that aren't yet explicitly attached.
    let missing = rows.iter().filter(|row| row.4.as_deref().is_none_or(|p| !Path::new(p).is_file()))
        .map(|row| (row.0.clone(), row.1.clone())).collect();
    let mut discovered = super::media::sources(db, &root, &missing)?;
    let references = super::media::movie_references(db)?;

    let mut moved = 0usize;
    let mut touched_pairs: std::collections::BTreeSet<(String, String)> =
        std::collections::BTreeSet::new();

    for (platform, post_id, creator_id, _handle, attached) in rows {
        let key = (platform.clone(), post_id.clone());
        let current_movie = match attached.map(PathBuf::from).filter(|p| p.is_file()) {
            Some(path) => path,
            None => match discovered.remove(&key).flatten() {
                Some(path) if path.is_file() => path,
                _ => continue,
            },
        };
        let Some(source_identity) = super::media::verified_source(db, &key, &current_movie)? else { continue };
        let current_movie = fs::canonicalize(current_movie)?;
        let rel = match current_movie.strip_prefix(&root) {
            Ok(rel) => rel,
            Err(_) => continue,
        };
        let parts: Vec<_> = rel
            .components()
            .map(|c| c.as_os_str().to_string_lossy().into_owned())
            .collect();
        // Leave imported numeric playlist folders intact so playlist index.json stays valid.
        if parts.len() == 3
            && parts[0].bytes().all(|b| b.is_ascii_digit())
            && root.join(&parts[0]).join("index.json").is_file()
        {
            continue;
        }

        let mut tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let version: i64 = tx.query_row("PRAGMA data_version", [], |r| r.get(0))?;
        if version != data_version {
            anyhow::bail!("catalog changed during media organization; retry");
        }
        let term = saved_topic(&tx, &platform, &post_id)?
            .unwrap_or_else(|| "Uncategorized".to_owned());
        let is_ad = detect_is_ad(&tx, &platform, &post_id, None)?;
        let creator_slug = sanitize_creator_slug(&creator_id);
        let (_platform_dir, content_dir, ads_dir) =
            ensure_creator_platform_folders(&root, &term, &creator_slug, &platform)?;
        let target_bucket = if is_ad { ads_dir } else { content_dir };
        let target_lesson = target_bucket.join(&post_id);
        let target_movie = target_lesson.join("source.mp4");
        touched_pairs.insert((term.clone(), platform.clone()));

        if super::media::file_identity(&current_movie)?.as_ref() != Some(&source_identity) {
            continue;
        }
        if current_movie == target_movie {
            super::media::attach_with_identity(&tx, &platform, &post_id, &target_movie, Some(&source_identity))?;
            tx.commit()?;
            continue;
        }

        let Some(current_lesson) = current_movie.parent() else {
            continue;
        };
        let old_bucket = current_lesson.parent().map(Path::to_path_buf);
        let shared = references.get(&current_movie).is_some_and(|owners| owners.iter().any(|owner| owner != &key));
        let can_move_lesson = current_movie.file_name().is_some_and(|name| name == "source.mp4")
            && !references.iter().any(|(file, owners)| file.starts_with(current_lesson) && owners.iter().any(|owner| owner != &key));
        let target_key = target_movie.to_str().context("invalid destination path")?;
        let reservation = params![platform, post_id, target_key, source_identity];
        let move_lesson = can_move_lesson && current_lesson.file_name().and_then(|n| n.to_str()) == Some(post_id.as_str())
            && !target_lesson.exists();
        let mut staged = None;
        let destination_identity = if target_movie.try_exists()? {
            let stamp: Option<String> = tx.query_row("SELECT identity FROM pending_movie_publication
                WHERE platform=?1 AND post=?2 AND path=?3 AND source_identity=?4",
                reservation, |r| r.get(0)).optional()?;
            stamp.with_context(|| format!("destination movie already exists: {}", target_movie.display()))?
        } else {
            let identity = if move_lesson {
                source_identity.clone()
            } else {
                fs::create_dir_all(&target_lesson)?;
                ensure!(!target_lesson.is_symlink(), "lesson directory is a symbolic link");
                let mut copy = NamedTempFile::new_in(&target_lesson)?;
                std::io::copy(&mut fs::File::open(&current_movie)?, copy.as_file_mut())?;
                let identity = super::media::file_identity(copy.path())?.context("missing staged copy")?;
                staged = Some(copy);
                identity
            };
            tx.execute("INSERT OR REPLACE INTO pending_movie_publication(platform,post,path,source_identity,identity,organizer_root,organizer_term)
                VALUES (?1,?2,?3,?4,?5,?6,catalog_term(?7))", params![platform, post_id, target_key, source_identity, identity,root.to_str(),term])?;
            tx.commit()?;
            tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let version: i64 = tx.query_row("PRAGMA data_version", [], |r| r.get(0))?;
            ensure!(version == data_version && super::media::file_identity(&current_movie)?.as_ref() == Some(&source_identity),
                    "catalog or source changed during media organization; retry");
            if let Some(copy) = staged {
                copy.persist_noclobber(&target_movie)?;
            } else {
                ensure!(!target_lesson.try_exists()?, "destination lesson already exists");
                fs::rename(current_lesson, &target_lesson)?;
            }
            identity
        };
        super::media::attach_with_identity(&tx, &platform, &post_id, &target_movie, Some(&destination_identity))?;
        tx.commit()?;
        if !shared && current_movie.is_file() {
            let cleanup = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let current_version: i64 = cleanup.query_row("PRAGMA data_version", [], |r| r.get(0))?;
            if current_version == data_version && super::media::file_identity(&current_movie)?.as_ref() == Some(&source_identity) {
                fs::remove_file(&current_movie)?;
            }
            cleanup.commit()?;
        }

        // Remove legacy empty `<search_term>/{Content,Ads}` folders after migration.
        if let Some(bucket) = old_bucket
            && bucket != target_bucket
            && matches!(
                bucket.file_name().and_then(|n| n.to_str()),
                Some("Content" | "Ads")
            )
        {
            let _ = fs::remove_dir(&bucket);
        }

        moved += 1;
    }

    let mut topic_stmt = db.prepare(
        "SELECT DISTINCT catalog_export_term(topic), platform FROM observed_video
         UNION SELECT term,platform FROM pending_hashtag_export",
    )?;
    let topics = topic_stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(topic_stmt);
    for pair in topics {
        touched_pairs.insert(pair);
    }

    for (topic, platform) in touched_pairs {
        write_all_hashtag_metrics_for_topic(db, &root, &topic, &platform)?;
        // Remove legacy top-level `<search_term>/hashtags.json` if superseded by `<search_term>/<platform>/hashtags.json`.
        let legacy_tags = root
            .join(topic_folder(&topic))
            .join("hashtags.json");
        if legacy_tags.is_file() {
            let _ = fs::remove_file(&legacy_tags);
        }
    }
    Ok(moved)
}

fn median_i64(values: &mut [i64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }
    values.sort_unstable();
    let mid = values.len() / 2;
    if values.len() % 2 == 1 {
        Some(values[mid] as f64)
    } else {
        Some((values[mid - 1] as f64 + values[mid] as f64) / 2.0)
    }
}

struct PostMetricRow {
    platform: String,
    post_id: String,
    likes: Option<i64>,
    comments: Option<i64>,
    shares: Option<i64>,
    views: Option<i64>,
}

fn aggregate_hashtags(
    db: &Connection,
    posts: &[PostMetricRow],
) -> Result<(usize, usize, Vec<Value>)> {
    let mut tag_stmt = db.prepare(
        "SELECT DISTINCT catalog_hashtag(tag) FROM hashtag WHERE platform=?1 AND post=?2 AND check_id=(
            SELECT check_id FROM observed_video WHERE platform=?1 AND post=?2 AND tags_known ORDER BY checked DESC, check_id DESC LIMIT 1
         )",
    )?;

    #[derive(Default)]
    struct TagAgg {
        posts: Vec<String>,
        organic_posts: usize,
        sponsored_posts: usize,
        views: Vec<i64>,
        likes: Vec<i64>,
        total_views: i128,
        total_likes: i128,
        total_comments: i128,
        total_shares: i128,
    }

    let mut by_tag: std::collections::BTreeMap<String, TagAgg> = std::collections::BTreeMap::new();
    let mut organic_total = 0usize;
    let mut sponsored_total = 0usize;

    for row in posts {
        let is_ad = detect_is_ad(db, &row.platform, &row.post_id, None)?;
        if is_ad {
            sponsored_total += 1;
        } else {
            organic_total += 1;
        }
        let tags = tag_stmt
            .query_map(params![&row.platform, &row.post_id], |r| {
                r.get::<_, Option<String>>(0)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for tag in tags.into_iter().flatten() {
            let entry = by_tag.entry(tag).or_default();
            entry.posts.push(row.post_id.clone());
            if is_ad {
                entry.sponsored_posts += 1;
            } else {
                entry.organic_posts += 1;
            }
            if let Some(v) = row.views {
                entry.views.push(v);
                entry.total_views += i128::from(v);
            }
            if let Some(l) = row.likes {
                entry.likes.push(l);
                entry.total_likes += i128::from(l);
            }
            if let Some(c) = row.comments {
                entry.total_comments += i128::from(c);
            }
            if let Some(s) = row.shares {
                entry.total_shares += i128::from(s);
            }
        }
    }

    let mut rows: Vec<(String, TagAgg)> = by_tag.into_iter().collect();
    rows.sort_by(|a, b| {
        b.1.organic_posts
            .cmp(&a.1.organic_posts)
            .then_with(|| b.1.posts.len().cmp(&a.1.posts.len()))
            .then_with(|| b.1.total_views.cmp(&a.1.total_views))
            .then_with(|| a.0.cmp(&b.0))
    });

    let hashtag_json: Vec<Value> = rows
        .into_iter()
        .map(|(tag, mut agg)| {
            agg.posts.sort();
            json!({
                "tag": tag,
                "postCount": agg.posts.len(),
                "organicPostCount": agg.organic_posts,
                "sponsoredPostCount": agg.sponsored_posts,
                "totalViews": agg.total_views,
                "totalLikes": agg.total_likes,
                "totalComments": agg.total_comments,
                "totalShares": agg.total_shares,
                "medianViews": median_i64(&mut agg.views),
                "medianLikes": median_i64(&mut agg.likes),
                "posts": agg.posts,
            })
        })
        .collect();

    Ok((organic_total, sponsored_total, hashtag_json))
}

// Use the same cohort for niche totals, creator totals and the list of creator files to refresh.
const TOPIC_COHORT: &str = "(
    EXISTS (SELECT 1 FROM window_membership m WHERE m.platform=v.platform AND m.post=v.post
        AND m.term=catalog_term(?2) AND m.status!='dropped')
    OR EXISTS (
        SELECT 1 FROM (
            SELECT o.topic,c.session_mode,c.session_key,
                ROW_NUMBER() OVER (session ORDER BY (catalog_term(o.topic)!='') DESC,o.checked DESC,o.check_id DESC) AS topic_order,
                FIRST_VALUE(o.title) OVER (session ORDER BY (o.title IS NOT NULL) DESC,o.checked DESC,o.check_id DESC) AS title,
                FIRST_VALUE(CASE WHEN o.tags_known THEN o.check_id END)
                    OVER (session ORDER BY o.tags_known DESC,o.checked DESC,o.check_id DESC) AS tag_check
            FROM observed_video o JOIN account_check c ON c.id=o.check_id
            WHERE o.platform=v.platform AND o.post=v.post
            WINDOW session AS (PARTITION BY c.session_mode,c.session_key)
        ) s WHERE s.topic_order=1 AND catalog_export_term(s.topic)=catalog_term(?2)
          AND NOT EXISTS (SELECT 1 FROM window_membership m WHERE m.platform=v.platform AND m.post=v.post
              AND m.term=catalog_term(?2) AND m.session_mode=s.session_mode
              AND catalog_session_key(m.session_mode,m.session_label)=s.session_key)
          AND NOT EXISTS (SELECT 1 FROM window_removal r WHERE r.platform=v.platform AND r.post=v.post
              AND r.term=catalog_term(?2) AND r.session_mode=s.session_mode
              AND catalog_session_key(r.session_mode,r.session_label)=s.session_key
              AND r.window=catalog_window(v.platform,v.creative_format,v.handle,
                  EXISTS(SELECT 1 FROM hashtag h WHERE h.platform=v.platform AND h.post=v.post
                      AND catalog_hashtag(h.tag) IN ('short','shorts') AND h.check_id=s.tag_check),s.title))))";

/// Write niche-wide hashtag metrics into `<root>/<search_term>/<platform>/hashtags.json`.
pub(super) fn write_niche_hashtag_metrics(
    db: &Connection,
    root: &Path,
    search_term: &str,
    platform: &str,
) -> Result<PathBuf> {
    let trimmed = search_term.trim();
    let platform_dir = ensure_niche_platform_folder(root, trimmed, platform)?;

    let mut post_stmt = db.prepare(&format!(
        "SELECT v.platform, v.post, o.likes, o.comments, o.shares, o.views
         FROM video v
         JOIN observed_video o ON o.platform = v.platform AND o.post = v.post
           AND o.check_id = (SELECT check_id FROM observed_video WHERE platform = v.platform AND post = v.post
                ORDER BY (views IS NOT NULL OR likes IS NOT NULL OR comments IS NOT NULL OR shares IS NOT NULL) DESC,
                         checked DESC, check_id DESC LIMIT 1)
         WHERE v.platform = ?1
           AND {TOPIC_COHORT}"),
    )?;
    let posts = post_stmt
        .query_map(params![platform, trimmed], |r| {
            Ok(PostMetricRow {
                platform: r.get(0)?,
                post_id: r.get(1)?,
                likes: r.get(2)?,
                comments: r.get(3)?,
                shares: r.get(4)?,
                views: r.get(5)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(post_stmt);

    let (organic_total, sponsored_total, hashtag_json) = aggregate_hashtags(db, &posts)?;
    let updated_at: i64 = db.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    let path = platform_dir.join("hashtags.json");
    write_json(
        &path,
        &json!({
            "scope": "niche",
            "platform": platform,
            "searchTerm": trimmed,
            "folder": topic_folder(trimmed),
            "updatedAt": updated_at,
            "totalPosts": posts.len(),
            "organicPosts": organic_total,
            "sponsoredPosts": sponsored_total,
            "hashtags": hashtag_json,
        }),
    )?;
    Ok(path)
}

/// Write creator-level hashtag metrics into `<root>/<search_term>/<creator_id>/<platform>/hashtags.json`.
pub(super) fn write_creator_hashtag_metrics(
    db: &Connection,
    root: &Path,
    search_term: &str,
    creator_id: &str,
    platform: &str,
) -> Result<PathBuf> {
    let trimmed = search_term.trim();
    let creator_slug = sanitize_creator_slug(creator_id);
    let (platform_dir, _content_dir, _ads_dir) =
        ensure_creator_platform_folders(root, trimmed, &creator_slug, platform)?;

    let mut post_stmt = db.prepare(&format!(
        "SELECT v.platform, v.post, o.likes, o.comments, o.shares, o.views
         FROM video v
         JOIN creator_account a ON a.platform = v.platform AND a.handle = v.handle
         JOIN observed_video o ON o.platform = v.platform AND o.post = v.post
           AND o.check_id = (SELECT check_id FROM observed_video WHERE platform = v.platform AND post = v.post
                ORDER BY (views IS NOT NULL OR likes IS NOT NULL OR comments IS NOT NULL OR shares IS NOT NULL) DESC,
                         checked DESC, check_id DESC LIMIT 1)
         WHERE v.platform = ?1
           AND a.creator_id = ?3
           AND {TOPIC_COHORT}"),
    )?;
    let posts = post_stmt
        .query_map(params![platform, trimmed, creator_id], |r| {
            Ok(PostMetricRow {
                platform: r.get(0)?,
                post_id: r.get(1)?,
                likes: r.get(2)?,
                comments: r.get(3)?,
                shares: r.get(4)?,
                views: r.get(5)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(post_stmt);

    let (organic_total, sponsored_total, hashtag_json) = aggregate_hashtags(db, &posts)?;
    let updated_at: i64 = db.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    let path = platform_dir.join("hashtags.json");
    write_json(
        &path,
        &json!({
            "scope": "creator",
            "platform": platform,
            "creatorId": creator_id,
            "creatorFolder": creator_slug,
            "searchTerm": trimmed,
            "folder": topic_folder(trimmed),
            "updatedAt": updated_at,
            "totalPosts": posts.len(),
            "organicPosts": organic_total,
            "sponsoredPosts": sponsored_total,
            "hashtags": hashtag_json,
        }),
    )?;
    Ok(path)
}

fn directory_identity(path: &Path) -> Result<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    let metadata = fs::metadata(path)?;
    Ok((metadata.dev(), metadata.ino()))
}

fn export_metadata(file: &Path, term: &str, platform: &str, scope: &str) -> Option<Value> {
    if !file.is_file() || file.is_symlink() {
        return None;
    }
    let meta = crate::read::<Value>(file).ok()?;
    (meta["scope"] == scope
        && meta["platform"] == platform
        && super::topic_key(meta["searchTerm"].as_str()?) == super::topic_key(term))
    .then_some(meta)
}

/// Recover previously published topics even after their last database row was deleted.
pub(super) fn queue_existing_exports(db: &Connection, root: &Path) -> Result<()> {
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        if !entry.file_type()?.is_dir() {
            continue;
        }
        for platform in ["youtube", "tiktok"] {
            let dir = entry.path().join(platform);
            let file = dir.join("hashtags.json");
            if dir.is_symlink() || file.is_symlink() || !file.is_file() {
                continue;
            }
            let Ok(meta) = crate::read::<Value>(&file) else {
                continue;
            };
            let Some(term) = meta["searchTerm"].as_str() else {
                continue;
            };
            if meta["scope"] == "niche" && meta["platform"] == platform && !term.trim().is_empty() {
                db.execute(
                    "INSERT OR IGNORE INTO pending_hashtag_export VALUES (catalog_term(?1),?2)",
                    params![term, platform],
                )?;
            }
        }
    }
    Ok(())
}

/// Write niche-wide `<search_term>/<platform>/hashtags.json` and every creator's
/// `<search_term>/<creator_id>/<platform>/hashtags.json` for a search term and platform.
pub(super) fn write_all_hashtag_metrics_for_topic(
    db: &mut Connection,
    root: &Path,
    search_term: &str,
    platform: &str,
) -> Result<()> {
    let trimmed = search_term.trim();
    if trimmed.is_empty() {
        return Ok(());
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    ensure!(export_root(&tx)?.as_deref() == Some(root), "media folder changed or is unavailable");
    write_niche_hashtag_metrics(&tx, root, trimmed, platform)?;
    let mut creator_stmt = tx.prepare(&format!(
        "SELECT DISTINCT a.creator_id
         FROM video v
         JOIN creator_account a ON a.platform = v.platform AND a.handle = v.handle
         WHERE v.platform = ?1
           AND {TOPIC_COHORT}"),
    )?;
    let mut creators = creator_stmt
        .query_map(params![platform, trimmed], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(creator_stmt);
    // Include previously exported creators so removing the last member refreshes their file to zero.
    let term_dir = root.join(topic_folder(trimmed));
    let mut retired = std::collections::BTreeSet::from([root.join(legacy_topic_folder(trimmed)),
        root.join(folder_for_topic_key(&trimmed.to_lowercase()))]);
    let mut aliases = tx.prepare("SELECT alias FROM topic_export_alias WHERE term=?1")?;
    for alias in aliases.query_map([super::topic_key(trimmed)], |row| row.get::<_, String>(0))? {
        let alias = alias?;
        retired.insert(root.join(folder_for_topic_key(&alias.trim().to_lowercase())));
        retired.insert(root.join(legacy_topic_folder(&alias)));
    }
    drop(aliases);
    let mut seen = std::collections::BTreeSet::from([directory_identity(&term_dir)?]);
    let mut directories = vec![(term_dir, false)];
    for dir in retired {
        if dir.is_dir() && !dir.is_symlink() && seen.insert(directory_identity(&dir)?) {
            directories.push((dir, true));
        }
    }
    let mut obsolete = Vec::new();
    for (dir, legacy) in directories {
        if legacy {
            let platform_dir = dir.join(platform);
            let file = platform_dir.join("hashtags.json");
            if !platform_dir.is_symlink() && export_metadata(&file, trimmed, platform, "niche").is_some() {
                obsolete.push(file);
            }
        }
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            if !entry.file_type()?.is_dir() { continue; }
            let platform_dir = entry.path().join(platform);
            if platform_dir.is_symlink() { continue; }
            let file = platform_dir.join("hashtags.json");
            if let Some(meta) = export_metadata(&file, trimmed, platform, "creator")
                && let Some(id) = meta["creatorId"].as_str()
                && entry.file_name().to_str() == Some(&sanitize_creator_slug(id))
            {
                creators.push(id.to_owned());
                if legacy { obsolete.push(file); }
            }
        }
    }
    creators.sort();
    creators.dedup();
    for creator_id in creators {
        write_creator_hashtag_metrics(&tx, root, trimmed, &creator_id, platform)?;
    }
    for file in obsolete { fs::remove_file(file)?; }
    tx.execute("DELETE FROM pending_hashtag_export WHERE term=catalog_term(?1) AND platform=?2", params![trimmed,platform])?;
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_empty_playlist_refresh_requires_the_existing_owner() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("catalog.db");
        let mut db = super::super::connect(&path).unwrap();
        let save = |db: &mut Connection, at, channel: &str, entries| {
            let listing = json!({"id":"123","channel":channel,"name":"Tea",
                "url":format!("https://www.tiktok.com/@{channel}/playlist/Tea-123"),"entries":entries});
            save_listing(db, &path, at, serde_json::from_value(listing).unwrap())
        };
        save(&mut db, 1000, "author", json!([])).unwrap();
        save(&mut db, 1001, "author", json!([
            {"post":{"postId":"10"},"cursor":"0","saveAvailable":true}
        ])).unwrap();
        let error = save(&mut db, 1003, "other", json!([])).unwrap_err();
        assert!(error.to_string().contains("cannot confirm a change of creator"));
        let saved = all(&db).unwrap().pop().unwrap();
        assert_eq!(saved.channel, "author");
        assert_eq!(saved.url, "https://www.tiktok.com/@author/playlist/Tea-123");
        assert_eq!(saved.entries.len(), 1);
        assert_eq!(saved.entries[0].post_id, "10");
        // An intermediate timestamp is still fresh after the rejected update.
        save(&mut db, 1002, "author", json!([])).unwrap();
        assert!(members(&db, "123").unwrap().is_empty());
    }

    #[test]
    fn equal_time_playlist_replays_preserve_order_and_metadata() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("catalog.db");
        let mut db = super::super::connect(&path).unwrap();
        let original = json!({"id":"123","name":"Tea","channel":"author",
            "url":"https://www.tiktok.com/@author/playlist/Tea-123","entries":[
                {"post":{"postId":"10"},"cursor":"0","saveAvailable":true},
                {"post":{"postId":"20"},"cursor":"0","saveAvailable":false}]});
        let save = |db: &mut Connection, at, listing: &Value| {
            save_listing(db, &path, at, serde_json::from_value(listing.clone()).unwrap())
        };
        save(&mut db, 1000, &original).unwrap();
        save(&mut db, 1000, &original).unwrap();
        let mut reversed = original.clone();
        reversed["entries"].as_array_mut().unwrap().reverse();
        let mut cursor = original.clone();
        cursor["entries"][1]["cursor"] = json!("30");
        let mut offered = original.clone();
        offered["entries"][0]["saveAvailable"] = json!(false);
        let mut renamed = original.clone();
        renamed["name"] = json!("Coffee");
        for change in [&reversed, &cursor, &offered, &renamed] {
            assert!(save(&mut db, 1000, change).unwrap_err().to_string().contains("different playlist data"));
            save(&mut db, 1000, &original).unwrap();
        }
        save(&mut db, 1001, &reversed).unwrap();
        assert!(save(&mut db, 1000, &original).is_err());
        assert_eq!(members(&db, "123").unwrap()[0].post_id, "20");
    }

    #[test]
    fn youtube_url_parsing_supports_watch_shorts_and_short_links() {
        let watch = parse_youtube_url("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=12s").unwrap();
        assert_eq!(watch.post_id, "dQw4w9WgXcQ");
        assert!(!watch.is_short);
        assert_eq!(watch.url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");

        let short = parse_youtube_url("https://youtube.com/shorts/AbCdEf12345?feature=share").unwrap();
        assert_eq!(short.post_id, "AbCdEf12345");
        assert!(short.is_short);
        assert_eq!(short.url, "https://www.youtube.com/shorts/AbCdEf12345");

        let youtu_be = parse_youtube_url("https://youtu.be/9bZkp7q19f0?si=xyz").unwrap();
        assert_eq!(youtu_be.post_id, "9bZkp7q19f0");
        assert!(!youtu_be.is_short);

        assert!(parse_youtube_url("https://m.youtube.com/watch?v=dQw4w9WgXcQ").is_some());
        assert!(parse_youtube_url("https://www.tiktok.com/@creator/video/123456").is_none());
    }

    #[test]
    fn youtube_handles_preserve_identity_and_reject_display_names() {
        assert_eq!(sanitize_youtube_handle("@ASL_Teacher").as_deref(), Some("asl_teacher"));
        assert_eq!(sanitize_youtube_handle("Sign Language 101").as_deref(), None);
        assert_eq!(sanitize_youtube_handle("   "), None);
    }
}
