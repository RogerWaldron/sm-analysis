mod cookies;
mod library;
mod legacy_prune;
mod media;
mod playlist;
mod topic_migration;
mod transfer;
mod window_post;

use window_post::WindowPost;

use anyhow::{Context, Result, bail, ensure};
use clap::{Args, Subcommand, ValueEnum};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::{Path, PathBuf},
    time::Duration,
};

const CREATOR_DB_APP_ID: i64 = 1397576780;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
pub(super) enum Platform {
    #[default]
    Tiktok,
    Youtube,
}

impl Platform {
    pub(super) fn as_str(self) -> &'static str {
        match self {
            Self::Tiktok => "tiktok",
            Self::Youtube => "youtube",
        }
    }

    pub(super) fn parse_db(raw: &str) -> Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "tiktok" => Ok(Self::Tiktok),
            "youtube" | "yt" => Ok(Self::Youtube),
            other => bail!("unknown platform in database: '{other}'"),
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum SessionMode {
    #[default]
    Anonymous,
    Authenticated,
}

impl SessionMode {
    pub(super) fn as_str(self) -> &'static str {
        match self {
            Self::Anonymous => "anonymous",
            Self::Authenticated => "authenticated",
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize, Serialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
pub(super) enum OutreachStatus {
    #[default]
    Prospect,
    Contacted,
    Negotiating,
    Active,
    Passed,
}

impl OutreachStatus {
    pub(super) fn as_str(self) -> &'static str {
        match self {
            Self::Prospect => "prospect",
            Self::Contacted => "contacted",
            Self::Negotiating => "negotiating",
            Self::Active => "active",
            Self::Passed => "passed",
        }
    }

    pub(super) fn parse_db(raw: &str) -> Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "prospect" => Ok(Self::Prospect),
            "contacted" => Ok(Self::Contacted),
            "negotiating" => Ok(Self::Negotiating),
            "active" => Ok(Self::Active),
            "passed" => Ok(Self::Passed),
            other => bail!("unknown outreach status in database: '{other}'"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, ValueEnum)]
#[value(rename_all = "lowercase")]
pub(super) enum AdOverrideArg {
    #[value(alias = "clear", alias = "none")]
    Auto,
    #[value(alias = "true", alias = "1")]
    Ad,
    #[value(alias = "false", alias = "0")]
    Organic,
}

impl AdOverrideArg {
    fn to_db_value(self) -> Option<i64> {
        match self {
            Self::Auto => None,
            Self::Ad => Some(1),
            Self::Organic => Some(0),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, ValueEnum)]
#[value(rename_all = "lowercase")]
pub(super) enum TopicStateArg {
    #[value(alias = "clear", alias = "none")]
    Active,
    Saved,
    Archived,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize, ValueEnum)]
#[serde(rename_all = "snake_case")]
#[value(rename_all = "snake_case")]
pub(super) enum RankingWindowArg {
    Tiktok,
    YoutubeShorts,
    YoutubeLong,
}

impl RankingWindowArg {
    pub(super) fn as_str(self) -> &'static str {
        match self {
            Self::Tiktok => "tiktok",
            Self::YoutubeShorts => "youtube_shorts",
            Self::YoutubeLong => "youtube_long",
        }
    }

    pub(super) fn platform(self) -> Platform {
        match self {
            Self::Tiktok => Platform::Tiktok,
            Self::YoutubeShorts | Self::YoutubeLong => Platform::Youtube,
        }
    }

    pub(super) fn parse_db(raw: &str) -> Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "tiktok" => Ok(Self::Tiktok),
            "youtube_shorts" => Ok(Self::YoutubeShorts),
            "youtube_long" => Ok(Self::YoutubeLong),
            other => bail!("unknown ranking window in database: '{other}'"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
#[value(rename_all = "lowercase")]
pub(super) enum OpportunityCategoryArg {
    Frustration,
    Request,
    Mention,
}

impl OpportunityCategoryArg {
    pub(super) fn as_str(self) -> &'static str {
        match self {
            Self::Frustration => "frustration",
            Self::Request => "request",
            Self::Mention => "mention",
        }
    }

    pub(super) fn parse_db(raw: &str) -> Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "frustration" => Ok(Self::Frustration),
            "request" | "requests" => Ok(Self::Request),
            "mention" | "mentions" => Ok(Self::Mention),
            other => bail!("unknown opportunity category in database: '{other}'"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum MediaBucket {
    Auto,
    Ad,
    Content,
}

impl MediaBucket {
    fn from_flags(ad: bool, content: bool) -> Self {
        match (ad, content) {
            (true, false) => Self::Ad,
            (false, true) => Self::Content,
            _ => Self::Auto,
        }
    }

    fn as_ad_override(self) -> Option<bool> {
        match self {
            Self::Auto => None,
            Self::Ad => Some(true),
            Self::Content => Some(false),
        }
    }
}

#[derive(clap::Parser)]
pub struct CatalogArgs {
    /// Defaults to the SM Analysis creator catalog in the current user's Application Support.
    #[arg(long, global = true)]
    database: Option<PathBuf>,
    #[command(subcommand)]
    command: CatalogCommand,
}

#[derive(Subcommand)]
enum CatalogCommand {
    /// Import a public TikTok creator playlist in its current order, fetching metadata only.
    ImportPlaylist {
        url: String,
        /// Report the stored playlist ID and any index or hashtag export warnings as JSON.
        #[arg(long)]
        report: bool,
    },
    /// Download one selected post from an imported TikTok playlist.
    Download {
        playlist_id: String,
        post_id: String,
        /// Report a saved movie and any offline index warning as JSON.
        #[arg(long)]
        report: bool,
    },
    /// Download a TikTok or YouTube video directly from its post URL.
    DownloadUrl {
        /// TikTok or YouTube post URL (e.g. https://www.tiktok.com/@creator/video/123 or https://www.youtube.com/shorts/abc).
        url: String,
        /// TikTok session cookie string (required for TikTok, optional for YouTube).
        #[arg(long, conflicts_with = "cookie_file")]
        cookie: Option<String>,
        /// Path to a file containing a session cookie string / cookies.txt.
        #[arg(long, conflicts_with = "cookie")]
        cookie_file: Option<PathBuf>,
        /// Name of the authenticated research profile used for a first observation.
        #[arg(long)]
        session_label: Option<String>,
        /// Return the saved path and any export warning as JSON.
        #[arg(long)]
        report: bool,
        /// Optional creator handle override (used for YouTube URLs that omit the handle).
        #[arg(long)]
        handle: Option<String>,
        /// Search term / topic folder name (creates <search_term>/<creator>/<platform>/{Content,Ads}).
        #[arg(long)]
        topic: Option<String>,
        /// Save into <search_term>/<creator>/<platform>/Ads instead of auto-detecting.
        #[arg(long, conflicts_with = "content")]
        ad: bool,
        /// Save into <search_term>/<creator>/<platform>/Content instead of auto-detecting.
        #[arg(long, conflicts_with = "ad")]
        content: bool,
    },
    /// Use an existing folder for local source movies and downloads.
    MediaFolder { folder: PathBuf },
    /// Migrate existing saved media into <search_term>/<creator>/<platform>/{Content,Ads} and refresh hashtags.json files.
    OrganizeMedia,
    /// Regenerate a topic's hashtag exports without modifying its rankings.
    ExportHashtags { term: String, #[arg(long, value_enum)] platform: Platform },
    /// Follow a creator account on a platform before its first check.
    Track {
        handle: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        /// Optional creator ID to group accounts across platforms.
        #[arg(long)]
        creator: Option<String>,
        /// Optional creator display name.
        #[arg(long)]
        name: Option<String>,
    },
    /// Start, update, or stop tracking a creator for organic content and/or ads.
    SetTracking {
        /// Account to look up, or supply --creator-id for an existing profile.
        handle: Option<String>,
        #[arg(long, conflicts_with = "handle", required_unless_present = "handle")]
        creator_id: Option<String>,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        #[arg(long, action = clap::ArgAction::Set, required_unless_present = "ads")]
        content: Option<bool>,
        #[arg(long, action = clap::ArgAction::Set)]
        ads: Option<bool>,
    },
    /// Record a creator's follower/subscriber count for Views-to-Followers breakout scoring.
    SetFollowers {
        handle: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        #[arg(long)]
        followers: i64,
    },
    /// Record a completed manual check of a creator's account now.
    MarkChecked {
        handle: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
    },
    /// Import a timestamped creator or playlist check from JSON.
    RecordCheck {
        file: PathBuf,
        /// Return publication warnings separately after the observation commits.
        #[arg(long)]
        report: bool,
    },
    /// Import a batch of timestamped checks from a JSON array in a single SQLite transaction.
    RecordChecks {
        file: PathBuf,
        /// Exclude automatic measurements for a favorite dropped from every tracked window.
        #[arg(long)]
        skip_dropped_favorites: bool,
        /// Save only while the post topic is still saved at this revision.
        #[arg(long)]
        saved_topic_revision: Option<String>,
        /// Require the submitted topic and its revision for every observation, including empty collections.
        #[arg(long, num_args = 2, value_names = ["TERM", "REVISION"], conflicts_with = "saved_topic_revision", allow_hyphen_values = true)]
        refresh_topic: Option<Vec<String>>,
    },
    /// Update follower/subscriber counts for multiple creators in one transaction.
    SetFollowersBatch { file: PathBuf },
    /// Override automatic ad/organic classification for a single post (auto, ad, or organic).
    SetAdOverride {
        post_id: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        #[arg(long, value_enum)]
        state: AdOverrideArg,
    },
    /// Mark or unmark a video as favorite (protects it from Top-100 window pruning).
    SetFavorite {
        post_id: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        #[arg(long, action = clap::ArgAction::Set)]
        favorite: bool,
        /// Return a JSON disposition, including when the post no longer exists.
        #[arg(long)]
        report: bool,
    },
    /// Atomically sync a ranked Top-100 window (tiktok, youtube_shorts, or youtube_long):
    /// records ranks & stats for 1..100, freezes dropped favorites unless back in Top 50,
    /// and prunes non-favorited videos that dropped out of Top 100.
    SyncWindow { file: PathBuf },
    /// Persist a topic's workspace state in SQLite (active, saved, or archived).
    SetTopicState {
        term: String,
        #[arg(long, value_enum)]
        state: TopicStateArg,
    },
    /// Add a custom opportunity trigger phrase for a niche/topic.
    AddOpportunityKeyword {
        term: String,
        #[arg(long, value_enum)]
        category: OpportunityCategoryArg,
        #[arg(long)]
        phrase: String,
    },
    /// Remove a custom opportunity trigger phrase for a niche/topic.
    RemoveOpportunityKeyword {
        term: String,
        #[arg(long, value_enum)]
        category: OpportunityCategoryArg,
        #[arg(long)]
        phrase: String,
    },
    /// Apply a keyword edit from JSON, preserving the exact Unicode spelling.
    EditOpportunityKeyword { file: PathBuf },
    /// Save scraped niche search suggestions and top creators into the catalog.
    NicheSave { file: PathBuf },
    /// Import saved and archived topics, preserving newer SQLite edits.
    ImportTopicStates { file: PathBuf },
    /// Assign a confirmed YouTube handle to a previously unresolved post.
    ResolveYoutubeOwner { post_id: String, handle: String },
    /// Link a saved movie to its catalog card.
    AttachMovie {
        post_id: String,
        file: PathBuf,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
    },
    /// Show tracked creators, current video cards, playlists and per-platform outlier topics as JSON.
    Library,
    /// Show the sequence of original counts for one post as JSON.
    History {
        post_id: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
    },
    /// Link an additional platform handle to an existing creator.
    LinkAccount {
        creator_id: String,
        handle: String,
        #[arg(long, value_enum)]
        platform: Platform,
    },
    /// Update a creator's UGC outreach CRM status and notes.
    SetOutreach(OutreachUpdate),
    /// Apply an outreach update from a UTF-8 JSON file.
    EditOutreach { file: PathBuf },
    /// Save marketing metadata (brand, format, hook, CTA, deconstruction JSON) for a video or ad.
    TagVideo {
        post_id: String,
        #[arg(long, value_enum, default_value_t = Platform::Tiktok)]
        platform: Platform,
        #[arg(long)]
        brand: Option<String>,
        #[arg(long)]
        format: Option<String>,
        #[arg(long)]
        creative_style: Option<String>,
        /// Override YouTube classification. An empty value restores observed classification.
        #[arg(long, conflicts_with = "format")]
        platform_format: Option<String>,
        #[arg(long)]
        hook: Option<String>,
        #[arg(long)]
        cta: Option<String>,
        #[arg(long)]
        deconstruction_file: Option<PathBuf>,
        /// Save analysis only if this movie is still the playable attachment.
        #[arg(long, requires = "deconstruction_file")]
        expected_movie: Option<PathBuf>,
        /// Revision of the movie used to generate this analysis, as returned by library.
        #[arg(long, requires = "expected_movie")]
        expected_movie_identity: Option<String>,
    },
    /// Save scraped comments for a video or ad into SQLite for VoC analysis.
    SaveComments { file: PathBuf },
    /// Permanently delete a search term / topic from SQLite and remove its saved local media.
    DeleteTopic { term: String },
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Check {
    #[serde(default)]
    platform: Platform,
    #[serde(alias = "channel")]
    creator: String,
    checked_at: i64,
    playlist_url: Option<String>,
    #[serde(default)]
    single_post: bool,
    status: Status,
    reason: Option<String>,
    source: String,
    #[serde(default)]
    session_mode: SessionMode,
    #[serde(default)]
    session_label: Option<String>,
    #[serde(default)]
    videos: Vec<Observation>,
}

#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Status {
    Complete,
    Partial,
    Failed,
}

impl Status {
    fn text(&self) -> &'static str {
        match self {
            Self::Complete => "complete",
            Self::Partial => "partial",
            Self::Failed => "failed",
        }
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Observation {
    post_id: String,
    published_at: Option<i64>,
    title: Option<String>,
    topic: Option<String>,
    #[serde(default)]
    creative_format: Option<String>,
    // Confidence can be refined on replay without changing the measurement digest.
    #[serde(default, skip_serializing)]
    format_confirmed: bool,
    thumbnail_path: Option<PathBuf>,
    thumbnail_url: Option<String>,
    movie_path: Option<PathBuf>,
    hashtags: Option<Vec<String>>,
    likes: Option<i64>,
    comments: Option<i64>,
    shares: Option<i64>,
    views: Option<i64>,
}

fn handle(raw: &str) -> Result<String> {
    let name = raw.trim().trim_start_matches('@').to_ascii_lowercase();
    ensure!(
        !name.is_empty()
            && name
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'.' | b'-')),
        "expected a creator handle"
    );
    Ok(name)
}

fn available_creator_id(db: &Connection, handle: &str) -> Result<String> {
    let base = playlist::sanitize_creator_slug(handle);
    let mut candidate = base.clone();
    let mut suffix = 1_u64;
    let mut used = db.prepare("SELECT 1 FROM creator WHERE id=?1")?;
    while used.exists([&candidate])? {
        suffix += 1;
        candidate = format!("{base}-{suffix}");
    }
    Ok(candidate)
}

#[derive(Clone, Copy)]
enum TrackingOnEnsure {
    Preserve,
    Track,
    TrackNew,
}

fn ensure_creator_account(
    tx: &Connection,
    platform: Platform,
    raw_handle: &str,
    creator_id: Option<&str>,
    display_name: Option<&str>,
    tracking: TrackingOnEnsure,
) -> Result<(String, String)> {
    let h = handle(raw_handle)?;
    let existing: Option<String> = tx
        .query_row(
            "SELECT creator_id FROM creator_account WHERE platform=?1 AND handle=?2",
            params![platform.as_str(), &h],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(cid) = existing {
        if matches!(tracking, TrackingOnEnsure::Track) {
            tx.execute(
                "UPDATE creator SET tracked = 1, track_content = CASE WHEN tracked = 0 THEN 1 ELSE track_content END, track_ads = CASE WHEN tracked = 0 THEN 1 ELSE track_ads END WHERE id = ?1",
                [&cid],
            )?;
        }
        return Ok((cid, h));
    }
    let cid = match creator_id.map(str::trim).filter(|s| !s.is_empty()) {
        Some(custom) => playlist::sanitize_creator_slug(custom),
        None => available_creator_id(tx, &h)?,
    };
    let label = display_name
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .unwrap_or_else(|| format!("@{h}"));
    let flag = !matches!(tracking, TrackingOnEnsure::Preserve);
    tx.execute(
        "INSERT OR IGNORE INTO creator(id, display_name, tracked, track_content, track_ads) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![&cid, &label, flag, flag, flag],
    )?;
    if matches!(tracking, TrackingOnEnsure::Track) {
        tx.execute(
            "UPDATE creator SET tracked = 1, track_content = CASE WHEN tracked = 0 THEN 1 ELSE track_content END, track_ads = CASE WHEN tracked = 0 THEN 1 ELSE track_ads END WHERE id = ?1",
            [&cid],
        )?;
    }
    tx.execute(
        "INSERT OR IGNORE INTO creator_account(platform, handle, creator_id) VALUES (?1, ?2, ?3)",
        params![platform.as_str(), &h, &cid],
    )?;
    Ok((cid, h))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct NicheSaveInput {
    #[serde(default)]
    platform: Platform,
    query: String,
    #[serde(default)]
    session_mode: SessionMode,
    #[serde(default)]
    session_label: Option<String>,
    #[serde(default)]
    suggestions: Option<Vec<String>>,
    #[serde(default, alias = "users")]
    creators: Option<Vec<NicheCreatorInput>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct NicheCreatorInput {
    handle: String,
    display_name: Option<String>,
    followers: Option<String>,
    bio: Option<String>,
}

fn save_niche(db: &mut Connection, file: &Path) -> Result<()> {
    let file = fs::canonicalize(file).context("opening niche scrape file")?;
    let input: NicheSaveInput = crate::read(&file)?;
    let query = topic_key(&input.query);
    ensure!(!query.is_empty(), "niche query cannot be blank");
    let platform = input.platform.as_str();
    let session_mode = input.session_mode.as_str();
    let session_label = normalize_session_label_key(input.session_mode, input.session_label.as_deref());
    let session_key = session_identity(session_mode, Some(&session_label));
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let now: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    if let Some(suggestions) = input.suggestions {
        tx.execute(
            "DELETE FROM niche_suggestion WHERE platform=?1 AND query=?2 AND session_mode=?3 AND session_key=?4",
            params![platform, &query, session_mode, &session_key],
        )?;
        let mut seen = std::collections::HashSet::new();
        let mut position: i64 = 0;
        for raw in suggestions {
            let text = raw.trim();
            if text.is_empty() || !seen.insert(text.to_lowercase()) {
                continue;
            }
            tx.execute(
                "INSERT INTO niche_suggestion(platform,query,session_mode,session_label,suggestion,position,scraped_at,session_key) VALUES (?,?,?,?,?,?,?,?)",
                params![platform, &query, session_mode, &session_label, text, position, now, &session_key],
            )?;
            position += 1;
        }
    }
    if let Some(creators) = input.creators {
        tx.execute(
            "DELETE FROM niche_creator WHERE platform=?1 AND query=?2 AND session_mode=?3 AND session_key=?4",
            params![platform, &query, session_mode, &session_key],
        )?;
        let mut seen = std::collections::HashSet::new();
        let mut position: i64 = 0;
        for u in creators {
            let Ok(h) = handle(&u.handle) else {
                continue;
            };
            if !seen.insert(h.clone()) {
                continue;
            }
            tx.execute(
                "INSERT INTO niche_creator(platform,query,session_mode,session_label,handle,display_name,followers,bio,position,scraped_at,session_key) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                params![platform, &query, session_mode, &session_label, &h, u.display_name, u.followers, u.bio, position, now, &session_key],
            )?;
            position += 1;
            if position >= 10 {
                break;
            }
        }
    }
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export VALUES (?1,?2)", params![query,platform])?;
    tx.commit()?;
    publish_when_connected(db)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SaveCommentsInput {
    #[serde(default)]
    platform: Platform,
    post_id: String,
    comments: Vec<CommentInput>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CommentInput {
    comment_id: Option<String>,
    author: Option<String>,
    text: String,
    likes: Option<i64>,
}

fn is_internal_comment_key(raw: &str) -> bool {
    let text = raw.trim();
    if text.is_empty() {
        return true;
    }
    let lower = text.to_ascii_lowercase();
    const PREFIXES: &[&str] = &[
        "pc_web_",
        "web_explorepage_",
        "webapp_",
        "tiktok_web_",
        "tt_web_",
        "explorepage_",
    ];
    if PREFIXES.iter().any(|p| lower.starts_with(p)) {
        return true;
    }
    if text.chars().any(char::is_whitespace) || text.starts_with('@') || text.starts_with('#') {
        return false;
    }
    let is_ascii_ident = text
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'));
    if !is_ascii_ident {
        return false;
    }
    if text.contains('_') {
        return true;
    }
    text.split('.').filter(|s| !s.is_empty()).count() >= 3
}

/// Older CLI clients supplied a subset of the fields written by the macOS editor.
fn read_deconstruction(path: &Path) -> Result<serde_json::Value> {
    let mut value: serde_json::Value = crate::read(path)?;
    let fields = value.as_object_mut().context("deconstruction must be an object")?;
    // Only the checked movie precondition can attest the revision for this import.
    fields.remove("sourceMovieIdentity");
    let strings = ["hookType", "hookSummary", "creativeFormat", "marketingAngle", "appRevealTiming", "cta", "transcriptExcerpt"];
    ensure!(strings.iter().any(|key| fields.contains_key(*key)) || fields.contains_key("onScreenHookText"),
        "deconstruction contains no analysis fields");
    for key in strings {
        ensure!(fields.entry(key).or_insert_with(|| serde_json::json!("")).is_string(), "{key} must be text");
    }
    let lines = fields.entry("onScreenHookText").or_insert_with(|| serde_json::json!([]));
    ensure!(lines.as_array().is_some_and(|items| items.iter().all(serde_json::Value::is_string)),
        "onScreenHookText must contain strings");
    ensure!(fields.entry("generatedByModel").or_insert_with(|| serde_json::json!(false)).is_boolean(),
        "generatedByModel must be boolean");
    Ok(value)
}

// Earlier app versions also wrote the movie's three labels into the post columns.
// Keep those columns intact, but only an explicit tag edit can confirm an identical
// historical label independently of its movie. New analyses always carry the map.
fn legacy_tag_copies(analysis: &serde_json::Value) -> serde_json::Map<String, serde_json::Value> {
    if let Some(copies) = analysis["legacyTagCopies"].as_object() {
        return copies.clone();
    }
    let mut copies = serde_json::Map::new();
    let legacy_app_payload = analysis["generatedByModel"].is_boolean() && analysis["onScreenHookText"].is_array();
    if analysis["sourceMoviePath"].is_string() || legacy_app_payload {
        for key in ["hookType", "creativeFormat", "cta"] {
            if let Some(text) = analysis[key].as_str().map(str::trim).filter(|s| !s.is_empty()) {
                copies.insert(key.to_owned(), text.into());
            }
        }
    }
    copies
}

fn analysis_for_tag_update(
    previous: Option<String>, submitted: Option<&serde_json::Value>, edits: &[(&str, bool)],
) -> Option<String> {
    let prior = previous.as_deref().and_then(|raw| serde_json::from_str::<serde_json::Value>(raw).ok());
    let mut copies = prior.as_ref().map(legacy_tag_copies).unwrap_or_default();
    let mut confirmed = false;
    for &(key, edited) in edits {
        if edited && copies.remove(key).is_some() { confirmed = true; }
    }
    if submitted.is_none() && !confirmed { return None; }
    let mut analysis = submitted.cloned().or(prior)?;
    analysis["legacyTagCopies"] = serde_json::Value::Object(copies);
    Some(analysis.to_string())
}

fn anonymous_comment_id(db: &Connection, platform: &str, post: &str, author: Option<&str>, text: &str) -> Result<String> {
    let author = author.unwrap_or("");
    let old_hash = Sha256::digest(format!("{author}:{text}"));
    let old_id = &format!("{old_hash:x}")[..16];
    let has_original: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM video_comment WHERE platform=?1 AND post=?2
         AND comment_id=?3 AND COALESCE(author,'')=?4 AND text=?5)",
        params![platform, post, old_id, author, text], |row| row.get(0),
    )?;
    if has_original {
        return Ok(old_id.to_owned());
    }
    let digest = Sha256::digest(serde_json::to_vec(&(author, text))?);
    Ok(format!("anon:{digest:x}"))
}

fn save_comments(db: &mut Connection, file: &Path) -> Result<usize> {
    let file = fs::canonicalize(file).context("opening comments file")?;
    let input: SaveCommentsInput = crate::read(&file)?;
    let platform = input.platform.as_str();
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let exists: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM video WHERE platform=?1 AND post=?2)",
        params![platform, &input.post_id],
        |r| r.get(0),
    )?;
    ensure!(exists, "unknown post {} on {platform}", input.post_id);
    let now: i64 = tx.query_row("SELECT unixepoch()", [], |r| r.get(0))?;
    let mut saved = 0usize;
    for item in input.comments {
        let text = item.text.trim();
        if text.is_empty() || is_internal_comment_key(text) {
            continue;
        }
        let cid = match item.comment_id.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(id) => id.to_owned(),
            None => anonymous_comment_id(&tx, platform, &input.post_id, item.author.as_deref(), text)?,
        };
        let likes = item.likes.filter(|&n| n >= 0);
        tx.execute(
            "INSERT INTO video_comment(platform,post,comment_id,author,text,likes,scraped_at) VALUES (?1,?2,?3,?4,?5,?6,?7)
             ON CONFLICT(platform,post,comment_id) DO UPDATE SET author=COALESCE(excluded.author,author), text=excluded.text, likes=COALESCE(excluded.likes,likes), scraped_at=excluded.scraped_at",
            params![platform, &input.post_id, cid, item.author, text, likes, now],
        )?;
        saved += 1;
    }
    tx.commit()?;
    Ok(saved)
}

fn delete_topic(db: &mut Connection, raw_term: &str) -> Result<usize> {
    let term = topic_key(raw_term);
    ensure!(!term.is_empty(), "topic term cannot be blank");
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;

    tx.execute("INSERT INTO legacy_topic_import_exclusion(term_digest,revision) VALUES (?1,hex(randomblob(16)))
        ON CONFLICT(term_digest) DO UPDATE SET revision=excluded.revision",
        [Sha256::digest(term.as_bytes()).as_slice()])?;

    let posts: Vec<(String, String)> = {
        let mut stmt = tx.prepare(
            "SELECT platform,post FROM observation WHERE catalog_term(topic)=?1
             UNION SELECT platform,post FROM window_membership WHERE term=?1",
        )?;
        stmt.query_map([&term], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?
    };
    let mut changed = BTreeMap::<&str, Vec<String>>::new();
    for (platform, post) in &posts {
        changed.entry(platform).or_default().push(post.clone());
    }
    // A topic can also have exports from a metadata-only search.
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export
        SELECT ?1,platform FROM niche_suggestion WHERE catalog_term(query)=?1
        UNION SELECT ?1,platform FROM niche_creator WHERE catalog_term(query)=?1
        UNION SELECT ?1,platform FROM window_membership WHERE term=?1
        UNION SELECT ?1,platform FROM observation WHERE catalog_term(topic)=?1", [&term])?;
    for (platform, ids) in &changed { queue_post_exports(&tx, platform, ids)?; }
    let selected_root = playlist::selected_root(&tx)?;
    media::remember_discoveries(&tx, &selected_root, &posts.iter().cloned().collect())?;
    // A completed ranking can already have removed the organizer's live post.
    let pending_copies = tx.prepare("SELECT DISTINCT platform,post FROM pending_movie_publication
        WHERE source_identity IS NOT NULL AND (organizer_term=?1 OR organizer_term IS NULL)")?
        .query_map([&term], |r| Ok((r.get::<_,String>(0)?, r.get::<_,String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (platform, post) in pending_copies {
        media::retire_organizer_copies(&tx, &platform, &post, &term, false)?;
    }
    tx.execute("DELETE FROM pruned_legacy_sample WHERE term=?1", [&term])?;
    let mut removed_posts = 0;

    tx.execute(
        "DELETE FROM niche_suggestion WHERE catalog_term(query) = ?1",
        [&term],
    )?;
    tx.execute(
        "DELETE FROM niche_creator WHERE catalog_term(query) = ?1",
        [&term],
    )?;
    tx.execute(
        "DELETE FROM topic_state WHERE catalog_term(term) = ?1",
        [&term],
    )?;
    tx.execute(
        "DELETE FROM opportunity_keyword WHERE catalog_term(term) = ?1",
        [&term],
    )?;
    tx.execute(
        "DELETE FROM window_membership WHERE catalog_term(term) = ?1",
        [&term],
    )?;
    tx.execute("DELETE FROM unverifiable_window_entry WHERE term=?1", [&term])?;
    tx.execute("DELETE FROM window_recovery WHERE term=?1", [&term])?;
    tx.execute("DELETE FROM favorite_drop WHERE term = ?1", [&term])?;
    tx.execute("DELETE FROM window_removal WHERE term = ?1", [&term])?;
    tx.execute("DELETE FROM window_sync_time WHERE term = ?1", [&term])?;
    tx.execute("DELETE FROM completed_ranking WHERE term=?1", [&term])?;
    tx.execute("DELETE FROM legacy_ranking_cutoff WHERE term=?1", [&term])?;
    tx.execute(
        "DELETE FROM rank_snapshot WHERE catalog_term(term) = ?1",
        [&term],
    )?;

    for (platform, post) in &posts {
        let key = params![platform, post];
        let other_observations: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM observation WHERE platform=?1 AND post=?2 AND catalog_term(topic)!=?3 AND check_id NOT IN (SELECT check_id FROM superseded_window_check))",
            params![platform, post, term], |r| r.get(0))?;
        let shared: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM playlist_entry WHERE platform=?1 AND post=?2)
                 OR EXISTS(SELECT 1 FROM window_membership WHERE platform=?1 AND post=?2)
                 OR EXISTS(SELECT 1 FROM rank_snapshot WHERE platform=?1 AND post=?2)",
            key,
            |r| r.get(0),
        )?;
        media::retire_organizer_copies(&tx, platform, post, &term, !shared && !other_observations)?;
        if shared && !other_observations {
            // A playlist or another window still displays this observation.
            tx.execute("UPDATE observation SET topic=NULL WHERE platform=?1 AND post=?2 AND catalog_term(topic)=?3",
                params![platform, post, term])?;
            continue;
        }
        if !shared && !other_observations {
            tx.execute("INSERT OR REPLACE INTO pending_media_cleanup(root,path,recording,identity)
                SELECT root,path,?1||':'||?2,identity FROM managed_media_file
                WHERE platform=?1 AND post=?2 AND (path IN (
                    SELECT catalog_media_path(movie) FROM active_observation WHERE platform=?1 AND post=?2
                    UNION SELECT catalog_media_path(thumbnail) FROM active_observation WHERE platform=?1 AND post=?2
                    UNION SELECT catalog_media_path(attached_movie) FROM video WHERE platform=?1 AND post=?2) OR (discovered AND discovery_active))",
                key)?;
            tx.execute("DELETE FROM hashtag WHERE platform=?1 AND post=?2", key)?;
            tx.execute("DELETE FROM observation WHERE platform=?1 AND post=?2", key)?;
            tx.execute(
                "DELETE FROM video_comment WHERE platform=?1 AND post=?2",
                key,
            )?;
            tx.execute("INSERT OR IGNORE INTO disk_import_exclusion VALUES (?1,?2)", key)?;
            removed_posts += tx.execute("DELETE FROM video WHERE platform=?1 AND post=?2", key)?;
            continue;
        }
        // Preserve a movie supplied only by a retiring observation on a surviving post.
        tx.execute("UPDATE video SET attached_movie=(SELECT movie FROM observed_video WHERE
                platform=?1 AND post=?2 AND movie IS NOT NULL ORDER BY checked DESC,check_id DESC LIMIT 1)
                WHERE platform=?1 AND post=?2 AND attached_movie IS NULL AND NOT EXISTS
                (SELECT 1 FROM active_observation WHERE platform=?1 AND post=?2 AND catalog_term(topic)!=?3 AND movie IS NOT NULL)",
                params![platform,post,term])?;
        // Legacy retries can link a surviving favorite's rank to the original check.
        tx.execute("UPDATE observation SET topic=NULL WHERE platform=?1 AND post=?2 AND catalog_term(topic)=?3
                AND check_id IN (SELECT check_id FROM rank_snapshot WHERE platform=?1 AND post=?2 AND check_id IS NOT NULL)",
                params![platform,post,term])?;
        tx.execute("DELETE FROM hashtag WHERE platform=?1 AND post=?2 AND check_id IN
            (SELECT check_id FROM observation WHERE platform=?1 AND post=?2 AND catalog_term(topic)=?3)",
            params![platform, post, term])?;
        tx.execute(
            "DELETE FROM observation WHERE platform=?1 AND post=?2 AND catalog_term(topic)=?3",
            params![platform, post, term],
        )?;
    }

    tx.execute(
        "DELETE FROM account_check WHERE scope LIKE 'post:%' AND NOT EXISTS (SELECT 1 FROM observation o WHERE o.check_id = account_check.id)",
        [],
    )?;
    tx.execute(
        "DELETE FROM creator_account WHERE creator_id IN (SELECT id FROM creator WHERE tracked = 0)
         AND NOT EXISTS (SELECT 1 FROM video v WHERE v.platform = creator_account.platform AND v.handle = creator_account.handle)
         AND NOT EXISTS (SELECT 1 FROM account_check c WHERE c.platform = creator_account.platform AND c.handle = creator_account.handle)
         AND NOT EXISTS (SELECT 1 FROM playlist p WHERE p.platform = creator_account.platform AND p.handle = creator_account.handle)",
        [],
    )?;
    tx.execute(
        "DELETE FROM creator WHERE tracked = 0 AND NOT EXISTS (SELECT 1 FROM creator_account a WHERE a.creator_id = creator.id)",
        [],
    )?;
    for (platform, ids) in &changed { queue_post_exports(&tx, platform, ids)?; }
    tx.commit()?;
    Ok(removed_posts)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SyncWindowInput {
    term: String,
    window: RankingWindowArg,
    topic_revision: Option<String>,
    scraped_at: i64,
    source: String,
    #[serde(default)]
    session_mode: SessionMode,
    #[serde(default)]
    session_label: Option<String>,
    #[serde(default = "default_true")]
    prune: bool,
    // A caller may attest that a shorter source was exhausted. Legacy input needs all 100 ranks.
    complete: Option<bool>,
    entries: Vec<SyncWindowEntry>,
}

fn default_true() -> bool {
    true
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SyncWindowEntry {
    #[serde(default)]
    format_confirmed: bool,
    rank: i64,
    creator: String,
    video: Observation,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct SyncWindowReport {
    saved: usize,
    skipped_frozen_favorites: usize,
    pruned_count: usize,
    dropped_favorites: usize,
    top50_count: usize,
    top100_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    export_error: Option<String>,
    errors: Vec<String>,
}

const TOP_VISIBLE_RANK: i64 = 50;
const TOP_TRACKED_RANK: i64 = 100;

#[derive(Args, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct OutreachUpdate {
    #[serde(rename = "creatorID")]
    creator_id: String,
    #[arg(long, value_enum, required_unless_present = "notes")]
    status: Option<OutreachStatus>,
    #[arg(long, conflicts_with = "notes_if_empty")]
    notes: Option<String>,
    #[arg(long)]
    notes_if_empty: Option<String>,
}

impl OutreachUpdate {
    fn apply(&self, db: &Connection) -> Result<()> {
        ensure!(self.status.is_some() || self.notes.is_some(), "expected outreach status or notes");
        ensure!(self.notes.is_none() || self.notes_if_empty.is_none(), "conflicting note edits");
        let updated = db.execute(
            "UPDATE creator SET outreach_status=COALESCE(?1, outreach_status),
                outreach_notes=CASE WHEN ?2 IS NOT NULL THEN NULLIF(?2,'')
                    WHEN ?3 IS NOT NULL AND catalog_blank_note(outreach_notes) THEN NULLIF(?3,'')
                    ELSE outreach_notes END WHERE id=?4",
            params![self.status.map(OutreachStatus::as_str), self.notes.as_deref().map(str::trim),
                self.notes_if_empty.as_deref().map(str::trim), self.creator_id],
        )?;
        ensure!(updated == 1, "unknown creator ID: {}", self.creator_id);
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum KeywordAction { Add, Remove }

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct KeywordEdit {
    action: KeywordAction,
    term: String,
    category: OpportunityCategoryArg,
    phrase: String,
}

impl KeywordEdit {
    fn apply(&self, db: &Connection) -> Result<()> {
        use unicode_segmentation::UnicodeSegmentation;
        let term = topic_key(&self.term);
        ensure!(!term.is_empty(), "topic term cannot be blank");
        let phrase = self.phrase.trim();
        let sql = match self.action {
            KeywordAction::Add => {
                ensure!(phrase.graphemes(true).nth(1).is_some(), "opportunity phrase must be at least 2 characters");
                "INSERT INTO opportunity_keyword(term, category, phrase, created_at) VALUES (?1, ?2, ?3, unixepoch())
                 ON CONFLICT(term, category, phrase) DO UPDATE SET created_at=excluded.created_at"
            }
            KeywordAction::Remove => "DELETE FROM opportunity_keyword WHERE term=?1 AND category=?2 AND phrase=?3",
        };
        db.execute(sql, params![term, self.category.as_str(), phrase.to_lowercase()])?;
        Ok(())
    }
}

fn topic_key(raw: &str) -> String {
    let lower = raw.trim().to_lowercase();
    icu_normalizer::ComposingNormalizerBorrowed::new_nfc().normalize(&lower).into_owned()
}

fn session_identity(mode: &str, label: Option<&str>) -> String {
    if mode == "anonymous" {
        return String::new();
    }
    let label = label.map(str::trim).filter(|s| !s.is_empty()).unwrap_or("Logged in");
    let folded = icu_casemap::CaseMapper::new().fold_string(label);
    icu_normalizer::ComposingNormalizerBorrowed::new_nfc().normalize(&folded).into_owned()
}

fn normalize_session_label_key(mode: SessionMode, label: Option<&str>) -> String {
    match mode {
        SessionMode::Anonymous => String::new(),
        SessionMode::Authenticated => label
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("")
            .to_owned(),
    }
}

// A post's latest measurements affect every topic containing it. Record the
// dependencies in the same transaction as the mutation, while they are known.
fn queue_post_exports(db: &Connection, platform: &str, ids: &[String]) -> Result<()> {
    db.execute("WITH changed(post) AS (SELECT value FROM json_each(?1))
        INSERT OR IGNORE INTO pending_hashtag_export(term,platform)
        SELECT catalog_export_term(topic),platform
            FROM observation JOIN changed USING(post) WHERE platform=?2
        UNION SELECT term,platform FROM window_membership JOIN changed USING(post) WHERE platform=?2",
        params![serde_json::to_string(ids)?, platform])?;
    Ok(())
}

// Single checks and niche metadata can be saved while a selected drive is offline.
fn publish_when_connected(db: &mut Connection) -> Result<()> {
    if media::configured(db)?.is_some_and(|path| !path.is_dir()) { return Ok(()); }
    publish_pending_exports(db)
}

fn finish_catalog_publication(db: &mut Connection) -> Result<()> {
    // Both effects can make progress independently after the database commit.
    let cleanup = media::finish_pending_cleanup(db);
    let exports = publish_pending_exports(db);
    let mut errors: Vec<_> = [cleanup, exports]
        .into_iter()
        .filter_map(|result| result.err())
        .map(|e| e.to_string())
        .collect();
    errors.dedup();
    ensure!(errors.is_empty(), "{}", errors.join("; "));
    Ok(())
}

fn publish_pending_exports(db: &mut Connection) -> Result<()> {
    if !db.prepare("SELECT 1 FROM pending_hashtag_export LIMIT 1")?.exists([])? { return Ok(()); }
    let Some(root) = playlist::export_root(db)? else { return Ok(()) };
    let pairs = db.prepare("SELECT term,platform FROM pending_hashtag_export ORDER BY platform,term")?
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut errors = Vec::new();
    for (topic, platform) in pairs {
        if let Err(error) = playlist::write_all_hashtag_metrics_for_topic(db, &root, &topic, &platform) {
            errors.push(format!("{topic} ({platform}): {error}"));
        }
    }
    ensure!(errors.is_empty(), "{}", errors.join("; "));
    Ok(())
}

const FORMAT_AT_SCRAPE: &str = "CASE
    WHEN v.format_observed_at IS NULL AND v.creative_format IS NOT NULL THEN v.creative_format
    WHEN v.format_observed_at<=?5 AND v.creative_format NOT IN ('YouTube Short','YouTube Long-Form') THEN v.creative_format
    ELSE (SELECT format FROM format_observation f WHERE f.platform=v.platform AND f.post=v.post AND f.checked<=?5
          ORDER BY confirmed DESC,checked DESC,(format='YouTube Long-Form') DESC LIMIT 1) END";

// A favorite's displayed first_seen_at can include earlier unranked observations in another format.
// Use the first dated event that actually placed this post in the membership's window.
const MEMBERSHIP_START: &str = "COALESCE((SELECT MIN(at) FROM (
    SELECT MIN(r.scraped_at) AS at FROM rank_snapshot r WHERE
        (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post)=(m.term,m.window,m.session_mode,m.session_label,m.platform,m.post)
    UNION ALL SELECT MIN(d.dropped_at) FROM favorite_drop d WHERE
        (d.term,d.window,d.session_mode,d.session_label,d.platform,d.post)=(m.term,m.window,m.session_mode,m.session_label,m.platform,m.post)
)),m.first_seen_at)";

// Classify at the completion time using the same evidence order for removal and recovery.
fn dated_window_sql(format_sql: &str, include_archive: bool) -> String {
    let archived = if include_archive {
        "UNION ALL SELECT s.handle,s.checked,COALESCE(s.sample->>'checkId',-s.rowid),
            s.sample->>'title',s.sample->>'known',EXISTS(SELECT 1 FROM json_each(s.tags) WHERE catalog_hashtag(value) IN ('short','shorts'))
         FROM pruned_legacy_sample s WHERE s.post=v.post AND s.checked<=?5
           AND s.mode=?3 AND s.session_key=catalog_session_key(?3,?4)"
    } else { "" };
    format!("(WITH history(handle,checked,id,title,tags_known,short_tag) AS (
        SELECT c.handle,o.checked,o.check_id,o.title,o.tags_known,EXISTS(
            SELECT 1 FROM hashtag h WHERE (h.platform,h.post,h.check_id)=(o.platform,o.post,o.check_id) AND catalog_hashtag(h.tag) IN ('short','shorts'))
        FROM observed_video o JOIN account_check c ON c.id=o.check_id
        WHERE (o.platform,o.post)=(v.platform,v.post) AND o.checked<=?5
            AND o.session_mode=?3 AND catalog_session_key(?3,o.session_label)=catalog_session_key(?3,?4)
        {archived})
        SELECT catalog_window(v.platform,{format_sql},
            (SELECT handle FROM history ORDER BY handle IN ('youtube_creator','youtube_shorts','unknown'),checked DESC,id DESC LIMIT 1),
            COALESCE((SELECT short_tag FROM history WHERE tags_known ORDER BY checked DESC,id DESC LIMIT 1),0),
            (SELECT title FROM history WHERE title IS NOT NULL ORDER BY checked DESC,id DESC LIMIT 1)))")
}

fn legacy_window_posts(
    db: &Connection, term: &str, window: RankingWindowArg, mode: &str, label: &str, at: i64,
    format_sql: &str, check_id: Option<i64>,
) -> Result<BTreeSet<String>> {
    let classified = dated_window_sql(format_sql, false);
    let mut stmt = db.prepare(&format!(
        "SELECT DISTINCT v.post FROM video v JOIN observed_video o USING(platform,post)
         WHERE (?7 IS NULL OR EXISTS (SELECT 1 FROM observation changed WHERE changed.check_id=?7 AND changed.platform=v.platform AND changed.post=v.post)) AND v.platform=?1 AND catalog_term(o.topic)=?2 AND o.session_mode=?3
           AND catalog_session_key(o.session_mode,o.session_label)=catalog_session_key(?3,?4) AND o.checked<=?5
           AND NOT EXISTS (SELECT 1 FROM window_membership m WHERE m.platform=v.platform AND m.post=v.post
               AND m.term=?2 AND m.session_mode=?3 AND m.session_label=?4
               AND {MEMBERSHIP_START}<=?5)
           AND {classified}=?6"
    ))?;
    Ok(stmt.query_map(params![window.platform().as_str(),term,mode,label,at,window.as_str(),check_id], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?)
}

// Research-only topics have no topic_state row. A committed deletion starts a new
// lifetime even if a later observation independently discovers the same term.
fn research_topic_revision(db: &Connection, term: &str) -> Result<String> {
    let marker: Option<String> = db.prepare_cached("SELECT revision FROM legacy_topic_import_exclusion WHERE term_digest=?1")?
        .query_row([Sha256::digest(term.as_bytes()).as_slice()], |row| row.get(0)).optional()?;
    Ok(format!("research:{}", marker.unwrap_or_default()))
}

fn require_refresh_topic(db: &Connection, term: &str, revision: &str) -> Result<()> {
    let state: Option<(String, Option<String>)> = db.prepare_cached(
        "SELECT status, revision FROM topic_state LEFT JOIN topic_refresh_revision USING(term) WHERE term=?1"
    )?.query_row([term], |row| Ok((row.get(0)?, row.get(1)?))).optional()?;
    let matches = match state {
        Some((status, current)) => status != "archived" && !revision.is_empty() && current.as_deref() == Some(revision),
        None => !term.is_empty() && revision == research_topic_revision(db, term)? && db.prepare_cached(
            "SELECT 1 FROM window_membership WHERE term=?1
             UNION ALL SELECT 1 FROM niche_suggestion WHERE catalog_term(query)=?1
             UNION ALL SELECT 1 FROM niche_creator WHERE catalog_term(query)=?1
             UNION ALL SELECT 1 FROM observed_video WHERE catalog_term(topic)=?1 LIMIT 1"
        )?.exists([term])?,
    };
    ensure!(matches, "Topic '{term}' changed since this refresh was selected. Reload the catalog and retry.");
    Ok(())
}

fn sync_window(db: &mut Connection, file: &Path) -> Result<SyncWindowReport> {
    let file = fs::canonicalize(file).context("opening window sync file")?;
    let input: SyncWindowInput = crate::read(&file)?;
    let base = file.parent().context("window sync must be a file")?;
    let term = topic_key(&input.term);
    ensure!(!term.is_empty(), "window term cannot be blank");
    ensure!(
        input.scraped_at > 0 && input.scraped_at <= 253402300799,
        "scrapedAt must be UTC Unix seconds"
    );
    ensure!(!input.source.trim().is_empty(), "include the source of this window sync");

    let window = input.window;
    let window_str = window.as_str();
    let platform = window.platform();
    let platform_str = platform.as_str();
    let session_mode_str = input.session_mode.as_str();
    let requested_label = normalize_session_label_key(input.session_mode, input.session_label.as_deref());

    let mut tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;

    if let Some(revision) = &input.topic_revision {
        require_refresh_topic(&tx, &term, revision)?;
    }
    let session_key = session_identity(session_mode_str, Some(&requested_label));
    tx.execute("INSERT OR IGNORE INTO ranking_account(session_mode,session_key,session_label) VALUES (?1,?2,?3)",
        params![session_mode_str, session_key, requested_label])?;
    let session_label_key: String = tx.query_row(
        "SELECT session_label FROM ranking_account WHERE session_mode=?1 AND session_key=?2",
        params![session_mode_str, session_key], |r| r.get(0))?;
    let window_key = params![&term, window_str, session_mode_str, &session_label_key];
    let last_pruned_at: i64 = tx.query_row(
        "SELECT last_pruned_at FROM window_sync_time
         WHERE term=?1 AND window=?2 AND session_mode=?3 AND session_label=?4",
        window_key, |row| row.get(0),
    ).optional()?.unwrap_or(0);

    let mut saved = 0usize;
    let mut skipped_frozen_favorites = 0usize;
    let mut top50_count = 0usize;
    let mut top100_count = 0usize;
    let mut errors: Vec<String> = Vec::new();
    let mut seen_posts: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();

    let entry_count = input.entries.len();
    let assignments: BTreeMap<_, _> = input
        .entries
        .iter()
        .map(|entry| (entry.video.post_id.trim().to_owned(), entry.rank))
        .collect();
    let ranks: BTreeSet<_> = assignments.values().copied().collect();
    let complete = input
        .complete
        .unwrap_or(ranks.len() == TOP_TRACKED_RANK as usize);
    let conflicts_with_window = |entry: &SyncWindowEntry| matches!(
        (window, entry.video.creative_format.as_deref().map(str::trim)),
        (RankingWindowArg::YoutubeShorts, Some("YouTube Long-Form")) |
        (RankingWindowArg::YoutubeLong, Some("YouTube Short"))
    );
    if input.prune && complete && let Some(entry) = input.entries.iter().find(|entry| conflicts_with_window(entry)) {
        return Ok(SyncWindowReport {
            errors: vec![format!("{}: video format conflicts with ranking window", entry.video.post_id)],
            ..Default::default()
        });
    }
    let valid_assignments = assignments.len() == entry_count
        && !assignments.contains_key("")
        && ranks.len() == entry_count
        && ranks
            .iter()
            .all(|rank| (1..=TOP_TRACKED_RANK).contains(rank));
    let authoritative = input.prune && complete && entry_count > 0 && valid_assignments;
    let instant = params![
        term,
        window_str,
        session_mode_str,
        session_label_key,
        input.scraped_at
    ];
    let sealed: Option<String> = tx
        .query_row(
            "SELECT assignments FROM completed_ranking
        WHERE (term,window,session_mode,session_label,scraped_at)=(?1,?2,?3,?4,?5)",
            instant,
            |r| r.get(0),
        )
        .optional()?;
    let sealed = sealed
        .map(|json| serde_json::from_str::<BTreeMap<String, i64>>(&json))
        .transpose()?;
    if let Some(accepted) = &sealed {
        if assignments
            .iter()
            .any(|(id, rank)| accepted.get(id) != Some(rank))
            || (input.prune && complete && (!authoritative || &assignments != accepted))
        {
            return Ok(SyncWindowReport {
                errors: vec!["entry set differs from the completed window".into()],
                ..Default::default()
            });
        }
    }
    if sealed.is_none() && input.prune && complete
        && (!valid_assignments || !ranks.iter().copied().eq(1..=entry_count as i64))
    {
        return Ok(SyncWindowReport {
            errors: vec!["a complete ranking must contain distinct posts with consecutive ranks starting at 1".into()],
            ..Default::default()
        });
    }
    let unverified_legacy = sealed.is_none()
        && authoritative
        && tx
            .prepare(
                "SELECT 1 FROM legacy_ranking_cutoff
        WHERE (term,window,session_mode,session_label)=(?1,?2,?3,?4) AND cutoff>?5",
            )?
            .exists(instant)?;
    let mut displaced_partial = false;
    let owners = tx
        .prepare(
            "SELECT rank,post FROM rank_snapshot r
        WHERE (term,window,session_mode,session_label,scraped_at)=(?1,?2,?3,?4,?5)
        AND NOT EXISTS (SELECT 1 FROM favorite_drop d WHERE
            (d.term,d.window,d.session_mode,d.session_label,d.platform,d.post,d.dropped_at)=
            (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at))",
        )?
        .query_map(instant, |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<BTreeMap<_, _>>>()?;
    // v15 kept only its latest completion. Matching historical observations can replay,
    // but an unverifiable replacement must never remove other previously accepted history.
    if unverified_legacy
        && (assignments.len() != owners.len()
            || assignments
                .iter()
                .any(|(id, rank)| owners.get(rank) != Some(id)))
    {
        return Ok(SyncWindowReport {
            errors: vec!["cannot verify a completed window before catalog migration".into()],
            ..Default::default()
        });
    }
    let mut seen_ranks = std::collections::BTreeSet::new();
    for entry in input.entries {
        if conflicts_with_window(&entry) {
            errors.push(format!("{}: video format conflicts with ranking window", entry.video.post_id));
            continue;
        }
        if entry.rank < 1 || entry.rank > TOP_TRACKED_RANK {
            continue;
        }
        let post_id = entry.video.post_id.trim().to_owned();
        if post_id.is_empty() || !seen_posts.insert(post_id.clone()) {
            continue;
        }

        if !seen_ranks.insert(entry.rank) {
            errors.push(format!("duplicate rank {} at {}", entry.rank, input.scraped_at));
            continue;
        }
        if let Some(owner) = owners.get(&entry.rank) && owner != &post_id {
            if !authoritative || sealed.is_some() || assignments.contains_key(owner) {
                errors.push(format!("rank {} already belongs to {owner}", entry.rank));
                continue;
            }
            // A complete result may replace an omitted partial owner only if its prune succeeds.
            displaced_partial = true;
        }

        let prior_rank: Option<i64> = tx.query_row(
            "SELECT rank FROM rank_snapshot WHERE (term,window,session_mode,session_label,platform,post,scraped_at)
             =(?1,?2,?3,?4,?5,?6,?7) AND NOT EXISTS (SELECT 1 FROM favorite_drop
                WHERE (term,window,session_mode,session_label,platform,post,dropped_at)=(?1,?2,?3,?4,?5,?6,?7))",
            params![term,window_str,session_mode_str,session_label_key,platform_str,post_id,input.scraped_at],
            |r| r.get(0)).optional()?;
        if input.scraped_at == last_pruned_at && prior_rank.is_none() && sealed.is_none() {
            errors.push(format!("{post_id} was absent from the completed window at {}", input.scraped_at));
            continue;
        }
        if prior_rank.is_some_and(|rank| rank != entry.rank) {
            errors.push(format!("conflicting rank for {post_id} at {}", input.scraped_at));
            continue;
        }


        // Check whether this video is a favorited post that previously dropped out of Top 100 in this session.
        // Rule: once a favorited video drops out of Top 100, do NOT update its stats unless it reappears in Top 50.
        let existing_favorite: bool = tx
            .query_row(
                "SELECT favorite FROM video WHERE platform=?1 AND post=?2",
                params![platform_str, &post_id],
                |r| Ok(r.get::<_, i64>(0)? != 0),
            )
            .optional()?
            .unwrap_or(false);
        let removed_through: Option<i64> = tx
            .query_row(
                "SELECT MAX(cutoff) FROM (
                    SELECT removed_through AS cutoff FROM window_membership
                    WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6)
                    UNION ALL SELECT removed_at FROM window_removal
                    WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6))",
                params![&term, window_str, session_mode_str, &session_label_key, platform_str, &post_id],
                |r| r.get(0),
            )?;

        let mut video = entry.video;
        if video.topic.as_deref().map(str::trim).is_none_or(str::is_empty) {
            video.topic = Some(term.clone());
        }
        if window == RankingWindowArg::YoutubeShorts && video.creative_format.is_none() {
            video.creative_format = Some("YouTube Short".to_owned());
        } else if window == RankingWindowArg::YoutubeLong && video.creative_format.is_none() {
            video.creative_format = Some("YouTube Long-Form".to_owned());
        }

        let check = Check {
            platform,
            creator: entry.creator,
            checked_at: input.scraped_at,
            playlist_url: None,
            single_post: true,
            status: Status::Complete,
            reason: None,
            source: input.source.clone(),
            session_mode: input.session_mode,
            session_label: input.session_label.clone(),
            videos: vec![video],
        };

        let entry_tx = tx.savepoint()?;
        match normalize_check(check, base).and_then(|check| store_normalized_check(&entry_tx, check, Some((&term, window_str)))) {
            Ok((check_id, inserted)) => {
                // Even an obsolete assignment must pass the checks used for a live write
                // before its presence can authorize pruning another post.
                let cutoff = removed_through.unwrap_or(if existing_favorite { 0 } else { last_pruned_at });
                if input.scraped_at < cutoff || (input.scraped_at == cutoff && prior_rank.is_none() && sealed.is_none()) {
                    entry_tx.finish()?;
                    continue;
                }
                let mut evidence_changed = inserted;
                if platform == Platform::Youtube {
                    let format = if window == RankingWindowArg::YoutubeShorts { "YouTube Short" } else { "YouTube Long-Form" };
                    evidence_changed |= observe_format(&entry_tx, platform_str, &post_id, format, input.scraped_at, entry.format_confirmed)?;
                }
                entry_tx.commit()?;
                tx.execute(
                    "INSERT INTO rank_snapshot(term, window, session_mode, session_label, platform, post, scraped_at, rank, check_id)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                     ON CONFLICT(term, window, session_mode, session_label, platform, post, scraped_at) DO NOTHING",
                    params![&term, window_str, session_mode_str, &session_label_key, platform_str, &post_id, input.scraped_at, entry.rank,
                            existing_favorite.then_some(check_id)],
                )?;
                if existing_favorite {
                    let favorite = WindowPost { term: &term, window: window_str, mode: session_mode_str,
                        label: &session_label_key, platform: platform_str, post: &post_id };
                    if input.scraped_at < last_pruned_at {
                        favorite.record_later_absences(&tx, input.scraped_at)?;
                    }
                    if favorite.reconcile(&tx, input.scraped_at)? {
                        if evidence_changed && platform == Platform::Youtube {
                            reconcile_new_observation(&tx, platform_str, check_id)?;
                        }
                        skipped_frozen_favorites += 1;
                        continue;
                    }
                }
                tx.execute(
                    "DELETE FROM window_removal WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6) AND removed_at<?7",
                    params![&term,window_str,session_mode_str,&session_label_key,platform_str,&post_id,input.scraped_at])?;
                saved += 1;
                let status = if entry.rank <= TOP_VISIBLE_RANK {
                    top50_count += 1;
                    "top50"
                } else {
                    top100_count += 1;
                    "top100"
                };
                if !existing_favorite {
                    tx.execute(
                        "INSERT INTO window_membership(term, window, session_mode, session_label, platform, post, status, current_rank, first_seen_at, last_seen_at, removed_through)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                         ON CONFLICT(term, window, session_mode, session_label, platform, post) DO UPDATE SET
                            status=CASE WHEN excluded.last_seen_at >= MAX(window_membership.last_seen_at, ?11)
                                        THEN excluded.status ELSE window_membership.status END,
                            current_rank=CASE WHEN excluded.last_seen_at >= MAX(window_membership.last_seen_at, ?11)
                                              THEN excluded.current_rank ELSE window_membership.current_rank END,
                            first_seen_at=MIN(window_membership.first_seen_at, excluded.first_seen_at),
                            last_seen_at=MAX(window_membership.last_seen_at, excluded.last_seen_at)",
                        params![&term, window_str, session_mode_str, &session_label_key, platform_str, &post_id, status, entry.rank, input.scraped_at, input.scraped_at, last_pruned_at],
                    )?;
                }
                if evidence_changed && platform == Platform::Youtube {
                    reconcile_new_observation(&tx, platform_str, check_id)?;
                }
            }
            Err(e) => {
                entry_tx.finish()?;
                errors.push(e.to_string());
            }
        }
    }

    let mut pruned_count = 0usize;
    let mut dropped_favorites = 0usize;

    let should_prune = authoritative && errors.is_empty() && sealed.is_none() && !unverified_legacy;
    if displaced_partial && !should_prune {
        return Ok(SyncWindowReport { errors, ..Default::default() });
    }
    let mut affected_posts: Vec<_> = assignments.keys().cloned().collect();
    if should_prune {
        tx.execute("INSERT INTO completed_ranking VALUES (?1,?2,?3,?4,?5,?6)",
            params![term,window_str,session_mode_str,session_label_key,input.scraped_at,serde_json::to_string(&assignments)?])?;
        // Collect all videos previously tracked in this EXACT (term, window, session_mode, session_label) slice
        // so Anonymous and Account scrapes never overwrite or prune each other.
        let mut prior_posts: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
        {
            let mut stmt = tx.prepare(&format!(
                "SELECT post FROM window_membership m
                 WHERE term=?1 AND window=?2 AND session_mode=?3 AND session_label=?4 AND platform=?5 AND ({MEMBERSHIP_START}<=?6 OR EXISTS (SELECT 1 FROM video v WHERE v.platform=?5 AND v.post=m.post AND v.favorite=0))"
            ))?;
            for row in stmt.query_map(
                params![&term, window_str, session_mode_str, &session_label_key, platform_str, input.scraped_at],
                |r| r.get::<_, String>(0),
            )? {
                prior_posts.insert(row?);
            }
        }
        let legacy = legacy_window_posts(&tx, &term, window, session_mode_str, &session_label_key, input.scraped_at, FORMAT_AT_SCRAPE, None)?;
        prior_posts.extend(legacy.iter().cloned());

        for post_id in prior_posts {
            if seen_posts.contains(&post_id) {
                continue;
            }
            affected_posts.push(post_id.clone());
            let is_fav: bool = tx
                .query_row(
                    "SELECT favorite FROM video WHERE platform=?1 AND post=?2",
                    params![platform_str, &post_id],
                    |r| Ok(r.get::<_, i64>(0)? != 0),
                )
                .optional()?
                .unwrap_or(false);

            let post = WindowPost { term: &term, window: window_str, mode: session_mode_str,
                label: &session_label_key, platform: platform_str, post: &post_id };
            if is_fav {
                post.record_drop(&tx, input.scraped_at)?;
                post.reconcile(&tx, input.scraped_at)?;
                dropped_favorites += 1;
            } else {
                if post.prune(&tx, input.scraped_at, legacy.contains(&post_id))? { pruned_count += 1; }
            }
        }

        finish_window_prune(&tx, pruned_count > 0)?;
    }

    if saved > 0 || skipped_frozen_favorites > 0 {
        tx.execute(
            "INSERT INTO window_sync_time(term,window,session_mode,session_label,latest_at,last_pruned_at)
             VALUES (?1,?2,?3,?4,?5,?6)
             ON CONFLICT(term,window,session_mode,session_label) DO UPDATE SET
                 latest_at=MAX(latest_at,excluded.latest_at),
                 last_pruned_at=MAX(last_pruned_at,excluded.last_pruned_at)",
            params![&term, window_str, session_mode_str, &session_label_key, input.scraped_at,
                    if should_prune { input.scraped_at } else { 0 }],
        )?;
    }
    queue_post_exports(&tx, platform_str, &affected_posts)?;
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export VALUES (?1,?2)", params![term,platform_str])?;
    tx.commit()?;
    let export = publish_pending_exports(db);

    Ok(SyncWindowReport {
        saved,
        skipped_frozen_favorites,
        pruned_count,
        dropped_favorites,
        top50_count,
        top100_count,
        export_error: export.err().map(|err| err.to_string()),
        errors,
    })
}

fn finish_window_prune(tx: &Connection, deleted_posts: bool) -> Result<()> {
    tx.execute(
        "DELETE FROM account_check WHERE scope LIKE 'post:%' AND NOT EXISTS (SELECT 1 FROM observation o WHERE o.check_id = account_check.id)",
        [],
    )?;
    if deleted_posts {
        tx.execute(
            "DELETE FROM creator_account WHERE creator_id IN (SELECT id FROM creator WHERE tracked = 0)
             AND NOT EXISTS (SELECT 1 FROM video v WHERE v.platform = creator_account.platform AND v.handle = creator_account.handle)
             AND NOT EXISTS (SELECT 1 FROM account_check c WHERE c.platform = creator_account.platform AND c.handle = creator_account.handle)
             AND NOT EXISTS (SELECT 1 FROM playlist p WHERE p.platform = creator_account.platform AND p.handle = creator_account.handle)",
            [],
        )?;
        tx.execute(
            "DELETE FROM creator WHERE tracked = 0 AND NOT EXISTS (SELECT 1 FROM creator_account a WHERE a.creator_id = creator.id)",
            [],
        )?;
    }
    Ok(())
}

fn title_has_tag(title: &str, tags: &[&str]) -> bool {
    static TAG: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
        regex::Regex::new(r"#([\p{L}\p{M}\p{N}_]+)").expect("valid hashtag pattern")
    });
    TAG.captures_iter(title).any(|cap| tags.contains(&&cap[1]))
}

fn normalized_hashtag(raw: &str) -> Option<String> {
    let tag = raw.trim().trim_start_matches('#').to_lowercase();
    (!tag.is_empty() && !tag.contains(char::is_whitespace) && !tag.contains('#')).then_some(tag)
}

fn is_youtube_short_row(
    creative_format: Option<&str>,
    handle: &str,
    short_tag: bool,
    title: Option<&str>,
) -> bool {
    if let Some(fmt) = creative_format {
        let lower = fmt.to_ascii_lowercase();
        if lower.contains("short") {
            return true;
        }
        if lower.contains("long") {
            return false;
        }
    }
    if short_tag || handle.eq_ignore_ascii_case("youtube_shorts") {
        return true;
    }
    if let Some(t) = title {
        let lower = t.to_ascii_lowercase();
        if title_has_tag(&lower, &["shorts", "short"]) {
            return true;
        }
    }
    false
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BatchRecordReport {
    #[serde(skip_serializing_if = "Option::is_none")]
    export_error: Option<String>,
    saved: usize,
    errors: Vec<String>,
}

fn record_batch(db: &mut Connection, file: &Path, skip_dropped_favorites: bool, saved_topic_revision: Option<&str>, refresh_topic: Option<&[String]>) -> Result<BatchRecordReport> {
    let file = fs::canonicalize(file).context("opening batch creator checks")?;
    let checks: Vec<Check> = crate::read(&file)?;
    let base = file.parent().context("check batch must be a file")?;
    let mut changed_posts = BTreeMap::<String, Vec<String>>::new();
    let mut tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if let Some(fields) = refresh_topic {
        let [term, revision] = fields else { bail!("topic refresh requires a term and revision") };
        let key = topic_key(term);
        require_refresh_topic(&tx, &key, revision)?;
        ensure!(checks.iter().all(|check| check.single_post && check.videos.len() == 1
            && check.videos[0].topic.as_deref().map(topic_key).as_ref() == Some(&key)),
            "topic refresh contains observations for another topic");
        if checks.is_empty() {
            return Ok(BatchRecordReport { saved: 0, errors: Vec::new(), export_error: None });
        }
    }
    let mut saved = 0usize;
    let mut errors: Vec<String> = Vec::new();
    for check in checks {
        let plat = check.platform.as_str().to_owned();
        let posts: Vec<_> = check.videos.iter().map(|video| video.post_id.trim().to_owned()).collect();
        if let Some(revision) = saved_topic_revision {
            ensure!(check.single_post && check.videos.len() == 1, "topic refresh requires one post per check");
            let topic = check.videos[0].topic.as_deref().context("topic refresh requires a topic")?;
            if !tx.prepare_cached("SELECT 1 FROM topic_state JOIN topic_refresh_revision USING(term)
                WHERE term=catalog_term(?1) AND status='saved' AND revision=?2")?.exists(params![topic, revision])? {
                continue;
            }
        }
        if skip_dropped_favorites {
            ensure!(check.single_post && posts.len() == 1, "automatic measurements require one post per check");
            let frozen = tx.query_row("SELECT EXISTS(SELECT 1 FROM video v
                WHERE v.platform=?1 AND v.post=?2 AND v.favorite=1
                AND EXISTS(SELECT 1 FROM window_membership w WHERE w.platform=v.platform AND w.post=v.post AND w.status='dropped')
                AND NOT EXISTS(SELECT 1 FROM window_membership w WHERE w.platform=v.platform AND w.post=v.post AND w.status<>'dropped'))",
                params![plat, posts[0]], |r| r.get::<_, bool>(0))?;
            if frozen { continue; }
        }
        let entry_tx = tx.savepoint()?;
        match store_observation_check(&entry_tx, check, base) {
            Ok(_) => {
                entry_tx.commit()?;
                saved += 1;
                changed_posts.entry(plat).or_default().extend(posts);
            }
            Err(e) => {
                entry_tx.finish()?;
                errors.push(e.to_string());
            }
        }
    }
    for (platform, posts) in &changed_posts { queue_post_exports(&tx, platform, posts)?; }
    tx.commit()?;
    if saved == 0
        && let Some(first) = errors.first()
    {
        bail!("{first}");
    }
    let export_error = publish_pending_exports(db).err().map(|e| e.to_string());
    Ok(BatchRecordReport { saved, errors, export_error })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct FollowersBatchInput {
    #[serde(default)]
    platform: Platform,
    entries: Vec<FollowerEntryInput>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct FollowerEntryInput {
    handle: String,
    followers: i64,
}

fn set_followers_batch(db: &mut Connection, file: &Path) -> Result<usize> {
    let file = fs::canonicalize(file).context("opening followers batch file")?;
    let input: FollowersBatchInput = crate::read(&file)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let mut saved = 0usize;
    for entry in input.entries {
        if entry.followers < 0 {
            continue;
        }
        let Ok((_, h)) = ensure_creator_account(&tx, input.platform, &entry.handle, None, None, TrackingOnEnsure::Preserve) else {
            continue;
        };
        tx.execute(
            "UPDATE creator_account SET follower_count = ?1 WHERE platform = ?2 AND handle = ?3",
            params![entry.followers, input.platform.as_str(), &h],
        )?;
        saved += 1;
    }
    tx.commit()?;
    Ok(saved)
}

fn record(db: &mut Connection, file: &Path) -> Result<()> {
    let file = fs::canonicalize(file).context("opening creator check")?;
    let check: Check = crate::read(&file)?;
    let platform_str = check.platform.as_str();
    let posts: Vec<_> = check.videos.iter().map(|v| v.post_id.trim().to_owned()).collect();
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    store_observation_check(&tx, check, file.parent().context("check must be a file")?)?;
    queue_post_exports(&tx, platform_str, &posts)?;
    tx.commit()?;
    Ok(())
}

fn check_digest(check: &Check) -> Result<String> {
    Ok(format!("{:x}", Sha256::digest(serde_json::to_vec(check)?)))
}

struct NormalizedCheck {
    check: Check,
    digest: String,
    scope: String,
}

/// Pure validation and normalization pipeline — zero database or filesystem side effects.
fn normalize_check(mut check: Check, base: &Path) -> Result<NormalizedCheck> {
    check.creator = handle(&check.creator)?;
    let platform = check.platform;
    let platform_str = platform.as_str();
    ensure!(
        check.checked_at > 0 && check.checked_at <= 253402300799,
        "checkedAt must be UTC Unix seconds"
    );
    ensure!(
        !check.source.trim().is_empty(),
        "include the source of this check"
    );
    if let Some(url) = &check.playlist_url {
        ensure!(!url.trim().is_empty(), "playlistUrl cannot be blank");
    }
    ensure!(
        check.status == Status::Complete
            || check.reason.as_ref().is_some_and(|r| !r.trim().is_empty()),
        "include a reason for a partial or failed check"
    );
    ensure!(
        check.status != Status::Failed || check.videos.is_empty(),
        "use partial for a check with recovered observations"
    );
    check.videos.sort_by(|a, b| a.post_id.cmp(&b.post_id));
    ensure!(
        !check
            .videos
            .windows(2)
            .any(|pair| pair[0].post_id == pair[1].post_id),
        "duplicate post in one check"
    );
    for video in &mut check.videos {
        ensure!(
            !video.post_id.is_empty()
                && if platform == Platform::Tiktok {
                    video.post_id.bytes().all(|c| c.is_ascii_digit())
                } else {
                    video
                        .post_id
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
                },
            "invalid postId for {platform_str}"
        );
        ensure!(
            video
                .published_at
                .is_none_or(|t| t > 0 && t <= check.checked_at),
            "publishedAt must precede or equal checkedAt"
        );
        ensure!(
            [video.likes, video.comments, video.shares, video.views]
                .into_iter()
                .flatten()
                .all(|n| n >= 0),
            "counts must be nonnegative or null"
        );
        if let Some(tags) = &mut video.hashtags {
            for tag in tags.iter_mut() {
                *tag = normalized_hashtag(tag).context("invalid hashtag")?;
            }
            tags.sort();
            tags.dedup();
        }
        for path in [&mut video.thumbnail_path, &mut video.movie_path]
            .into_iter()
            .flatten()
        {
            ensure!(!path.as_os_str().is_empty(), "empty media path");
            *path = base.join(&*path);
        }
    }
    let digest = check_digest(&check)?;
    let scope = if check.single_post {
        ensure!(
            check.playlist_url.is_none() && check.videos.len() == 1,
            "singlePost requires exactly one video and no playlistUrl"
        );
        format!("post:{}", check.videos[0].post_id)
    } else {
        check.playlist_url.clone().unwrap_or_default()
    };
    Ok(NormalizedCheck {
        check,
        digest,
        scope,
    })
}

fn store_check(tx: &Connection, check: Check, base: &Path) -> Result<()> {
    store_unranked_check(tx, check, base).map(|_| ())
}

// A digest-identical replay has no new observation to reconcile.
fn store_unranked_check(tx: &Connection, check: Check, base: &Path) -> Result<Option<i64>> {
    let normalized = normalize_check(check, base)?;
    if normalized.check.platform == Platform::Youtube && legacy_prune::is_archived_replay(tx, &normalized)? {
        return Ok(None);
    }
    let (id, changed) = store_normalized_check(tx, normalized, None)?;
    Ok(changed.then_some(id))
}

fn store_observation_check(tx: &Connection, check: Check, base: &Path) -> Result<()> {
    let platform = check.platform.as_str();
    if let Some(id) = store_unranked_check(tx, check, base)? {
        reconcile_new_observation(tx, platform, id)?;
    }
    Ok(())
}

fn reconcile_new_observation(tx: &Connection, platform: &str, id: i64) -> Result<()> {
    if platform == "youtube" {
        legacy_prune::restore_reclassified_samples(tx, id)?;
        legacy_prune::retract_reclassified_drops(tx, id)?;
    }
    let mut stmt = tx.prepare_cached("SELECT DISTINCT r.scraped_at,r.term,r.window,r.session_mode,r.session_label,r.assignments
        FROM observation o JOIN observed_video prior USING(platform,post) JOIN account_check changed ON changed.id=o.check_id
        JOIN completed_ranking r ON r.term=catalog_term(prior.topic)
          AND r.session_mode=prior.session_mode AND catalog_session_key(r.session_mode,r.session_label)=catalog_session_key(prior.session_mode,prior.session_label)
          AND r.scraped_at>=MAX(changed.checked,prior.checked)
        WHERE o.check_id=?1 AND NOT EXISTS (SELECT 1 FROM json_each(r.assignments) WHERE key=o.post)
        ORDER BY r.scraped_at,r.window")?;
    let completions = stmt.query_map([id], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?,
        r.get::<_, String>(2)?, r.get::<_, String>(3)?, r.get::<_, String>(4)?, r.get::<_, String>(5)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if completions.is_empty() { return Ok(()); }
    let mut deleted_posts = false;
    for (at, term, window, mode, label, assignments) in completions {
        let ranking = RankingWindowArg::parse_db(&window)?;
        if ranking.platform().as_str() != platform { continue; }
        let assigned: BTreeMap<String, i64> = serde_json::from_str(&assignments)?;
        let candidates = legacy_window_posts(tx, &term, ranking, &mode, &label, at, FORMAT_AT_SCRAPE, Some(id))?;
        for post_id in candidates.into_iter().filter(|p| !assigned.contains_key(p)) {
            if tx.prepare_cached("SELECT 1 FROM window_removal WHERE (term,window,session_mode,session_label,platform,post)=(?1,?2,?3,?4,?5,?6) AND removed_at>=?7")?
                .exists(params![term,window,mode,label,platform,post_id,at])? { continue; }
            queue_post_exports(tx, platform, std::slice::from_ref(&post_id))?;
            let post = WindowPost { term: &term, window: &window, mode: &mode, label: &label, platform, post: &post_id };
            let favorite: bool = tx.query_row("SELECT favorite FROM video WHERE platform=?1 AND post=?2",
                [platform, &post_id], |r| r.get(0))?;
            if favorite {
                post.record_drop(tx, at)?;
                post.record_later_absences(tx, at)?;
                post.reconcile(tx, at)?;
            } else {
                deleted_posts |= post.prune(tx, at, true)?;
            }
        }
    }
    finish_window_prune(tx, deleted_posts)
}

fn remember_youtube_format(db: &Connection, post: &str, format: &str, at: i64, confirmed: bool) -> Result<bool> {
    Ok(db.execute("INSERT INTO format_observation(platform,post,checked,format,confirmed) VALUES ('youtube',?1,?2,?3,?4)
        ON CONFLICT(platform,post,checked,format) DO UPDATE SET confirmed=excluded.confirmed
        WHERE excluded.confirmed>format_observation.confirmed", params![post, at, format, confirmed])? > 0)
}

fn recover_check_formats(db: &Connection) -> Result<()> {
    // Earlier regular checks kept the format in their digest and omitted confidence.
    // Admit a historical inference only when the reconstructed measurement matches in full.
    let mut stmt = db.prepare("SELECT c.digest,json_object(
        'platform',c.platform,'creator',c.handle,'checkedAt',c.checked,
        'singlePost',json(CASE WHEN c.scope='post:'||min(o.post) THEN 'true' ELSE 'false' END),
        'playlistUrl',CASE WHEN c.scope!='post:'||min(o.post) THEN nullif(c.scope,'') END,
        'status',c.status,'reason',c.reason,'source',c.source,'sessionMode',c.session_mode,'sessionLabel',c.session_label,
        'videos',json_group_array(json_object('postId',o.post,'publishedAt',o.published,'title',o.title,'topic',o.topic,
            'creativeFormat',CASE WHEN c.checked=v.format_observed_at THEN v.creative_format END,
            'thumbnailPath',o.thumbnail,'thumbnailUrl',o.cover_url,'moviePath',o.movie,
            'likes',o.likes,'comments',o.comments,'shares',o.shares,'views',o.views,
            'hashtags',json(CASE WHEN o.tags_known THEN (SELECT json_group_array(tag) FROM
                (SELECT tag FROM hashtag h WHERE (h.check_id,h.platform,h.post)=(o.check_id,o.platform,o.post) ORDER BY tag)) END))
            ORDER BY o.post)),
        json_group_array(o.post) FILTER (WHERE c.checked<v.format_observed_at)
        FROM account_check c JOIN active_observation o ON o.check_id=c.id
        JOIN video v ON (v.platform,v.post)=(o.platform,o.post)
        WHERE c.platform='youtube' AND (c.scope='post:'||o.post OR c.scope NOT LIKE 'post:%')
        GROUP BY c.id HAVING max(c.checked<v.format_observed_at)")?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        let digest: String = row.get(0)?;
        let mut check: Check = serde_json::from_str(&row.get::<_, String>(1)?)?;
        let overwritten: BTreeSet<String> = serde_json::from_str(&row.get::<_, String>(2)?)?;
        for format in ["YouTube Short", "YouTube Long-Form"] {
            for video in &mut check.videos {
                if overwritten.contains(&video.post_id) {
                    video.creative_format = Some(format.to_owned());
                }
            }
            if check_digest(&check)? == digest {
                for post in &overwritten {
                    remember_youtube_format(db, post, format, check.checked_at, false)?;
                }
                break;
            }
        }
    }
    Ok(())
}

fn youtube_style(format: &str, analysis: Option<&serde_json::Value>) -> bool {
    if matches!(format, "YouTube Short" | "YouTube Long-Form") { return false; }
    let lower = format.to_ascii_lowercase();
    analysis.and_then(|v| v["creativeFormat"].as_str()) == Some(format)
        || (!lower.contains("short") && !lower.contains("long"))
}

fn observe_format(db: &Connection, platform: &str, post: &str, format: &str, at: i64, confirmed: bool) -> Result<bool> {
    if platform == "youtube" && youtube_style(format, None) {
        db.execute("UPDATE video SET creative_style=?1 WHERE platform='youtube' AND post=?2 AND creative_style IS NULL",
            params![format, post])?;
        return Ok(false);
    }
    let changed = platform == "youtube" && matches!(format, "YouTube Short" | "YouTube Long-Form")
        && remember_youtube_format(db, post, format, at, confirmed)?;
    // Confirmed evidence outranks inferences. Within a confidence level prefer
    // the latest observation, then long-form on a tie. A NULL time protects a manual edit.
    db.execute("UPDATE video SET creative_format=?1,format_observed_at=?2,format_confirmed=?3
        WHERE platform=?4 AND post=?5 AND (creative_format IS NULL OR
            (?4='youtube' AND ?1 IN ('YouTube Short','YouTube Long-Form')
             AND creative_format IN ('YouTube Short','YouTube Long-Form') AND format_observed_at IS NOT NULL
             AND (?3,?2,?1='YouTube Long-Form') > (format_confirmed,format_observed_at,creative_format='YouTube Long-Form')))",
        params![format, at, confirmed, platform, post])?;
    Ok(changed)
}

fn replay_topics(db: &Connection, topic: &Option<String>) -> Result<Vec<Option<String>>> {
    let mut spellings = vec![topic.clone()];
    if let Some(raw) = topic {
        let canonical = topic_key(raw);
        // A pre-v24 topic deletion may already have erased the stored spelling.
        // Each candidate still has to match the complete original check digest.
        for spelling in [
            icu_normalizer::DecomposingNormalizerBorrowed::new_nfd().normalize(raw),
            icu_normalizer::ComposingNormalizerBorrowed::new_nfc().normalize(raw),
        ] {
            if spelling != raw.as_str() {
                spellings.push(Some(spelling.into_owned()));
            }
        }
        let mut stmt = db.prepare("SELECT alias FROM topic_export_alias WHERE term=?1")?;
        for alias in stmt.query_map([&canonical], |r| r.get::<_, String>(0))? {
            spellings.push(Some(alias?));
        }
        spellings.push(Some(canonical));
    }
    Ok(spellings)
}

// Schema 17 can leave a sealed rank with only its original check digest.
fn validate_recovery(
    db: &Connection,
    check: &Check,
    term: &str,
    scope: &str,
    session_key: &str,
) -> Result<Option<i64>> {
    let key = params![
        check.platform.as_str(),
        scope,
        check.checked_at,
        check.session_mode.as_str(),
        session_key
    ];
    let records = db
        .prepare(
            "SELECT handle,session_label,digest,digest_topic FROM window_recovery
        WHERE (platform,scope,checked,session_mode,session_key)=(?1,?2,?3,?4,?5)",
        )?
        .query_map(key, |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, Option<String>>(3)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if records.is_empty() {
        let missing = db
            .prepare(
                "SELECT 1 FROM unverifiable_window_entry
            WHERE (scope,checked,session_mode,session_key)=(?1,?2,?3,?4)",
            )?
            .exists(params![
                scope,
                check.checked_at,
                check.session_mode.as_str(),
                session_key
            ])?;
        ensure!(
            !missing,
            "original window check digest is unavailable or ambiguous; inspect marked history or restore a backup to verify this observation"
        );
        return Ok(None);
    }
    let mut candidate = check.clone();
    let mut spellings = replay_topics(db, &check.videos[0].topic)?;
    for (owner, label, digest, bound_topic) in records {
        if owner != check.creator && !placeholder_owner(&check.creator) {
            continue;
        }
        let original: Option<(i64, Option<String>)> = db.query_row(
            "SELECT c.id,o.topic FROM account_check c JOIN observation o ON c.id=o.check_id
             WHERE c.platform=?1 AND c.checked=?3 AND c.session_mode=?4 AND c.session_key=?5 AND c.digest=?6
             AND (c.scope=?2 OR c.scope='post:'||o.post) AND o.post=?7 ORDER BY c.id LIMIT 1",
            params![check.platform.as_str(),scope,check.checked_at,check.session_mode.as_str(),session_key,
                    digest,check.videos[0].post_id], |r| Ok((r.get(0)?,r.get(1)?))).optional()?;
        if let (Some((_, Some(raw))), Some(incoming)) = (&original, &check.videos[0].topic)
            && topic_key(raw) == topic_key(incoming) {
            spellings.push(Some(raw.clone()));
        }
        if let (Some(raw), Some(incoming)) = (&bound_topic, &check.videos[0].topic)
            && topic_key(raw) == topic_key(incoming) {
            spellings.push(Some(raw.clone()));
        }
        for topic in &spellings {
            candidate.videos[0].topic.clone_from(topic);
            for spelling in [&label, &check.session_label] {
                candidate.session_label.clone_from(spelling);
                if check_digest(&candidate)? == digest {
                    if spelling != &label || topic != &bound_topic {
                        db.execute("UPDATE window_recovery SET session_label=?1,digest_topic=?9 WHERE platform=?2 AND scope=?3
                            AND checked=?4 AND session_mode=?5 AND session_key=?6 AND handle=?7 AND digest=?8",
                            params![spelling,check.platform.as_str(),scope,check.checked_at,
                                check.session_mode.as_str(),session_key,owner,digest,topic])?;
                    }
                    return Ok(original.map(|(id, _)| id));
                }
                if label == check.session_label { break; }
            }
        }
    }
    bail!("different data already exists for the recovered {term} window check")
}

fn register_video_owner(tx: &Connection, platform_str: &str, post: &str, creator: &str) -> Result<()> {
    tx.execute(
        "INSERT OR IGNORE INTO video(platform,post,handle) VALUES (?,?,?)",
        params![platform_str, post, creator],
    )?;
    let owner: String = tx.query_row(
        "SELECT handle FROM video WHERE platform=?1 AND post=?2",
        params![platform_str, post],
        |r| r.get(0),
    )?;
    if owner != creator {
        let is_placeholder = placeholder_owner(&owner);
        let new_is_placeholder = placeholder_owner(creator);
        // A schema 19 deletion could leave only an archived observation holding the old owner.
        let retired_only = tx.prepare("SELECT 1 FROM observation WHERE platform=?1 AND post=?2
            AND check_id IN (SELECT check_id FROM superseded_window_check)
            AND NOT EXISTS (SELECT 1 FROM observation WHERE platform=?1 AND post=?2 AND check_id NOT IN (SELECT check_id FROM superseded_window_check))
            AND NOT EXISTS (SELECT 1 FROM playlist_entry WHERE platform=?1 AND post=?2)
            AND NOT EXISTS (SELECT 1 FROM rank_snapshot WHERE platform=?1 AND post=?2)
            AND NOT EXISTS (SELECT 1 FROM window_membership WHERE platform=?1 AND post=?2)")?
            .exists(params![platform_str, post])?;
        if retired_only || (is_placeholder && !new_is_placeholder) {
            tx.execute(
                "UPDATE video SET handle=?1 WHERE platform=?2 AND post=?3",
                params![creator, platform_str, post],
            )?;
        } else {
            ensure!(
                new_is_placeholder && !is_placeholder,
                "post {post} on {platform_str} already belongs to @{owner}"
            );
        }
    }
    Ok(())
}

fn placeholder_owner(owner: &str) -> bool {
    matches!(owner, "youtube_creator" | "youtube_shorts" | "unknown")
}

// Older clients filled absent fields before hashing. Only try that encoding for migrated
// checks, using evidence that existed before the original write in this session.
fn matches_legacy_window_input(
    db: &Connection,
    id: i64,
    raw: &Check,
    session: &str,
    original: &str,
) -> Result<bool> {
    let bound: Option<Option<String>> = db
        .query_row(
            "SELECT input_digest FROM legacy_window_input WHERE check_id=?1",
            [id],
            |r| r.get(0),
        )
        .optional()?;
    let Some(bound) = bound else {
        return Ok(false);
    };
    let raw_digest = check_digest(raw)?;
    if bound.as_ref() == Some(&raw_digest) || db.prepare_cached(
        "SELECT 1 FROM legacy_window_replay WHERE check_id=?1 AND digest=?2"
    )?.exists(params![id,raw_digest])? {
        return Ok(true);
    }
    let mut candidate = raw.clone();
    let v = &mut candidate.videos[0];
    let key = params![
        raw.platform.as_str(),
        v.post_id,
        session,
        raw.checked_at,
        id
    ];
    let history = " FROM observed_video o JOIN account_check c ON c.id=o.check_id
        WHERE o.platform=?1 AND o.post=?2 AND c.session_key=?3 AND c.checked<=?4 AND c.id<?5";
    let prior = format!("SELECT o.views,o.likes,o.comments,o.shares {history}
        ORDER BY (o.views IS NOT NULL OR o.likes IS NOT NULL OR o.comments IS NOT NULL OR o.shares IS NOT NULL) DESC,
        c.checked DESC,c.id DESC LIMIT 1");
    if let Some((views, likes, comments, shares)) = db
        .query_row(&prior, key, |r| {
            Ok((
                r.get::<_, Option<i64>>(0)?,
                r.get::<_, Option<i64>>(1)?,
                r.get::<_, Option<i64>>(2)?,
                r.get::<_, Option<i64>>(3)?,
            ))
        })
        .optional()?
    {
        v.views = v.views.or(views);
        v.likes = v.likes.or(likes);
        v.comments = v.comments.or(comments);
        v.shares = v.shares.or(shares);
    }
    let last = |field: &str| {
        format!(
            "SELECT o.{field} {history} AND o.{field} IS NOT NULL ORDER BY c.checked DESC,c.id DESC LIMIT 1"
        )
    };
    if v.title.is_none() {
        v.title = db
            .query_row(&last("title"), key, |r| r.get(0))
            .optional()?
            .or_else(|| Some(format!("Post {}", v.post_id)));
    }
    if v.published_at.is_none() {
        v.published_at = db
            .query_row(&last("published"), key, |r| r.get(0))
            .optional()?;
    }
    if v.thumbnail_url.is_none() {
        v.thumbnail_url = db.query_row("SELECT o.cover_url FROM observed_video o WHERE o.platform=?1 AND o.post=?2
            AND o.check_id<?3 AND o.cover_url IS NOT NULL ORDER BY o.checked DESC,o.check_id DESC LIMIT 1",
            params![raw.platform.as_str(),v.post_id,id], |r| r.get(0)).optional()?;
    }
    if v.hashtags.as_ref().is_none_or(Vec::is_empty) {
        let q = format!("SELECT tag FROM hashtag WHERE check_id=(SELECT c.id {history} AND o.tags_known
                         ORDER BY c.checked DESC,c.id DESC LIMIT 1) AND platform=?1 AND post=?2 ORDER BY tag");
        v.hashtags = Some(
            db.prepare(&q)?
                .query_map(key, |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?,
        );
    }
    if placeholder_owner(&candidate.creator) {
        let prior_owner = db.query_row("SELECT c.handle FROM observation o JOIN account_check c ON c.id=o.check_id
            WHERE o.platform=?1 AND o.post=?2 AND c.id<?3 AND c.handle NOT IN ('youtube_creator','youtube_shorts','unknown')
            ORDER BY c.id DESC LIMIT 1", params![raw.platform.as_str(),v.post_id,id], |r| r.get(0)).optional()?;
        if let Some(owner) = prior_owner {
            candidate.creator = owner;
        }
    }
    if check_digest(&candidate)? != original {
        return Ok(false);
    }
    db.execute(
        "INSERT OR IGNORE INTO legacy_window_replay(check_id,digest) VALUES (?2,?1)",
        params![raw_digest, id],
    )?;
    Ok(true)
}

fn store_normalized_check(tx: &Connection, normalized: NormalizedCheck, window: Option<(&str, &str)>) -> Result<(i64, bool)> {
    let NormalizedCheck {
        mut check,
        digest,
        scope,
    } = normalized;
    let platform = check.platform;
    let platform_str = platform.as_str();
    let session_key = session_identity(check.session_mode.as_str(), check.session_label.as_deref());
    let scope = if let Some((term, window)) = window {
        format!("{scope}:window:{}:{window}:{term}", window.len())
    } else { scope };
    if let Some((term, _)) = window
        && let Some(id) = validate_recovery(tx, &check, term, &scope, &session_key)? {
        return Ok((id, false));
    }
    let existing: Option<(i64, String, Option<String>)> = tx
        .query_row(
            "SELECT id,digest,session_label FROM account_check WHERE platform=?1 AND (handle=?2 OR ?7) AND checked=?3 AND scope=?4 AND session_mode=?5 AND session_key=?6 ORDER BY id LIMIT 1",
            params![platform_str, &check.creator, check.checked_at, &scope, check.session_mode.as_str(), &session_key, window.is_some()],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?;
    if let Some((id, old, original_label)) = existing {
        if old != digest {
            check.session_label = original_label;
            if window.is_some() {
                let incoming = check.videos[0].topic.clone();
                let bound: Option<String> = tx.query_row(
                    "SELECT topic FROM window_digest_topic WHERE check_id=?1", [id], |r| r.get(0)
                ).optional()?;
                let mut spellings = replay_topics(tx, &incoming)?;
                if let (Some(raw), Some(topic)) = (bound, &incoming) && topic_key(&raw) == topic_key(topic) {
                    spellings.insert(0, Some(raw));
                }
                for topic in spellings {
                    check.videos[0].topic = topic;
                    if check_digest(&check)? == old || matches_legacy_window_input(tx, id, &check, &session_key, &old)? {
                        if let Some(raw) = &check.videos[0].topic {
                            tx.execute("INSERT OR IGNORE INTO window_digest_topic VALUES (?1,?2)", params![id,raw])?;
                        }
                        return Ok((id, false));
                    }
                }
            }
            ensure!(old == check_digest(&check)?, "different data already exists for this creator, scope and check time");
        }
        if window.is_none() {
            for v in &check.videos {
                if let Some(format) = v.creative_format.as_deref().map(str::trim)
                    && matches!(format, "YouTube Short" | "YouTube Long-Form") && platform == Platform::Youtube {
                    observe_format(tx, platform_str, &v.post_id, format, check.checked_at, v.format_confirmed)?;
                }
            }
        }
        return Ok((id, false));
    }
    if let Some((term, _)) = window {
        let legacy_scope = format!("post:{}", check.videos[0].post_id);
        let legacy = tx.query_row(
            "SELECT c.id,c.digest,c.session_label,o.topic FROM account_check c JOIN observation o ON o.check_id=c.id
             WHERE c.platform=?1 AND c.handle=?2 AND c.checked=?3 AND c.scope=?4 AND c.session_mode=?5
             AND c.session_key=?6 AND o.post=?7",
            params![platform_str,&check.creator,check.checked_at,legacy_scope,check.session_mode.as_str(),session_key,check.videos[0].post_id],
            |r| Ok((r.get::<_,i64>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?,r.get::<_,Option<String>>(3)?)),
        ).optional()?;
        if let Some((id, original_digest, label, original_topic)) = legacy {
            let mut candidate = check.clone();
            candidate.session_label = label;
            if let (Some(raw), Some(incoming)) = (&original_topic, &candidate.videos[0].topic)
                && topic_key(raw) == topic_key(incoming) {
                candidate.videos[0].topic = original_topic;
            }
            let candidate_digest = check_digest(&candidate)?;
            if original_digest == digest || original_digest == candidate_digest {
                // The original remains a single-post check. Bind its digest to the window for future retries.
                let bound = if original_digest == digest { &check } else { &candidate };
                tx.execute("INSERT OR IGNORE INTO window_recovery(term,platform,scope,checked,session_mode,session_key,handle,session_label,digest,digest_topic)
                    SELECT ?1,platform,?2,checked,session_mode,session_key,handle,?4,digest,?5
                    FROM account_check WHERE id=?3", params![term,scope,id,bound.session_label,bound.videos[0].topic])?;
                return Ok((id, false));
            }
        }
    }
    let mut owner = check.creator.clone();
    if window.is_some() && placeholder_owner(&owner) {
        let post = &check.videos[0].post_id;
        if platform == Platform::Youtube { legacy_prune::seed_archived_owner(tx, post)?; }
        let known = tx.query_row("SELECT handle FROM video WHERE platform=?1 AND post=?2",
            params![platform_str,post], |r| r.get::<_,String>(0)).optional()?;
        if let Some(known) = known && !placeholder_owner(&known) { owner = known; }
    }
    ensure_creator_account(tx, platform, &owner, None, None,
        if check.single_post { TrackingOnEnsure::Preserve } else { TrackingOnEnsure::Track })?;
    let session_label = check
        .session_label
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let digest = if check.session_label != session_label {
        check.session_label.clone_from(&session_label);
        check_digest(&check)?
    } else { digest };
    tx.execute(
        "INSERT INTO account_check(platform,handle,checked,scope,status,reason,source,digest,session_mode,session_label,session_key) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
        params![
            platform_str,
            &owner,
            check.checked_at,
            &scope,
            check.status.text(),
            check.reason,
            check.source,
            digest,
            check.session_mode.as_str(),
            session_label,
            session_key
        ],
    )?;
    let id = tx.last_insert_rowid();
    if window.is_some() && let Some(topic) = &check.videos[0].topic {
        tx.execute("INSERT INTO window_digest_topic VALUES (?1,?2)", params![id,topic])?;
    }
    for mut v in check.videos {
        // The digest preserves the input spelling. File consumers use the acquired location.
        for path in [&mut v.movie_path, &mut v.thumbnail_path].into_iter().flatten() {
            if let Some(location) = media::file_location(path) {
                *path = location;
            }
        }
        if platform == Platform::Youtube {
            legacy_prune::seed_archived_owner(tx, &v.post_id)?;
        }
        register_video_owner(tx, platform_str, &v.post_id, &owner)?;
        if let Some(format) = v.creative_format.as_deref().map(str::trim).filter(|s| !s.is_empty())
            && (platform != Platform::Youtube || window.is_none() || !matches!(format, "YouTube Short" | "YouTube Long-Form")) {
            observe_format(tx, platform_str, &v.post_id, format, check.checked_at, v.format_confirmed)?;
        }
        tx.execute(
            "INSERT INTO observation(check_id,platform,post,published,title,topic,thumbnail,cover_url,movie,tags_known,likes,comments,shares,views) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            params![
                id,
                platform_str,
                &v.post_id,
                v.published_at,
                v.title,
                v.topic,
                v.thumbnail_path.as_deref().map(Path::to_string_lossy),
                v.thumbnail_url,
                v.movie_path.as_deref().map(Path::to_string_lossy),
                v.hashtags.is_some(),
                v.likes,
                v.comments,
                v.shares,
                v.views
            ],
        )?;
        if v.movie_path.is_some() || v.thumbnail_path.is_some() {
            let root = playlist::selected_root(tx)?;
            if v.movie_path.is_some() {
                let current: Option<String> = tx.prepare_cached(&format!(
                    "SELECT {} FROM video v WHERE v.platform=?1 AND v.post=?2", media::LIBRARY_MOVIE
                ))?.query_row(params![platform_str, v.post_id], |r| r.get(0))?;
                if current.as_deref().is_some_and(|p| Path::new(p).is_file()) {
                    media::retire_discoveries(tx, platform_str, &v.post_id)?;
                }
            }
            if let Some(path) = v.movie_path.as_deref() {
                media::remember_movie(tx, &root, platform_str, &v.post_id, path)?;
            }
            if let Some(path) = v.thumbnail_path.as_deref() {
                media::remember_thumbnail(tx, &root, platform_str, &v.post_id, path)?;
            }
        }
        for tag in v.hashtags.unwrap_or_default() {
            tx.execute(
                "INSERT INTO hashtag VALUES (?,?,?,?)",
                params![id, platform_str, &v.post_id, tag],
            )?;
        }
    }
    Ok((id, true))
}

fn migrate_v15(tx: &Connection) -> Result<()> {
    tx.execute_batch(include_str!("migrate_v15.sql"))?;
    let stale = {
        let mut stmt = tx.prepare(
            "SELECT m.term,m.window,m.session_mode,m.session_label,m.platform,m.post,
            t.last_pruned_at,v.favorite FROM window_membership m JOIN complete_windows t
            USING(term,window,session_mode,session_label) JOIN video v USING(platform,post)
            WHERE m.first_seen_at<t.last_pruned_at AND NOT EXISTS (SELECT 1 FROM rank_snapshot r
              WHERE (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at)=
              (m.term,m.window,m.session_mode,m.session_label,m.platform,m.post,t.last_pruned_at))",
        )?;
        stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, i64>(6)?,
                r.get::<_, bool>(7)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?
    };
    for (term, window, mode, label, platform, id, at, favorite) in stale {
        let post = WindowPost {
            term: &term,
            window: &window,
            mode: &mode,
            label: &label,
            platform: &platform,
            post: &id,
        };
        if favorite {
            post.record_drop(tx, at)?;
            post.reconcile(tx, at)?;
        } else {
            post.prune(tx, at, false)?;
        }
    }
    tx.execute_batch("DROP TABLE complete_windows;
        DELETE FROM window_removal WHERE NOT EXISTS (SELECT 1 FROM video v WHERE v.platform=window_removal.platform AND v.post=window_removal.post);
        DELETE FROM favorite_drop WHERE NOT EXISTS (SELECT 1 FROM video v WHERE v.platform=favorite_drop.platform AND v.post=favorite_drop.post);
        DELETE FROM account_check WHERE scope LIKE 'post:%' AND NOT EXISTS (SELECT 1 FROM observation o WHERE o.check_id=account_check.id);
        PRAGMA user_version=15;")?;
    ensure!(
        !tx.prepare("PRAGMA foreign_key_check")?.exists([])?,
        "catalog migration left broken references"
    );
    Ok(())
}

fn migrate_v16(tx: &Connection) -> Result<()> {
    // v15 admitted multiple partial owners for one position. Retain its first stored
    // assignment and preserve all observations, including those from the rejected ranks.
    tx.execute_batch("CREATE TEMP TABLE conflicting_rank AS
        SELECT * FROM (SELECT r.rowid AS row_id,r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at,
            ROW_NUMBER() OVER (PARTITION BY r.term,r.window,r.session_mode,r.session_label,r.scraped_at,r.rank ORDER BY r.rowid) AS ordinal
            FROM rank_snapshot r WHERE NOT EXISTS (SELECT 1 FROM favorite_drop d WHERE
                (d.term,d.window,d.session_mode,d.session_label,d.platform,d.post,d.dropped_at)=
                (r.term,r.window,r.session_mode,r.session_label,r.platform,r.post,r.scraped_at))) WHERE ordinal>1;
        DELETE FROM rank_snapshot WHERE rowid IN (SELECT row_id FROM conflicting_rank);")?;
    let mut affected = tx.prepare("SELECT term,window,session_mode,session_label,platform,post,MAX(scraped_at)
        FROM conflicting_rank JOIN window_membership USING(term,window,session_mode,session_label,platform,post)
        GROUP BY term,window,session_mode,session_label,platform,post")?;
    for row in affected
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, i64>(6)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?
    {
        let (term, window, mode, label, platform, post, at) = row;
        WindowPost {
            term: &term,
            window: &window,
            mode: &mode,
            label: &label,
            platform: &platform,
            post: &post,
        }
        .reconcile(tx, at)?;
    }
    drop(affected);
    tx.execute_batch("DROP TABLE conflicting_rank;")?;
    tx.execute_batch(include_str!("migrate_v16.sql"))?;
    Ok(())
}

fn connect(path: &Path) -> Result<Connection> {
    if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(parent)?;
    }
    let mut db = Connection::open(path)?;
    db.busy_timeout(Duration::from_secs(5))?;
    db.create_scalar_function("catalog_blank_note", 1, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        Ok(ctx.get::<Option<String>>(0)?.is_none_or(|text| text.trim().is_empty()))
    })?;
    db.create_scalar_function("catalog_media_path", 1, rusqlite::functions::FunctionFlags::SQLITE_UTF8, |ctx| {
        Ok(ctx.get::<Option<String>>(0)?.map(|raw| media::file_location(Path::new(&raw))
            .and_then(|path| path.into_os_string().into_string().ok()).unwrap_or(raw)))
    })?;
    db.create_scalar_function("catalog_session_key", 2, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        Ok(session_identity(&ctx.get::<String>(0)?, ctx.get::<Option<String>>(1)?.as_deref()))
    })?;
    db.create_scalar_function("catalog_term", 1, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        Ok(topic_key(&ctx.get::<Option<String>>(0)?.unwrap_or_default()))
    })?;
    db.create_scalar_function("catalog_hashtag", 1, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        let tag = ctx.get_raw(0).as_str().ok().and_then(normalized_hashtag);
        Ok(tag.map(|tag| icu_normalizer::ComposingNormalizerBorrowed::new_nfc().normalize(&tag).into_owned()))
    })?;
    db.create_scalar_function(
        "legacy_term",
        1,
        rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| Ok(ctx.get::<Option<String>>(0)?.unwrap_or_default().trim().to_lowercase()),
    )?;
    db.create_scalar_function("catalog_export_term", 1, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        let term = topic_key(&ctx.get::<Option<String>>(0)?.unwrap_or_default());
        Ok(if term.is_empty() { "uncategorized".to_owned() } else { term })
    })?;
    db.create_scalar_function("catalog_window", 5, rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC, |ctx| {
        let platform: String = ctx.get(0)?;
        Ok(if platform == "tiktok" { "tiktok" } else if is_youtube_short_row(
            ctx.get::<Option<String>>(1)?.as_deref(), &ctx.get::<Option<String>>(2)?.unwrap_or_default(), ctx.get(3)?,
            ctx.get::<Option<String>>(4)?.as_deref()) { "youtube_shorts" } else { "youtube_long" })
    })?;
    // SQLite table rebuilds require FK enforcement disabled outside the migration transaction.
    db.pragma_update(None, "foreign_keys", false)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let app: i64 = tx.query_row("PRAGMA application_id", [], |r| r.get(0))?;
    let version: i64 = tx.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if app == 0 && version == 0 {
        let empty: bool = tx.query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM sqlite_master WHERE name NOT LIKE 'sqlite_%')",
            [],
            |r| r.get(0),
        )?;
        ensure!(empty, "selected database already contains other tables");
        tx.execute_batch(include_str!("schema.sql"))?;
    } else if app == CREATOR_DB_APP_ID && (1..=37).contains(&version) {
        if version < 2 {
            tx.execute_batch(
                "ALTER TABLE account_check ADD COLUMN session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated'));
                 ALTER TABLE account_check ADD COLUMN session_label TEXT;
                 DROP VIEW IF EXISTS observed_video;
                 CREATE VIEW observed_video AS
                 SELECT o.*, c.checked, c.session_mode, c.session_label FROM observation o JOIN account_check c ON c.id = o.check_id;
                 CREATE TABLE niche_suggestion_v2 (
                     platform TEXT NOT NULL DEFAULT 'tiktok',
                     query TEXT NOT NULL,
                     session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
                     session_label TEXT,
                     suggestion TEXT NOT NULL,
                     position INTEGER NOT NULL,
                     scraped_at INTEGER NOT NULL,
                     PRIMARY KEY(platform, query, session_mode, suggestion)
                 );
                 INSERT INTO niche_suggestion_v2(platform,query,session_mode,session_label,suggestion,position,scraped_at)
                 SELECT platform,query,'anonymous',NULL,suggestion,position,scraped_at FROM niche_suggestion;
                 DROP TABLE niche_suggestion;
                 ALTER TABLE niche_suggestion_v2 RENAME TO niche_suggestion;
                 CREATE TABLE niche_creator_v2 (
                     platform TEXT NOT NULL DEFAULT 'tiktok',
                     query TEXT NOT NULL,
                     session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
                     session_label TEXT,
                     handle TEXT NOT NULL,
                     display_name TEXT,
                     followers TEXT,
                     bio TEXT,
                     position INTEGER NOT NULL,
                     scraped_at INTEGER NOT NULL,
                     PRIMARY KEY(platform, query, session_mode, handle)
                 );
                 INSERT INTO niche_creator_v2(platform,query,session_mode,session_label,handle,display_name,followers,bio,position,scraped_at)
                 SELECT platform,query,'anonymous',NULL,handle,display_name,followers,bio,position,scraped_at FROM niche_creator;
                 DROP TABLE niche_creator;
                 ALTER TABLE niche_creator_v2 RENAME TO niche_creator;
                 PRAGMA user_version = 2;",
            )?;
        }
        if version < 3 {
            tx.execute_batch(
                "ALTER TABLE creator ADD COLUMN outreach_status TEXT NOT NULL DEFAULT 'prospect' CHECK(outreach_status IN ('prospect','contacted','negotiating','active','passed'));
                 ALTER TABLE creator ADD COLUMN outreach_notes TEXT;
                 ALTER TABLE video ADD COLUMN brand TEXT;
                 ALTER TABLE video ADD COLUMN creative_format TEXT;
                 ALTER TABLE video ADD COLUMN hook_type TEXT;
                 ALTER TABLE video ADD COLUMN cta_text TEXT;
                 ALTER TABLE video ADD COLUMN deconstruction_json TEXT;
                 CREATE TABLE IF NOT EXISTS video_comment (
                     platform TEXT NOT NULL,
                     post TEXT NOT NULL,
                     comment_id TEXT NOT NULL,
                     author TEXT,
                     text TEXT NOT NULL,
                     likes INTEGER CHECK(likes >= 0),
                     scraped_at INTEGER NOT NULL,
                     PRIMARY KEY(platform, post, comment_id),
                     FOREIGN KEY(platform, post) REFERENCES video(platform, post)
                 );
                 CREATE INDEX IF NOT EXISTS video_comment_by_post ON video_comment(platform, post, likes DESC);
                 PRAGMA user_version = 3;",
            )?;
        }
        if version < 4 {
            tx.execute_batch(
                "ALTER TABLE creator ADD COLUMN tracked INTEGER NOT NULL DEFAULT 1 CHECK(tracked IN (0, 1));
                 UPDATE creator SET tracked = 0
                 WHERE outreach_status = 'prospect'
                   AND outreach_notes IS NULL
                   AND EXISTS (
                       SELECT 1 FROM creator_account a
                       JOIN account_check c ON c.platform = a.platform AND c.handle = a.handle
                       WHERE a.creator_id = creator.id
                   )
                   AND NOT EXISTS (
                       SELECT 1 FROM creator_account a
                       JOIN account_check c ON c.platform = a.platform AND c.handle = a.handle
                       WHERE a.creator_id = creator.id AND c.scope NOT LIKE 'post:%'
                   );
                 PRAGMA user_version = 4;",
            )?;
        }
        if version < 5 {
            tx.execute_batch(
                "ALTER TABLE creator ADD COLUMN track_content INTEGER NOT NULL DEFAULT 0 CHECK(track_content IN (0, 1));
                 ALTER TABLE creator ADD COLUMN track_ads INTEGER NOT NULL DEFAULT 0 CHECK(track_ads IN (0, 1));
                 UPDATE creator SET track_content = tracked, track_ads = tracked;
                 PRAGMA user_version = 5;",
            )?;
        }
        if version < 6 {
            tx.execute_batch(
                "ALTER TABLE creator_account ADD COLUMN follower_count INTEGER CHECK(follower_count >= 0);
                 PRAGMA user_version = 6;",
            )?;
        }
        if version < 7 {
            tx.execute_batch(
                "ALTER TABLE video ADD COLUMN ad_override INTEGER CHECK(ad_override IN (0, 1));
                 CREATE TABLE IF NOT EXISTS topic_state (
                     term TEXT PRIMARY KEY,
                     status TEXT NOT NULL CHECK(status IN ('saved', 'archived')),
                     updated_at INTEGER NOT NULL
                 );
                 PRAGMA user_version = 7;",
            )?;
        }
        if version < 8 {
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS opportunity_keyword (
                     term TEXT NOT NULL,
                     category TEXT NOT NULL CHECK(category IN ('frustration', 'request', 'mention')),
                     phrase TEXT NOT NULL,
                     created_at INTEGER NOT NULL,
                     PRIMARY KEY(term, category, phrase)
                 );
                 PRAGMA user_version = 8;",
            )?;
        }
        if version < 9 {
            tx.execute_batch(
                "ALTER TABLE video ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0 CHECK(favorite IN (0, 1));
                 CREATE TABLE IF NOT EXISTS rank_snapshot (
                     term TEXT NOT NULL,
                     window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
                     platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
                     post TEXT NOT NULL,
                     scraped_at INTEGER NOT NULL,
                     rank INTEGER NOT NULL CHECK(rank >= 1 AND rank <= 100),
                     PRIMARY KEY(term, window, platform, post, scraped_at),
                     FOREIGN KEY(platform, post) REFERENCES video(platform, post)
                 );
                 CREATE INDEX IF NOT EXISTS rank_snapshot_by_post ON rank_snapshot(platform, post, scraped_at);
                 CREATE INDEX IF NOT EXISTS rank_snapshot_by_window ON rank_snapshot(term, window, scraped_at DESC);
                 CREATE TABLE IF NOT EXISTS window_membership (
                     term TEXT NOT NULL,
                     window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
                     platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
                     post TEXT NOT NULL,
                     status TEXT NOT NULL CHECK(status IN ('top50', 'top100', 'dropped')),
                     current_rank INTEGER CHECK(current_rank >= 1 AND current_rank <= 100),
                     first_seen_at INTEGER NOT NULL,
                     last_seen_at INTEGER NOT NULL,
                     PRIMARY KEY(term, window, platform, post),
                     FOREIGN KEY(platform, post) REFERENCES video(platform, post)
                 );
                 CREATE INDEX IF NOT EXISTS window_membership_lookup ON window_membership(term, window, status, current_rank);
                 PRAGMA user_version = 9;",
            )?;
        }
        if version < 10 {
            tx.execute_batch(
                "CREATE TABLE rank_snapshot_v10 (
                     term TEXT NOT NULL,
                     window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
                     session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
                     session_label TEXT NOT NULL DEFAULT '',
                     platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
                     post TEXT NOT NULL,
                     scraped_at INTEGER NOT NULL,
                     rank INTEGER NOT NULL CHECK(rank >= 1 AND rank <= 100),
                     PRIMARY KEY(term, window, session_mode, session_label, platform, post, scraped_at),
                     FOREIGN KEY(platform, post) REFERENCES video(platform, post)
                 );
                 INSERT INTO rank_snapshot_v10(term, window, session_mode, session_label, platform, post, scraped_at, rank)
                 SELECT r.term, r.window,
                     COALESCE((SELECT ov.session_mode FROM observed_video ov WHERE ov.platform=r.platform AND ov.post=r.post ORDER BY ov.checked DESC, ov.check_id DESC LIMIT 1), 'anonymous'),
                     COALESCE((SELECT ov.session_label FROM observed_video ov WHERE ov.platform=r.platform AND ov.post=r.post ORDER BY ov.checked DESC, ov.check_id DESC LIMIT 1), ''),
                     r.platform, r.post, r.scraped_at, r.rank
                 FROM rank_snapshot r;
                 DROP TABLE rank_snapshot;
                 ALTER TABLE rank_snapshot_v10 RENAME TO rank_snapshot;
                 CREATE INDEX IF NOT EXISTS rank_snapshot_by_post ON rank_snapshot(platform, post, scraped_at);
                 CREATE INDEX IF NOT EXISTS rank_snapshot_by_window ON rank_snapshot(term, window, session_mode, session_label, scraped_at DESC);

                 CREATE TABLE window_membership_v10 (
                     term TEXT NOT NULL,
                     window TEXT NOT NULL CHECK(window IN ('tiktok', 'youtube_shorts', 'youtube_long')),
                     session_mode TEXT NOT NULL DEFAULT 'anonymous' CHECK(session_mode IN ('anonymous','authenticated')),
                     session_label TEXT NOT NULL DEFAULT '',
                     platform TEXT NOT NULL CHECK(platform IN ('tiktok', 'youtube')),
                     post TEXT NOT NULL,
                     status TEXT NOT NULL CHECK(status IN ('top50', 'top100', 'dropped')),
                     current_rank INTEGER CHECK(current_rank >= 1 AND current_rank <= 100),
                     first_seen_at INTEGER NOT NULL,
                     last_seen_at INTEGER NOT NULL,
                     PRIMARY KEY(term, window, session_mode, session_label, platform, post),
                     FOREIGN KEY(platform, post) REFERENCES video(platform, post)
                 );
                 INSERT INTO window_membership_v10(term, window, session_mode, session_label, platform, post, status, current_rank, first_seen_at, last_seen_at)
                 SELECT w.term, w.window,
                     COALESCE((SELECT ov.session_mode FROM observed_video ov WHERE ov.platform=w.platform AND ov.post=w.post ORDER BY ov.checked DESC, ov.check_id DESC LIMIT 1), 'anonymous'),
                     COALESCE((SELECT ov.session_label FROM observed_video ov WHERE ov.platform=w.platform AND ov.post=w.post ORDER BY ov.checked DESC, ov.check_id DESC LIMIT 1), ''),
                     w.platform, w.post, w.status, w.current_rank, w.first_seen_at, w.last_seen_at
                 FROM window_membership w;
                 DROP TABLE window_membership;
                 ALTER TABLE window_membership_v10 RENAME TO window_membership;
                 CREATE INDEX IF NOT EXISTS window_membership_lookup ON window_membership(term, window, session_mode, session_label, status, current_rank);
                 PRAGMA user_version = 10;",
            )?;
        }
        if version < 11 {
            let rows: Vec<(String, String, String, String)> = {
                let mut stmt = tx.prepare("SELECT platform, post, comment_id, text FROM video_comment")?;
                stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
                    .collect::<rusqlite::Result<Vec<_>>>()?
            };
            for (platform, post, comment_id, text) in rows {
                if is_internal_comment_key(&text) {
                    tx.execute(
                        "DELETE FROM video_comment WHERE platform=?1 AND post=?2 AND comment_id=?3",
                        params![platform, post, comment_id],
                    )?;
                }
            }
            tx.execute_batch("PRAGMA user_version = 11;")?;
        }
        if version < 12 {
            tx.execute_batch(include_str!("migrate_v12.sql"))?;
        }
    } else {
        bail!(
            "unsupported catalog database (app_id={app}, schema version={version}); use a fresh creators.sqlite3 database"
        );
    }
    if version < 13 {
        tx.execute_batch(include_str!("migrate_v13.sql"))?;
        ensure!(!tx.prepare("PRAGMA foreign_key_check")?.exists([])?, "catalog migration left broken references");
    }
    if version < 14 {
        tx.execute_batch(include_str!("migrate_v14.sql"))?;
        ensure!(!tx.prepare("PRAGMA foreign_key_check")?.exists([])?, "catalog migration left broken references");
    }
    // Pruning during both upgrades and normal sync suppresses stale lesson imports.
    if version < 16 {
        tx.execute_batch("CREATE TABLE IF NOT EXISTS disk_import_exclusion (
            platform TEXT NOT NULL, post TEXT NOT NULL, PRIMARY KEY(platform,post)
        ) WITHOUT ROWID;")?;
    }
    if version < 21 {
        tx.execute_batch(include_str!("active_observation.sql"))?;
    }
    if version < 15 {
        migrate_v15(&tx)?;
    }
    if version < 16 {
        migrate_v16(&tx)?;
    }
    tx.commit()?;
    db.pragma_update(None, "foreign_keys", true)?;
    if version < 37 {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let prior: i64 = tx.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if prior < 20 {
            tx.execute_batch(include_str!("migrate_v19.sql"))?;
            tx.execute_batch("CREATE TABLE IF NOT EXISTS managed_media_file (
                platform TEXT NOT NULL, post TEXT NOT NULL, path TEXT NOT NULL, root TEXT NOT NULL, discovered INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(platform,post,path), FOREIGN KEY(platform,post) REFERENCES video ON DELETE CASCADE
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS window_check_review (
                check_id INTEGER PRIMARY KEY REFERENCES account_check(id) ON DELETE CASCADE
            );")?;
            if prior < 19 { topic_migration::migrate(&tx)?; }
        }
        if prior < 21 {
            if (17..=20).contains(&prior) {
                tx.execute_batch(include_str!("repair_merged_checks.sql"))?;
            }
            tx.execute_batch(include_str!("recover_rank_bindings.sql"))?;
            tx.execute_batch(include_str!("migrate_v20.sql"))?;
            media::upgrade_ownership(&tx, prior)?;
        }
        if prior < 22 {
            media::upgrade_cleanup(&tx)?;
        }
        if prior < 23 {
            if !tx.prepare("SELECT 1 FROM pragma_table_info('video') WHERE name='format_observed_at'")?.exists([])? {
                tx.execute_batch(include_str!("migrate_v23.sql"))?;
            }
            media::remember_deferred_identities(&tx)?;
            tx.execute_batch("PRAGMA user_version=23;")?;
        }
        if prior < 24 {
            if !tx.prepare("SELECT 1 FROM pragma_table_info('window_recovery') WHERE name='digest_topic'")?.exists([])? {
                tx.execute_batch("ALTER TABLE window_recovery ADD COLUMN digest_topic TEXT;")?;
            }
            tx.execute_batch(include_str!("migrate_v24.sql"))?;
            let selected = playlist::selected_root(&tx)?;
            if selected.is_dir() {
                media::adopt_overlapping_claims(&tx, &selected)?;
            }
        }
        if prior < 25 {
            tx.execute_batch(include_str!("migrate_v25.sql"))?;
        }
        if prior < 26 {
            recover_check_formats(&tx)?;
            tx.execute_batch(include_str!("migrate_v26.sql"))?;
        }
        if prior < 27 {
            if !tx.prepare("SELECT 1 FROM pragma_table_info('pending_movie_publication') WHERE name='source_identity'")?.exists([])? {
                tx.execute_batch("ALTER TABLE pending_movie_publication ADD COLUMN source_identity TEXT;")?;
            }
            tx.execute_batch("PRAGMA user_version=27;")?;
        }
        if prior < 28 {
            if !tx.prepare("SELECT 1 FROM pragma_table_info('pending_movie_publication') WHERE name='organizer_root'")?.exists([])? {
                tx.execute_batch("ALTER TABLE pending_movie_publication ADD COLUMN organizer_root TEXT;
                    ALTER TABLE pending_movie_publication ADD COLUMN organizer_term TEXT;")?;
            }
            tx.execute_batch(include_str!("migrate_v28.sql"))?;
        }
        if prior < 29 {
            tx.execute_batch(include_str!("migrate_v29.sql"))?;
        }
        if prior < 30 {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS legacy_window_input (
                check_id INTEGER PRIMARY KEY REFERENCES account_check(id) ON DELETE CASCADE, input_digest TEXT);
                INSERT OR IGNORE INTO legacy_window_input(check_id) SELECT id FROM account_check WHERE scope LIKE 'post:%:window:%';
                PRAGMA user_version=30;")?;
        }
        if prior < 31 {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS legacy_window_replay (
                check_id INTEGER NOT NULL REFERENCES account_check(id) ON DELETE CASCADE, digest TEXT NOT NULL,
                PRIMARY KEY(check_id,digest)) WITHOUT ROWID;
                PRAGMA user_version=31;")?;
        }
        if prior < 32 {
            for table in ["video", "pruned_video"] {
                if !tx.prepare(&format!("SELECT 1 FROM pragma_table_info('{table}') WHERE name='creative_style'"))?.exists([])? {
                    tx.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN creative_style TEXT;"))?;
                }
            }
            tx.execute_batch(include_str!("migrate_v32.sql"))?;
        }
        if prior < 33 { tx.execute_batch(include_str!("migrate_v33.sql"))?; }
        if prior < 34 { tx.execute_batch(include_str!("migrate_v34.sql"))?; }
        if prior < 35 { tx.execute_batch(include_str!("migrate_v35.sql"))?; }
        if prior < 36 {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS legacy_topic_import_exclusion (
                term_digest BLOB PRIMARY KEY
            ) WITHOUT ROWID;
            PRAGMA user_version=36;")?;
        }
        if prior < 37 {
            if !tx.prepare("SELECT 1 FROM pragma_table_info('legacy_topic_import_exclusion') WHERE name='revision'")?.exists([])? {
                tx.execute_batch("ALTER TABLE legacy_topic_import_exclusion ADD COLUMN revision TEXT NOT NULL DEFAULT '';")?;
            }
            tx.execute_batch("PRAGMA user_version=37;")?;
        }
        tx.commit()?;
    }
    if media::configured(&db)?.is_none() {
        let root = playlist::selected_root(&db)?;
        if root.is_dir() {
            db.execute("INSERT OR IGNORE INTO used_default_media_root(path) VALUES (?1)", [root.to_str()])?;
        }
    }
    Ok(db)
}

pub fn run(args: CatalogArgs) -> Result<()> {
    let path = match args.database {
        Some(path) => path,
        None => PathBuf::from(std::env::var_os("HOME").context("specify --database")?)
            .join("Library/Application Support/SMAnalysis/creators.sqlite3"),
    };
    let mut db = connect(&path)?;
    match args.command {
        CatalogCommand::MediaFolder { folder } => {
            media::configure(&mut db, &path, &folder)?;
            let error = finish_catalog_publication(&mut db).err().map(|e| e.to_string());
            println!("{}", serde_json::json!({"publicationError":error}));
        }
        CatalogCommand::ImportPlaylist { url, report } => {
            let id = playlist::import(&mut db, &path, &url)?;
            let index = playlist::index(&mut db, &path, &id).context("writing its offline index");
            let exports = publish_pending_exports(&mut db).context("writing its hashtag exports");
            let publication = match (index, exports) {
                (Err(index), Err(exports)) => Err(anyhow::anyhow!("{index:#}; {exports:#}")),
                (index, exports) => index.and(exports),
            }.context("playlist stored");
            if report {
                let warning = publication.err().map(|error| format!("{error:#}"));
                println!("{}", serde_json::json!({"id":id,"publicationError":warning}));
            } else {
                publication?;
                println!("{}", serde_json::to_string(&id)?);
            }
        }
        CatalogCommand::Download {
            playlist_id,
            post_id,
            report,
        } => {
            playlist::download(&mut db, &path, &playlist_id, &post_id)?;
            let publication = playlist::index(&mut db, &path, &playlist_id)
                .context("movie saved; updating its offline index");
            if report {
                let warning = publication.err().map(|error| format!("{error:#}"));
                println!("{}", serde_json::json!({"publicationError":warning}));
            } else {
                publication?;
            }
        }
        CatalogCommand::DownloadUrl {
            url,
            cookie,
            cookie_file,
            session_label,
            report,
            handle,
            topic,
            ad,
            content,
        } => {
            ensure!(session_label.is_none() || cookie_file.is_some() || cookie.is_some(),
                "a session label requires download credentials");
            let bucket = MediaBucket::from_flags(ad, content);
            let ad_override = bucket.as_ad_override();
            let saved = if let Some(link) = playlist::parse_youtube_url(&url) {
                ensure!(session_label.is_none() || cookie_file.is_some(),
                    "a named YouTube download requires --cookie-file");
                playlist::download_youtube_url(
                    &mut db,
                    &path,
                    link,
                    cookie_file.as_deref(),
                    topic.as_deref(),
                    handle.as_deref(),
                    ad_override,
                    session_label.as_deref(),
                )?
            } else {
                let link = playlist::parse_post_url(&url).context("expected a TikTok or YouTube post URL")?;
                let cookie = match (cookie, cookie_file) {
                    (Some(value), None) => value,
                    (None, Some(file)) => cookies::read(&file)?,
                    (None, None) => bail!("provide --cookie or --cookie-file for TikTok downloads"),
                    (Some(_), Some(_)) => bail!("pass either --cookie or --cookie-file, not both"),
                };
                playlist::download_url(
                    &mut db,
                    &path,
                    link,
                    &cookie,
                    topic.as_deref(),
                    ad_override,
                    session_label.as_deref(),
                )?
            };
            let publication = publish_pending_exports(&mut db);
            if report {
                let warning = publication.err().map(|error| format!("{error:#}"));
                println!("{}", serde_json::json!({"savedPath": saved, "publicationError": warning}));
            } else {
                publication?;
                println!("{}", saved.display());
            }
        }
        CatalogCommand::ExportHashtags { term, platform } => {
            let root = playlist::export_root(&db)?.context("no media folder available")?;
            playlist::write_all_hashtag_metrics_for_topic(&mut db, &root, &term, platform.as_str())?;
        }
        CatalogCommand::OrganizeMedia => {
            let moved = playlist::organize_media(&mut db, &path)?;
            println!(
                "Migrated {moved} video(s) into <search_term>/<creator>/<platform>/{{Content,Ads}} and refreshed hashtags.json files."
            );
        }
        CatalogCommand::Track {
            handle: raw,
            platform,
            creator,
            name,
        } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            ensure_creator_account(&tx, platform, &raw, creator.as_deref(), name.as_deref(), TrackingOnEnsure::Track)?;
            tx.commit()?;
        }
        CatalogCommand::SetTracking { handle: raw, creator_id, content, ads, platform } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let cid = match (creator_id, raw) {
                (Some(id), None) => id,
                (None, Some(raw)) => ensure_creator_account(&tx, platform, &raw, None, None, TrackingOnEnsure::Preserve)?.0,
                _ => bail!("select one creator ID or account handle"),
            };
            let updated = tx.execute(
                "UPDATE creator SET track_content=COALESCE(?1,track_content), track_ads=COALESCE(?2,track_ads),
                    tracked=(COALESCE(?1,track_content) OR COALESCE(?2,track_ads)) WHERE id=?3",
                params![content, ads, cid],
            )?;
            ensure!(updated == 1, "unknown creator ID: {cid}");
            tx.commit()?;
        }
        CatalogCommand::SetFollowers {
            handle: raw,
            platform,
            followers,
        } => {
            ensure!(followers >= 0, "followers must be nonnegative");
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let (_, h) = ensure_creator_account(&tx, platform, &raw, None, None, TrackingOnEnsure::Preserve)?;
            tx.execute(
                "UPDATE creator_account SET follower_count = ?1 WHERE platform = ?2 AND handle = ?3",
                params![followers, platform.as_str(), &h],
            )?;
            tx.commit()?;
        }
        CatalogCommand::MarkChecked {
            handle: raw,
            platform,
        } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let (_, h) = ensure_creator_account(&tx, platform, &raw, None, None, TrackingOnEnsure::TrackNew)?;
            tx.execute(
                "INSERT INTO account_check(platform,handle,checked,scope,status,source,digest)
                 VALUES (?1,?2,unixepoch(),'','complete','manual','manual')",
                params![platform.as_str(), &h],
            )
            .context("recording the creator check (only one full check per account per second)")?;
            tx.commit()?;
        }
        CatalogCommand::RecordCheck { file, report } => {
            record(&mut db, &file)?;
            let publication = publish_when_connected(&mut db);
            if report {
                let error = publication.err().map(|e| e.to_string());
                println!("{}", serde_json::json!({"exportError": error}));
            } else {
                publication?;
            }
        }
        CatalogCommand::RecordChecks { file, skip_dropped_favorites, saved_topic_revision, refresh_topic } => {
            let report = record_batch(&mut db, &file, skip_dropped_favorites, saved_topic_revision.as_deref(), refresh_topic.as_deref())?;
            println!("{}", serde_json::to_string(&report)?);
        }
        CatalogCommand::SetFollowersBatch { file } => {
            let count = set_followers_batch(&mut db, &file)?;
            println!("{count}");
        }
        CatalogCommand::SetAdOverride {
            post_id,
            platform,
            state,
        } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let updated = tx.execute(
                "UPDATE video SET ad_override = ?1 WHERE platform = ?2 AND post = ?3",
                params![state.to_db_value(), platform.as_str(), &post_id],
            )?;
            ensure!(updated == 1, "unknown post ID {post_id} on {}", platform.as_str());
            queue_post_exports(&tx, platform.as_str(), &[post_id])?;
            tx.commit()?;
            let error = publish_pending_exports(&mut db).err().map(|e| e.to_string());
            println!("{}", serde_json::json!({"exportError":error}));
        }
        CatalogCommand::SetFavorite {
            post_id,
            platform,
            favorite,
            report,
        } => {
            let flag: i64 = if favorite { 1 } else { 0 };
            let updated = db.execute(
                "UPDATE video SET favorite = ?1 WHERE platform = ?2 AND post = ?3",
                params![flag, platform.as_str(), &post_id],
            )?;
            if report && updated == 0 {
                println!("{}", serde_json::json!("missing"));
            } else {
                ensure!(updated == 1, "unknown post ID {post_id} on {}", platform.as_str());
                if report {
                    println!("{}", serde_json::json!("saved"));
                }
            }
        }
        CatalogCommand::SyncWindow { file } => {
            let report = sync_window(&mut db, &file)?;
            println!("{}", serde_json::to_string(&report)?);
        }
        CatalogCommand::SetTopicState { term, state } => {
            let clean = topic_key(&term);
            ensure!(!clean.is_empty(), "topic term cannot be blank");
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            match state {
                TopicStateArg::Saved => {
                    tx.execute(
                        "INSERT INTO topic_state(term, status, updated_at) VALUES (?1, 'saved', unixepoch())
                         ON CONFLICT(term) DO UPDATE SET status=excluded.status, updated_at=excluded.updated_at",
                        [&clean],
                    )?;
                }
                TopicStateArg::Archived => {
                    tx.execute(
                        "INSERT INTO topic_state(term, status, updated_at) VALUES (?1, 'archived', unixepoch())
                         ON CONFLICT(term) DO UPDATE SET status=excluded.status, updated_at=excluded.updated_at",
                        [&clean],
                    )?;
                }
                TopicStateArg::Active => {
                    tx.execute("UPDATE topic_state SET status='active', updated_at=unixepoch() WHERE term=?1 AND status<>'active'", [&clean])?;
                }
            }
            tx.commit()?;
        }
        CatalogCommand::AddOpportunityKeyword { term, category, phrase } => {
            KeywordEdit { action: KeywordAction::Add, term, category, phrase }.apply(&db)?;
        }
        CatalogCommand::RemoveOpportunityKeyword { term, category, phrase } => {
            KeywordEdit { action: KeywordAction::Remove, term, category, phrase }.apply(&db)?;
        }
        CatalogCommand::EditOpportunityKeyword { file } => crate::read::<KeywordEdit>(&file)?.apply(&db)?,
        CatalogCommand::NicheSave { file } => save_niche(&mut db, &file)?,
        CatalogCommand::ResolveYoutubeOwner { post_id, handle: raw } => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let (_, owner) = ensure_creator_account(&tx, Platform::Youtube, &raw, None, None, TrackingOnEnsure::Preserve)?;
            ensure!(!matches!(owner.as_str(), "youtube_creator" | "youtube_shorts" | "unknown"), "expected a confirmed YouTube handle");
            ensure!(tx.execute("UPDATE video SET handle=?1 WHERE platform='youtube' AND post=?2
                       AND (handle=?1 OR handle IN ('youtube_creator','youtube_shorts','unknown'))",
                       params![owner,post_id])? == 1, "unknown post or conflicting YouTube owner for {post_id}");
            queue_post_exports(&tx, "youtube", &[post_id])?;
            tx.commit()?;
            let error = publish_pending_exports(&mut db).err().map(|e| e.to_string());
            println!("{}", serde_json::json!({"exportError":error}));
        }
        CatalogCommand::ImportTopicStates { file } => {
            #[derive(Deserialize)]
            struct LegacyTopics { saved: Vec<String>, archived: Vec<String> }
            let legacy: LegacyTopics = crate::read(&file)?;
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            for (state,terms) in [("archived",legacy.archived),("saved",legacy.saved)] {
                for raw in terms {
                    let term = topic_key(&raw);
                    if !term.is_empty() {
                        tx.execute("INSERT INTO topic_state(term,status,updated_at)
                            SELECT ?1,?2,unixepoch() WHERE NOT EXISTS (
                                SELECT 1 FROM legacy_topic_import_exclusion WHERE term_digest=?3
                            ) ON CONFLICT(term) DO NOTHING",
                            params![term,state,Sha256::digest(term.as_bytes()).as_slice()])?;
                    }
                }
            }
            tx.commit()?;
        }
        CatalogCommand::AttachMovie {
            post_id,
            file,
            platform,
        } => {
            let movie = fs::canonicalize(file).context("opening local movie")?;
            ensure!(movie.is_file(), "select a movie file");
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            media::attach(&tx, platform.as_str(), &post_id, &movie)?;
            tx.commit()?;
        }
        CatalogCommand::Library => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let library = library::read(&tx)?;
            tx.commit()?;
            println!("{}", serde_json::to_string(&library)?);
        }
        CatalogCommand::History { post_id, platform } => {
            let mut statement = db.prepare(
                "SELECT c.checked,c.source,o.likes,o.comments,o.shares,o.views,
                    EXISTS(SELECT 1 FROM window_check_review WHERE check_id=c.id)
                 FROM observed_video o
                 JOIN account_check c ON c.id=o.check_id
                 WHERE o.platform=?1 AND o.post=?2
                 ORDER BY c.checked,c.id",
            )?;
            let rows = statement
                .query_map(params![platform.as_str(), post_id], |r| {
                    let mut point = serde_json::json!({
                        "checkedAt": r.get::<_,i64>(0)?, "source": r.get::<_,String>(1)?,
                        "likes": r.get::<_,Option<i64>>(2)?, "comments": r.get::<_,Option<i64>>(3)?,
                        "shares": r.get::<_,Option<i64>>(4)?, "views": r.get::<_,Option<i64>>(5)?
                    });
                    if r.get::<_,bool>(6)? { point["needsMigrationReview"] = true.into(); }
                    Ok(point)
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            println!("{}", serde_json::to_string(&rows)?);
        }
        CatalogCommand::LinkAccount {
            creator_id,
            handle: raw_handle,
            platform,
        } => {
            let h = handle(&raw_handle)?;
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let creator_exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM creator WHERE id=?1)",
                [&creator_id],
                |r| r.get(0),
            )?;
            ensure!(creator_exists, "unknown creator ID: {creator_id}");
            tx.execute(
                "INSERT INTO creator_account(platform, handle, creator_id) VALUES (?1, ?2, ?3)
                 ON CONFLICT(platform, handle) DO UPDATE SET creator_id=excluded.creator_id",
                params![platform.as_str(), &h, &creator_id],
            )?;
            let posts = tx.prepare("SELECT post FROM video WHERE platform=?1 AND handle=?2")?
                .query_map(params![platform.as_str(),h], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            queue_post_exports(&tx, platform.as_str(), &posts)?;
            tx.commit()?;
            let error = publish_pending_exports(&mut db).err().map(|e| e.to_string());
            println!("{}", serde_json::json!({"exportError":error}));
        }
        CatalogCommand::SetOutreach(update) => update.apply(&db)?,
        CatalogCommand::EditOutreach { file } => crate::read::<OutreachUpdate>(&file)?.apply(&db)?,
        CatalogCommand::TagVideo {
            post_id,
            platform,
            brand,
            format,
            hook,
            cta,
            deconstruction_file,
            expected_movie,
            expected_movie_identity,
            creative_style,
            platform_format,
        } => {
            let mut deconstruction = deconstruction_file.as_deref().map(read_deconstruction).transpose()?;
            let clean = |v: Option<String>| v.map(|value| value.trim().to_owned());
            ensure!(platform == Platform::Youtube || platform_format.is_none(), "--platform-format requires YouTube");
            let platform_format = clean(platform_format);
            if let Some(value) = platform_format.as_deref() {
                ensure!(matches!(value, "" | "YouTube Short" | "YouTube Long-Form"), "unknown YouTube platform format");
            }
            let format = clean(format);
            let (format, style) = match platform {
                Platform::Youtube if format.as_deref().is_some_and(|f| youtube_style(f, deconstruction.as_ref())) =>
                    (None, creative_style.or(format)),
                Platform::Youtube => (platform_format.or(format), creative_style),
                Platform::Tiktok => (clean(creative_style).or(format), None),
            };
            let brand = clean(brand);
            let hook = clean(hook);
            let cta = clean(cta);
            let style = clean(style);
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            if let (Some(expected), Some(value)) = (expected_movie.as_deref(), deconstruction.as_mut()) {
                let current = media::current_movie_identity(&tx, platform.as_str(), &post_id, expected)?
                    .context("attachment changed before analysis could be saved")?;
                if let Some(identity) = expected_movie_identity {
                    ensure!(current == identity,
                        "attachment changed before analysis could be saved");
                    value["sourceMovieIdentity"] = identity.into();
                }
                value["sourceMoviePath"] = expected.to_str().context("movie path must be valid UTF-8")?.into();
            }
            let edits = [("hookType", hook.is_some()), ("cta", cta.is_some()),
                ("creativeFormat", if platform == Platform::Youtube { style.is_some() } else { format.is_some() })];
            let update_analysis = |query: &str, key: &[&dyn rusqlite::ToSql]| -> Result<Option<String>> {
                if deconstruction.is_none() && !edits.iter().any(|(_, edited)| *edited) { return Ok(None); }
                let previous = tx.query_row(query, key,
                    |r| r.get::<_, Option<String>>(0)).optional()?.flatten();
                Ok(analysis_for_tag_update(previous, deconstruction.as_ref(), &edits))
            };
            let analysis = update_analysis("SELECT deconstruction_json FROM video WHERE platform=?1 AND post=?2",
                &[&platform.as_str(), &post_id])?;
            let updated = tx.execute(
                "UPDATE video
                 SET brand = NULLIF(COALESCE(?1, brand), ''),
                     creative_format = NULLIF(COALESCE(?2, creative_format), ''),
                     format_observed_at = CASE WHEN ?2 IS NULL THEN format_observed_at END,
                     hook_type = NULLIF(COALESCE(?3, hook_type), ''),
                     cta_text = NULLIF(COALESCE(?4, cta_text), ''),
                     deconstruction_json = COALESCE(?5, deconstruction_json),
                     creative_style = NULLIF(COALESCE(?8, creative_style), '')
                 WHERE platform=?6 AND post=?7",
                params![brand, format, hook, cta, analysis, platform.as_str(), post_id, style],
            )?;
            ensure!(updated == 1, "unknown post ID {post_id} on {}", platform.as_str());
            if platform == Platform::Youtube {
                // Explicit edits also supersede the copy retained for historical recovery.
                let archived_analysis = update_analysis("SELECT deconstruction_json FROM pruned_video WHERE post=?1", &[&post_id])?;
                tx.execute("UPDATE pruned_video SET brand=NULLIF(COALESCE(?1,brand),''),
                    manual_format=NULLIF(COALESCE(?2,manual_format),''),hook_type=NULLIF(COALESCE(?3,hook_type),''),
                    cta_text=NULLIF(COALESCE(?4,cta_text),''),deconstruction_json=COALESCE(?5,deconstruction_json),
                    creative_style=NULLIF(COALESCE(?6,creative_style),'') WHERE post=?7",
                    params![brand, format, hook, cta, archived_analysis, style, post_id])?;
                if format.as_deref() == Some("") {
                    tx.execute("UPDATE video SET creative_format=f.format, format_observed_at=f.checked, format_confirmed=f.confirmed
                        FROM (SELECT format, checked, confirmed FROM format_observation WHERE platform='youtube' AND post=?1
                            ORDER BY confirmed DESC,checked DESC,(format='YouTube Long-Form') DESC LIMIT 1) f
                        WHERE platform='youtube' AND post=?1", [&post_id])?;
                }
            }
            tx.commit()?;
        }
        CatalogCommand::SaveComments { file } => {
            let count = save_comments(&mut db, &file)?;
            println!("{count}");
        }
        CatalogCommand::DeleteTopic { term } => {
            let removed = delete_topic(&mut db, &term)?;
            let error = finish_catalog_publication(&mut db).err().map(|e| e.to_string());
            println!("{}", serde_json::json!({"removed":removed,"publicationError":error}));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::is_internal_comment_key;

    #[test]
    fn internal_comment_keys_are_rejected() {
        assert!(is_internal_comment_key("pc_web_explorePage_topics_comedy"));
        assert!(is_internal_comment_key("pc_web_explorePage_all"));
        assert!(is_internal_comment_key("Web_explorePage_dynamicCategories_celebTV"));
        assert!(is_internal_comment_key("webapp_nav_home"));
        assert!(is_internal_comment_key("explore.page.topics.comedy"));
        assert!(!is_internal_comment_key("@sign_coach"));
        assert!(!is_internal_comment_key("#asl_learning"));
        assert!(!is_internal_comment_key("Does this app work offline?"));
        assert!(!is_internal_comment_key("I use Lingvano every morning!"));
    }
}
