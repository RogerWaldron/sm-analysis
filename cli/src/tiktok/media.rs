use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
};

// Resolve existing parent directories (including macOS /var aliases), retaining
// missing components while a volume is offline. Never follow the final file link.
pub(super) fn file_location(path: &Path) -> Option<PathBuf> {
    let parent = path.parent()?;
    for ancestor in parent.ancestors() {
        if let Ok(base) = ancestor.canonicalize() {
            let suffix = parent.strip_prefix(ancestor).ok()?;
            if suffix
                .components()
                .any(|c| c == std::path::Component::ParentDir)
            {
                return None;
            }
            return Some(base.join(suffix).join(path.file_name()?));
        }
    }
    None
}

// A pathname may name a different file when a disconnected volume returns.
pub(super) fn file_identity(path: &Path) -> io::Result<Option<String>> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(m) => m,
        Err(e) if matches!(e.kind(), io::ErrorKind::NotFound | io::ErrorKind::NotADirectory) => return Ok(None),
        Err(e) => return Err(e),
    };
    Ok(metadata_identity(metadata))
}

fn metadata_identity(metadata: fs::Metadata) -> Option<String> {
    use std::os::unix::fs::MetadataExt;
    metadata.is_file().then(|| {
        format!(
            "{}:{}:{}:{}:{}",
            metadata.dev(),
            metadata.ino(),
            metadata.len(),
            metadata.mtime(),
            metadata.mtime_nsec()
        )
    })
}

// An unreadable attachment can still be recorded without authorizing its removal.
fn observed_identity(path: &Path) -> io::Result<Option<String>> {
    match file_identity(path) {
        Err(error) if error.kind() == io::ErrorKind::PermissionDenied => Ok(None),
        other => other,
    }
}

pub(super) fn remember_thumbnail(db: &Connection, root: &Path, platform: &str, post: &str, path: &Path) -> Result<()> {
    let Some(path) = file_location(path).filter(|p| p.starts_with(root)) else { return Ok(()) };
    let key = rusqlite::params![platform,post,path.to_str()];
    // A coincident thumbnail supplies no new acquisition evidence for an existing movie.
    if db.prepare_cached("SELECT 1 FROM observation WHERE platform=?1 AND post=?2 AND catalog_media_path(movie)=?3
        UNION ALL SELECT 1 FROM video WHERE platform=?1 AND post=?2 AND catalog_media_path(attached_movie)=?3
        UNION ALL SELECT 1 FROM playback_identity WHERE platform=?1 AND post=?2 AND path=?3
        UNION ALL SELECT 1 FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3
        UNION ALL SELECT 1 FROM pruned_video WHERE ?1='youtube' AND post=?2 AND catalog_media_path(attached_movie)=?3
        UNION ALL SELECT 1 FROM pruned_legacy_sample WHERE ?1='youtube' AND post=?2 AND catalog_media_path(sample->>'movie')=?3
        UNION ALL SELECT 1 FROM managed_media_file WHERE platform=?1 AND post=?2 AND path=?3 AND discovered")?.exists(key)? {
        return Ok(());
    }
    remember_movie(db, root, platform, post, &path)
}

pub(super) fn remember_movie(db: &Connection, root: &Path, platform: &str, post: &str, path: &Path) -> Result<()> {
    remember_identity(db, root, platform, post, path, observed_identity(path)?.as_deref())
}

fn remember_identity(
    db: &Connection, root: &Path, platform: &str, post: &str, path: &Path, identity: Option<&str>,
) -> Result<()> {
    let Some(path) = file_location(path) else { return Ok(()) };
    let key = rusqlite::params![platform,post,path.to_str()];
    if path.starts_with(root) {
        db.execute("DELETE FROM playback_identity WHERE platform=?1 AND post=?2 AND path=?3", key)?;
        if identity.is_some() {
            // A committed explicit acquisition supersedes the staged publication.
            db.execute("DELETE FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3",
                rusqlite::params![platform,post,path.to_str()])?;
            db.execute("DELETE FROM managed_media_file WHERE platform=?1 AND post=?2
                AND path!=?3 AND catalog_media_path(path)=?3", rusqlite::params![platform,post,path.to_str()])?;
        }
        db.execute("INSERT INTO managed_media_file(platform,post,path,root,identity) VALUES (?1,?2,?3,?4,?5)
            ON CONFLICT(platform,post,path) DO UPDATE SET discovered=0, root=excluded.root,
            identity=COALESCE(excluded.identity,managed_media_file.identity)",
            rusqlite::params![platform,post,path.to_str(),root.to_str(),identity])?;
    } else {
        let external_stamp = if identity.is_none() && path.is_symlink() {
            path.canonicalize().ok().map(|p| observed_identity(&p)).transpose()?.flatten()
        } else { None };
        let stamp = external_stamp.as_deref().or(identity);
        if let Some(stamp) = stamp {
            db.execute("DELETE FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3 AND identity!=?4",
                rusqlite::params![platform,post,path.to_str(),stamp])?;
            db.execute("DELETE FROM managed_media_file WHERE platform=?1 AND post=?2
                AND (path=?3 OR catalog_media_path(path)=?3) AND identity IS NOT ?4",
                rusqlite::params![platform,post,path.to_str(),stamp])?;
        }
        db.execute("INSERT INTO playback_identity(platform,post,path,identity) VALUES (?1,?2,?3,?4)
            ON CONFLICT(platform,post,path) DO UPDATE SET identity=COALESCE(excluded.identity,playback_identity.identity)",
            rusqlite::params![platform,post,path.to_str(),stamp])?;
    }
    Ok(())
}

pub(super) fn upgrade_ownership(db: &Connection, prior: i64) -> Result<()> {
    for table in ["managed_media_file", "pending_media_cleanup"] {
        if !db
            .prepare("SELECT 1 FROM pragma_table_info(?1) WHERE name='identity'")?
            .exists([table])?
        {
            db.execute(&format!("ALTER TABLE {table} ADD COLUMN identity TEXT"), [])?;
        }
    }
    db.execute_batch("CREATE TABLE IF NOT EXISTS deferred_media_scan(root TEXT PRIMARY KEY) WITHOUT ROWID;
        INSERT OR IGNORE INTO pending_hashtag_export SELECT 'uncategorized',platform FROM observed_video WHERE catalog_term(topic)='';
        DELETE FROM pending_hashtag_export WHERE term='';
        INSERT OR IGNORE INTO deferred_root_export SELECT root,'uncategorized',platform FROM deferred_root_export WHERE term='';
        DELETE FROM deferred_root_export WHERE term='';")?;
    // Old catalogs stored only pathnames. Never fingerprint today’s file as if
    // it had been verified when the attachment was first acquired.
    if prior < 20 {
        let root = super::playlist::selected_root(db)?;
        let mut paths = db.prepare(
            "SELECT platform,post,movie FROM active_observation WHERE movie IS NOT NULL
            UNION SELECT platform,post,thumbnail FROM active_observation WHERE thumbnail IS NOT NULL
            UNION SELECT platform,post,attached_movie FROM video WHERE attached_movie IS NOT NULL",
        )?;
        for row in paths.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
            ))
        })? {
            let (platform, post, path) = row?;
            if file_location(Path::new(&path)).is_some_and(|file| file.starts_with(&root)) {
                db.execute("INSERT OR IGNORE INTO managed_media_file(platform,post,path,root) VALUES (?1,?2,?3,?4)",
                    rusqlite::params![platform,post,path,root.to_str()])?;
            }
        }
    }
    // Schema 19 queued external attachments even for a default root that never existed.
    let pending = db
        .prepare("SELECT DISTINCT root,path FROM pending_media_cleanup")?
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (root, path) in pending {
        if file_location(Path::new(&path)).is_some_and(|file| !file.starts_with(&root)) {
            db.execute(
                "DELETE FROM pending_media_cleanup WHERE root=?1 AND path=?2",
                [&root, &path],
            )?;
        }
    }
    Ok(())
}

pub(super) fn upgrade_cleanup(db: &Connection) -> Result<()> {
    for (table, column, definition) in [
        (
            "managed_media_file",
            "discovery_active",
            "INTEGER NOT NULL DEFAULT 1",
        ),
        ("pending_media_cleanup", "sidecar_identity", "TEXT"),
    ] {
        if !db
            .prepare("SELECT 1 FROM pragma_table_info(?1) WHERE name=?2")?
            .exists([table, column])?
        {
            db.execute(
                &format!("ALTER TABLE {table} ADD COLUMN {column} {definition}"),
                [],
            )?;
        }
    }
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS deferred_media_post (
        root TEXT NOT NULL, platform TEXT NOT NULL, post TEXT NOT NULL, path TEXT, identity TEXT,
        PRIMARY KEY(root,platform,post)
    ) WITHOUT ROWID;
    INSERT OR IGNORE INTO deferred_media_post(root,platform,post)
        SELECT root,platform,post FROM deferred_media_scan CROSS JOIN video;",
    )?;
    let mut claims = db.prepare(&format!(
        "SELECT v.platform,v.post,{LIBRARY_MOVIE} FROM video v
         WHERE EXISTS (SELECT 1 FROM managed_media_file f WHERE f.platform=v.platform AND f.post=v.post AND f.discovered)
            OR EXISTS (SELECT 1 FROM deferred_media_post d WHERE d.platform=v.platform AND d.post=v.post)"
    ))?;
    for row in claims.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, Option<String>>(2)?,
        ))
    })? {
        let (platform, post, movie) = row?;
        if movie.as_deref().is_some_and(|p| Path::new(p).is_file()) {
            retire_discoveries(db, &platform, &post)?;
        }
    }
    Ok(())
}

pub(super) fn retire_discoveries(db: &Connection, platform: &str, post: &str) -> Result<()> {
    db.execute("UPDATE managed_media_file SET discovery_active=0 WHERE platform=?1 AND post=?2 AND discovered AND discovery_active",
        [platform,post])?;
    db.execute(
        "DELETE FROM deferred_media_post WHERE platform=?1 AND post=?2",
        [platform, post],
    )?;
    Ok(())
}

enum MediaClaim {
    Unclaimed,
    LegacyPath,
    Verified(String),
    Conflicting,
}

impl MediaClaim {
    fn permits_playback(&self, observed: Option<&str>) -> bool {
        match self {
            Self::Unclaimed | Self::LegacyPath => true,
            Self::Verified(stamp) => Some(stamp.as_str()) == observed,
            Self::Conflicting => false,
        }
    }
}

fn recorded_identity(db: &Connection, key: &PostKey, path: &Path) -> Result<MediaClaim> {
    Ok(db.prepare_cached(
        "SELECT COUNT(*),COUNT(identity),MIN(identity),MAX(identity)
         FROM (SELECT identity FROM managed_media_file WHERE platform=?1 AND post=?2 AND (path=?3 OR catalog_media_path(path)=?3)
               UNION ALL SELECT identity FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3)"
    )?.query_row(rusqlite::params![key.0, key.1, file_location(path).as_deref().unwrap_or(path).to_str()], |r| {
        Ok(match (r.get::<_, i64>(0)?, r.get::<_, i64>(1)?) {
            (0, _) => MediaClaim::Unclaimed,
            (_, 0) => MediaClaim::LegacyPath,
            (total, known) if total == known && r.get::<_, String>(2)? == r.get::<_, String>(3)? =>
                MediaClaim::Verified(r.get(2)?),
            _ => MediaClaim::Conflicting,
        })
    })?)
}

// A present row with no stamp describes an external attachment that was offline.
fn playback_stamp(db: &Connection, key: &PostKey, path: &Path) -> Result<Option<Option<String>>> {
    Ok(db.prepare_cached("SELECT identity FROM playback_identity WHERE platform=?1 AND post=?2 AND path=?3")?
        .query_row(rusqlite::params![key.0,key.1,path.to_str()], |r| r.get(0)).optional()?)
}

pub(super) fn verified_source(db: &Connection, key: &PostKey, path: &Path) -> Result<Option<String>> {
    let observed = observed_identity(path)?;
    if let Some(original) = playback_stamp(db, key, path)? {
        if original.is_none() || original != observed { return Ok(None) }
    }
    Ok(match recorded_identity(db, key, path)? {
        MediaClaim::Verified(original) if Some(&original) == observed.as_ref() => observed,
        // An unresolved historical attachment alias is not evidence for its new target.
        MediaClaim::Unclaimed if file_location(path).is_none_or(|resolved| resolved == path) => observed,
        _ => None,
    })
}

// Organizer destinations are always root/term/creator/platform/bucket/post/source.mp4.
// Use the publication root even when the user has since selected another drive.
pub(super) fn retire_organizer_copies(db: &Connection, platform: &str, post: &str, term: &str, deleting_post: bool) -> Result<()> {
    let mut stmt = db.prepare_cached("SELECT path,identity,organizer_root FROM pending_movie_publication
        WHERE platform=?1 AND post=?2 AND source_identity IS NOT NULL AND (organizer_term=?3 OR organizer_term IS NULL OR ?4)")?;
    let copies = stmt.query_map(rusqlite::params![platform,post,term,deleting_post], |r| {
        Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?))
    })?.collect::<rusqlite::Result<Vec<_>>>()?;
    for (file, identity, root) in copies {
        let path = Path::new(&file);
        // Version 27 receipts used this layout before recording the root explicitly.
        if root.is_none() && !deleting_post && path.ancestors().nth(5).and_then(Path::file_name)
            != Some(super::playlist::folder_for_topic_key(term).as_ref()) {
            continue;
        }
        let root = root.as_deref().map(Path::new).or_else(|| path.ancestors().nth(6)).context("invalid organizer publication path")?;
        db.execute("INSERT OR REPLACE INTO pending_media_cleanup(root,path,recording,identity)
            VALUES (?1,?2,?3||':'||?4,?5)", rusqlite::params![root.to_str(),file,platform,post,identity])?;
        db.execute("DELETE FROM pending_movie_publication WHERE platform=?1 AND post=?2 AND path=?3",
            rusqlite::params![platform,post,file])?;
    }
    Ok(())
}

pub(super) fn playable_movie(db: &Connection, key: &PostKey, path: &Path) -> Result<bool> {
    Ok(playable_movie_identity(db, key, path)?.is_some())
}

pub(super) fn playable_movie_identity(db: &Connection, key: &PostKey, path: &Path) -> Result<Option<String>> {
    let claim = recorded_identity(db, key, path)?;
    let entry = observed_identity(path)?;
    if !claim.permits_playback(entry.as_deref()) { return Ok(None); }
    // Playback follows links. The managed ownership check above uses the directory entry itself.
    let revision = entry.or_else(|| fs::metadata(path).ok().and_then(metadata_identity));
    if revision.is_some() && external_playback_matches(db, key, path, revision.as_deref())? {
        return Ok(revision);
    }
    Ok(None)
}

fn external_playback_matches(db: &Connection, key: &PostKey, path: &Path, observed: Option<&str>) -> Result<bool> {
    let Some(expected) = playback_stamp(db, key, path)? else { return Ok(true) };
    let target = if observed.is_none() && path.is_symlink() {
        path.canonicalize().ok().map(|p| observed_identity(&p)).transpose()?.flatten()
    } else { None };
    let Some(current) = observed.or(target.as_deref()) else { return Ok(false) };
    if let Some(stamp) = expected { return Ok(stamp == current) }
    // The file was explicitly named before it existed. Pin its first playable identity.
    Ok(db.execute("UPDATE playback_identity SET identity=?4 WHERE platform=?1 AND post=?2 AND path=?3
        AND (identity IS NULL OR identity=?4)", rusqlite::params![key.0,key.1,path.to_str(),current])? > 0)
}

pub(super) fn verify_cached_movie(db: &Connection, platform: &str, post: &str, path: &Path) -> Result<String> {
    let claim = recorded_identity(db, &(platform.to_owned(), post.to_owned()), path)?;
    observed_identity(path)?.filter(|stamp| matches!(&claim, MediaClaim::Verified(original) if original == stamp)).with_context(|| format!(
        "cached movie ownership could not be verified at {}; explicitly attach this file or move it aside and retry", path.display()
    ))
}

pub(super) fn attach(db: &Connection, platform: &str, post: &str, path: &Path) -> Result<()> {
    attach_with_identity(db, platform, post, path, observed_identity(path)?.as_deref())
}

pub(super) fn attach_with_identity(db: &Connection, platform: &str, post: &str, path: &Path, identity: Option<&str>) -> Result<()> {
    if let Some(expected) = identity {
        ensure!(file_identity(path)?.as_deref() == Some(expected), "movie changed while attaching {}; retry", path.display());
    }
    ensure!(
        db.execute(
            "UPDATE video SET attached_movie=?1 WHERE platform=?2 AND post=?3",
            rusqlite::params![
                path.to_str().context("movie path must be valid UTF-8")?,
                platform,
                post
            ]
        )? == 1,
        "unknown post ID"
    );
    if path.is_file() {
        retire_discoveries(db, platform, post)?;
    }
    remember_identity(
        db,
        &super::playlist::selected_root(db)?,
        platform,
        post,
        path,
        identity,
    )
}

fn catalog_posts(db: &Connection) -> Result<HashSet<PostKey>> {
    Ok(db
        .prepare("SELECT DISTINCT platform,post FROM observed_video")?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?)
}

pub(super) const LIBRARY_MOVIE: &str = "COALESCE(v.attached_movie,(
    SELECT movie FROM observed_video WHERE platform=v.platform AND post=v.post AND movie IS NOT NULL
    ORDER BY checked DESC,check_id DESC LIMIT 1))";

/// Mirror the library's explicit/observed attachment and unique discovery precedence for one post.
pub(super) fn current_movie_identity(db: &Connection, platform: &str, post: &str, expected: &Path) -> Result<Option<String>> {
    let key = (platform.to_owned(), post.to_owned());
    let attached: Option<PathBuf> = db.query_row(
        &format!("SELECT {LIBRARY_MOVIE} FROM video v WHERE platform=?1 AND post=?2"),
        [platform, post], |r| r.get::<_, Option<String>>(0),
    )?.map(PathBuf::from);
    if let Some(path) = attached.filter(|path| path.is_file()) {
        if let Some(identity) = playable_movie_identity(db, &key, &path)? {
            return Ok((path == expected).then_some(identity));
        }
    }
    let root = super::playlist::selected_root(db)?;
    if !root.is_dir() { return Ok(None); }
    let posts = HashSet::from([key.clone()]);
    let mut found = discover_and_remember(db, &root, &posts, &posts)?;
    if found.remove(&key).flatten().as_deref() != Some(expected) { return Ok(None); }
    playable_movie_identity(db, &key, expected)
}

pub(super) fn remember_discoveries(
    db: &Connection,
    root: &Path,
    posts: &HashSet<PostKey>,
) -> Result<()> {
    if posts.is_empty() || !root.is_dir() {
        return Ok(());
    }
    let missing = missing_movies(db, posts)?;
    discover_and_remember(db, root, &missing, posts)?;
    Ok(())
}

fn missing_movies(db: &Connection, posts: &HashSet<PostKey>) -> Result<HashSet<PostKey>> {
    let mut missing = HashSet::new();
    let mut current_movie = db.prepare(&format!(
        "SELECT {LIBRARY_MOVIE} FROM video v WHERE v.platform=?1 AND v.post=?2"
    ))?;
    for key in posts {
        let path: Option<String> = current_movie.query_row([&key.0, &key.1], |r| r.get(0))?;
        if !path.as_deref().is_some_and(|p| Path::new(p).is_file()) {
            missing.insert(key.clone());
        }
    }
    Ok(missing)
}

pub(super) fn discover_and_remember(
    db: &Connection,
    root: &Path,
    missing: &HashSet<PostKey>,
    inspected: &HashSet<PostKey>,
) -> Result<HashMap<PostKey, Option<PathBuf>>> {
    scan_discoveries(db, root, missing, inspected, false)
}

fn scan_discoveries(
    db: &Connection,
    root: &Path,
    missing: &HashSet<PostKey>,
    inspected: &HashSet<PostKey>,
    defer_on_error: bool,
) -> Result<HashMap<PostKey, Option<PathBuf>>> {
    let mut matches = HashMap::new();
    let mut stored = HashSet::new();
    let scan = visit_sources(
        db,
        root,
        missing,
        |key, path, explicit| {
            if explicit {
                stored.insert(path.clone());
            }
            add_source(&mut matches, key, Some(path));
        },
        |_| {},
    );
    if let Err(error) = scan {
        if !defer_on_error || error.downcast_ref::<io::Error>().is_none() {
            return Err(error);
        }
        db.execute(
            "INSERT OR IGNORE INTO deferred_media_scan VALUES (?1)",
            [root.to_str()],
        )?;
        for key in missing {
            let path = matches
                .get(key)
                .and_then(Option::as_deref)
                .filter(|p| !stored.contains(*p));
            let identity = match path {
                Some(p) => verified_source(db, key, p)?,
                None => None,
            };
            db.execute("INSERT INTO deferred_media_post(root,platform,post,path,identity) VALUES (?1,?2,?3,?4,?5)
                ON CONFLICT(root,platform,post) DO UPDATE SET path=excluded.path,identity=excluded.identity
                WHERE deferred_media_post.identity IS NULL AND excluded.identity IS NOT NULL",
                rusqlite::params![root.to_str(),key.0,key.1,path.and_then(Path::to_str),identity])?;
        }
        remember_deferred_identities(db)?;
        return Ok(HashMap::new());
    }
    let mut retire = db.prepare(
        "UPDATE managed_media_file SET discovery_active=0 WHERE platform=?1 AND post=?2 AND root=?3
        AND discovered AND discovery_active AND path IS NOT ?4",
    )?;
    let mut remember = db.prepare(
        "INSERT INTO managed_media_file(platform,post,path,root,discovered,identity)
        VALUES (?1,?2,?3,?4,1,?5) ON CONFLICT(platform,post,path) DO UPDATE SET
        root=excluded.root, discovery_active=(managed_media_file.identity=excluded.identity)
        WHERE discovered AND managed_media_file.identity IS NOT NULL AND excluded.identity IS NOT NULL",
    )?;
    for key in inspected {
        let (platform, post) = key;
        let candidate = matches.get(key).and_then(Option::as_ref);
        let discovery = candidate.filter(|path| !stored.contains(*path));
        retire.execute(rusqlite::params![
            platform,
            post,
            root.to_str(),
            discovery.and_then(|p| p.to_str())
        ])?;
        if let Some(path) = candidate {
            let identity = observed_identity(path)?;
            let claim = recorded_identity(db, key, path)?;
            if !claim.permits_playback(identity.as_deref()) || !external_playback_matches(db, key, path, identity.as_deref())? {
                matches.insert(key.clone(), None);
                continue;
            }
            // A discovery cannot upgrade a path-only legacy claim into deletion authority.
            if matches!(claim, MediaClaim::LegacyPath) { continue; }
            if discovery.is_some() {
                remember.execute(rusqlite::params![platform, post, path.to_str(), root.to_str(), identity])?;
            }
        }
    }
    Ok(matches)
}

pub(super) fn configured(db: &Connection) -> Result<Option<PathBuf>> {
    let folder: Option<String> = db
        .query_row("SELECT path FROM media_folder WHERE id=1", [], |r| r.get(0))
        .optional()?;
    Ok(folder.map(PathBuf::from))
}

// The selected root can finish a verified attachment’s cleanup even when its
// original root was a parent or child. Keep offline and replacement files unclaimed.
pub(super) fn adopt_overlapping_claims(db: &Connection, selected: &Path) -> Result<()> {
    let claims = db.prepare("SELECT root,path,identity FROM managed_media_file
        WHERE NOT discovered AND identity IS NOT NULL AND root!=?1
        UNION SELECT root,path,identity FROM pending_media_cleanup WHERE identity IS NOT NULL AND root!=?1")?
        .query_map([selected.to_str()], |r| Ok((
            PathBuf::from(r.get::<_, String>(0)?),
            PathBuf::from(r.get::<_, String>(1)?),
            r.get::<_, String>(2)?,
        )))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (old_root, path, identity) in claims {
        if !old_root.starts_with(selected) && !selected.starts_with(&old_root) {
            continue;
        }
        let Some(file) = file_location(&path) else { continue };
        if !file.starts_with(selected) || !file.starts_with(&old_root) {
            continue;
        }
        let key = rusqlite::params![selected.to_str(), old_root.to_str(), path.to_str(), identity];
        if observed_identity(&file)?.as_ref() == Some(&identity) {
            db.execute("UPDATE managed_media_file SET root=?1 WHERE root=?2 AND path=?3 AND identity=?4 AND NOT discovered", key)?;
        }
        // Pending cleanup rechecks the movie and sidecar independently before each unlink.
        db.execute("UPDATE OR IGNORE pending_media_cleanup SET root=?1 WHERE root=?2 AND path=?3 AND identity=?4", key)?;
    }
    Ok(())
}

pub(super) fn configure(db: &mut Connection, database: &Path, path: &Path) -> Result<()> {
    let root = fs::canonicalize(path).with_context(|| format!("opening {}", path.display()))?;
    ensure!(root.is_dir(), "select a media folder");
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let previous = super::playlist::selected_root(&tx)?;
    let root_key = root
        .to_str()
        .context("media folder path must be valid UTF-8")?;
    if previous != root {
        if previous.is_dir() {
            let posts = catalog_posts(&tx)?;
            scan_discoveries(&tx, &previous, &missing_movies(&tx, &posts)?, &posts, true)?;
        } else if configured(&tx)?.is_some() || tx.prepare(
            "SELECT 1 FROM used_default_media_root WHERE path=?1 UNION ALL SELECT 1 FROM managed_media_file WHERE root=?1 LIMIT 1"
        )?.exists([previous.to_str()])? {
            tx.execute(
                "INSERT OR IGNORE INTO deferred_media_scan(root) VALUES (?1)",
                [previous.to_str()],
            )?;
            for (platform, post) in missing_movies(&tx, &catalog_posts(&tx)?)? {
                tx.execute("INSERT OR IGNORE INTO deferred_media_post(root,platform,post) VALUES (?1,?2,?3)",
                    rusqlite::params![previous.to_str(),platform,post])?;
            }
        }
        tx.execute("INSERT OR IGNORE INTO deferred_root_export SELECT ?1,term,platform FROM pending_hashtag_export",
            [previous.to_str().context("invalid previous media folder path")?])?;
    }
    adopt_overlapping_claims(&tx, &root)?;
    tx.execute(
        "INSERT INTO media_folder(id,path) VALUES (1,?) ON CONFLICT(id) DO UPDATE SET path=excluded.path",
        [root_key],
    )?;
    let ids = tx
        .prepare("SELECT id FROM playlist ORDER BY id")?
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for id in ids {
        super::playlist::write_index(&tx, database, &id)?;
    }
    super::playlist::queue_existing_exports(&tx, &root)?;
    tx.execute_batch(
        "INSERT OR IGNORE INTO pending_hashtag_export
        SELECT catalog_export_term(topic),platform FROM observed_video
        UNION SELECT term,platform FROM window_membership
        UNION SELECT catalog_term(query),platform FROM niche_suggestion
        UNION SELECT catalog_term(query),platform FROM niche_creator;",
    )?;
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export SELECT term,platform FROM deferred_root_export WHERE root=?1", [root_key])?;
    tx.execute("DELETE FROM deferred_root_export WHERE root=?1", [root_key])?;
    tx.commit()?;
    Ok(())
}

// Recheck incomplete discovery against the same post identities, even if a post
// has since been deleted. An unseen file cannot be acquired on behalf of a deleted post.
fn reconcile_deferred(db: &Connection, root: &Path) -> Result<Vec<String>> {
    let mut errors = Vec::new();
    let root_key = root.to_str();
    if !db
        .prepare("SELECT 1 FROM deferred_media_scan WHERE root=?1")?
        .exists([root_key])?
    {
        return Ok(errors);
    }
    ensure!(
        root.is_dir(),
        "media folder is unavailable: {}",
        root.display()
    );
    let rows = db
        .prepare(
            "SELECT platform,post,path,identity FROM deferred_media_post d WHERE root=?1
        AND NOT EXISTS (SELECT 1 FROM video v WHERE (v.platform,v.post)=(d.platform,d.post))",
        )?
        .query_map([root_key], |r| {
            Ok((
                (r.get::<_, String>(0)?, r.get::<_, String>(1)?),
                r.get::<_, Option<String>>(2)?,
                r.get::<_, Option<String>>(3)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let retired = rows.iter().map(|(key, _, _)| key.clone()).collect();
    let mut matches = HashMap::new();
    let mut ambiguous = HashSet::new();
    visit_sources(
        db,
        root,
        &retired,
        |key, path, _| add_source(&mut matches, key, Some(path)),
        |key| {
            ambiguous.insert(key);
        },
    )?;
    for key in ambiguous {
        matches.insert(key, None);
    }
    for (key, observed_path, identity) in rows {
        if let Some(candidate) = matches.remove(&key) {
            // A previously verified discovery may have been hidden during the incomplete scan.
            // Deleting the post already queued that fingerprint before discarding the catalog row.
            let queued = if let Some(path) = &candidate {
                db.prepare_cached(
                    "SELECT 1 FROM pending_media_cleanup WHERE root=?1 AND path=?2
                    AND recording=?3||':'||?4 AND identity IS NOT NULL",
                )?
                .exists(rusqlite::params![
                    root_key,
                    path.to_str(),
                    key.0,
                    key.1
                ])?
            } else {
                false
            };
            match candidate {
                Some(_) if queued => (),
                Some(path) if path.to_str() == observed_path.as_deref() && identity.is_some() => {
                    db.execute(
                        "INSERT OR IGNORE INTO pending_media_cleanup(root,path,recording,identity)
                        VALUES (?1,?2,?3||':'||?4,?5)",
                        rusqlite::params![root_key, observed_path, key.0, key.1, identity],
                    )?;
                }
                candidate => {
                    let location = candidate.as_deref().unwrap_or(root);
                    errors.push(format!("review media for deleted {}:{} at {}: original ownership could not be verified",
                        key.0,key.1,location.display()));
                    continue;
                }
            }
        }
        db.execute(
            "DELETE FROM deferred_media_post WHERE root=?1 AND platform=?2 AND post=?3",
            rusqlite::params![root_key, key.0, key.1],
        )?;
    }
    remember_discoveries(db, root, &catalog_posts(db)?)?;
    db.execute(
        "DELETE FROM deferred_media_post AS d WHERE root=?1 AND EXISTS (
        SELECT 1 FROM video v WHERE (v.platform,v.post)=(d.platform,d.post))",
        [root_key],
    )?;
    if errors.is_empty() {
        db.execute("DELETE FROM deferred_media_scan WHERE root=?1", [root_key])?;
    }
    Ok(errors)
}

// Retain a partial scan's evidence immediately, even if another selected root overlaps it.
pub(super) fn remember_deferred_identities(db: &Connection) -> Result<()> {
    db.execute("INSERT OR IGNORE INTO managed_media_file(platform,post,path,root,discovered,identity,discovery_active)
        SELECT d.platform,d.post,d.path,d.root,1,d.identity,0 FROM deferred_media_post d
        JOIN video v USING(platform,post) WHERE d.path IS NOT NULL AND d.identity IS NOT NULL
        ORDER BY d.root", [])?;
    Ok(())
}

pub(super) fn finish_pending_cleanup(db: &mut Connection) -> Result<()> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let selected = super::playlist::selected_root(&tx)?;
    let root_key = selected.to_str().context("invalid media folder path")?;
    let mut errors = reconcile_deferred(&tx, &selected)?;
    errors.extend(prepare_sidecars(&tx, &selected)?);
    tx.commit()?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    ensure!(
        super::playlist::selected_root(&tx)? == selected,
        "media folder changed during cleanup; retry"
    );
    let paths = tx
        .prepare("SELECT path,recording,identity,sidecar_identity FROM pending_media_cleanup WHERE root=?1 AND sidecar_identity IS NOT NULL")?
        .query_map([root_key], |r| {
            Ok((
                PathBuf::from(r.get::<_, String>(0)?),
                r.get::<_, String>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_,String>(3)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if paths.is_empty() {
        tx.commit()?;
        ensure!(errors.is_empty(), "{}", errors.join("; "));
        return Ok(());
    }
    ensure!(
        selected.is_dir(),
        "media folder is unavailable: {}",
        selected.display()
    );
    let root = fs::canonicalize(&selected)?;
    let mut retained = HashSet::new();
    {
        let mut stmt = tx.prepare(
            "SELECT movie FROM active_observation WHERE movie IS NOT NULL
            UNION SELECT thumbnail FROM active_observation WHERE thumbnail IS NOT NULL
            UNION SELECT attached_movie FROM video WHERE attached_movie IS NOT NULL",
        )?;
        for raw in stmt.query_map([], |r| r.get::<_, String>(0))? {
            if let Ok(path) = fs::canonicalize(raw?) {
                retained.insert(path);
            }
        }
    }
    let missing = missing_movies(&tx, &catalog_posts(&tx)?)?;
    retained.extend(
        discover_and_remember(&tx, &root, &missing, &missing)?
            .into_values()
            .flatten(),
    );
    for (path, recording, identity, sidecar_identity) in paths {
        if let Err(error) = remove_retired_file(
            &root,
            &path,
            &recording,
            identity.as_deref(),
            &sidecar_identity,
            &retained,
        ) {
            errors.push(format!("cleaning {}: {error}", path.display()));
            continue;
        }
        if let Some(file) = file_location(&path)
            && file.starts_with(&root)
            && retained.contains(&file)
            && identity.is_some() && file_identity(&file)? == identity {
            tx.execute("INSERT INTO managed_media_file(platform,post,path,root,identity)
                SELECT platform,post,?1,?2,?3 FROM (
                    SELECT platform,post FROM active_observation WHERE catalog_media_path(movie)=?1 OR catalog_media_path(thumbnail)=?1
                    UNION SELECT platform,post FROM video WHERE catalog_media_path(attached_movie)=?1
                ) WHERE true ON CONFLICT(platform,post,path) DO UPDATE SET
                    root=excluded.root,identity=excluded.identity,discovered=0",
                rusqlite::params![file.to_str(),root_key,identity])?;
            // A reused lesson may still identify the retired recording in its sidecar.
            // Keep that cleanup evidence until the last live reference releases the movie.
            if !sidecar_identity.is_empty() && !tx.prepare(
                "SELECT 1 FROM managed_media_file WHERE path=?1 AND platform||':'||post=?2 AND NOT discovered"
            )?.exists(rusqlite::params![file.to_str(),recording])? {
                continue;
            }
        }
        tx.execute(
            "DELETE FROM pending_media_cleanup WHERE root=?1 AND path=?2 AND recording=?3",
            rusqlite::params![root_key, path.to_str(), recording],
        )?;
    }
    tx.commit()?;
    ensure!(errors.is_empty(), "{}", errors.join("; "));
    Ok(())
}

// Persist the sidecar evidence before the first unlink. An empty identity
// means preparation completed without finding an owned sidecar.
fn prepare_sidecars(db: &Connection, root: &Path) -> Result<Vec<String>> {
    let rows = db.prepare("SELECT path,recording,identity FROM pending_media_cleanup WHERE root=?1 AND sidecar_identity IS NULL")?
        .query_map([root.to_str()], |r| Ok((PathBuf::from(r.get::<_,String>(0)?),r.get::<_,String>(1)?,r.get::<_,Option<String>>(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if !rows.is_empty() {
        ensure!(
            root.is_dir(),
            "media folder is unavailable: {}",
            root.display()
        );
    }
    let mut errors = Vec::new();
    for (path, recording, identity) in rows {
        let sidecar_identity =
            match owned_sidecar_identity(root, &path, &recording, identity.as_deref()) {
                Ok(stamp) => stamp,
                Err(error) => {
                    errors.push(format!("checking sidecar for {}: {error}", path.display()));
                    continue;
                }
            };
        db.execute("UPDATE pending_media_cleanup SET sidecar_identity=?1 WHERE root=?2 AND path=?3 AND recording=?4",
            rusqlite::params![sidecar_identity.unwrap_or_default(),root.to_str(),path.to_str(),recording])?;
    }
    Ok(errors)
}

fn owned_sidecar_identity(
    root: &Path,
    path: &Path,
    recording: &str,
    identity: Option<&str>,
) -> Result<Option<String>> {
    if path.file_name().is_none_or(|name| name != "source.mp4")
        || identity.is_none()
        || !file_location(path).is_some_and(|file| file.starts_with(root))
        || file_identity(path)?.as_deref() != identity
    {
        return Ok(None);
    }
    let sidecar = path.with_file_name("lesson.json");
    let Some(stamp) = file_identity(&sidecar)? else {
        return Ok(None);
    };
    let lesson = crate::read::<serde_json::Value>(&sidecar)?;
    Ok((lesson["recordingId"].as_str() == Some(recording)).then_some(stamp))
}

fn remove_retired_file(
    root: &Path,
    path: &Path,
    recording: &str,
    identity: Option<&str>,
    sidecar_identity: &str,
    retained: &HashSet<PathBuf>,
) -> Result<()> {
    let (Some(directory), Some(name)) = (path.parent(), path.file_name()) else {
        return Ok(());
    };
    let parent = match directory.canonicalize() {
        Ok(dir) => dir,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e.into()),
    };
    let file = parent.join(name);
    if !parent.starts_with(root) {
        return Ok(());
    }
    let current = file_identity(&file)?;
    if identity.is_none() {
        return Ok(());
    }
    let owned_movie = current.is_some() && current.as_deref() == identity;
    let sidecar = parent.join("lesson.json");
    if retained.contains(&file) {
        ensure!(
            owned_movie
                || sidecar_identity.is_empty()
                || retained.contains(&sidecar)
                || file_identity(&sidecar)?.as_deref() != Some(sidecar_identity),
            "review {}: its original sidecar remains beside a movie used by another post",
            sidecar.display()
        );
        return Ok(());
    }
    if !owned_movie
        && (sidecar_identity.is_empty()
            || file_identity(&sidecar)?.as_deref() != Some(sidecar_identity))
    {
        return Ok(());
    }
    let lesson = if name == "source.mp4" {
        match fs::symlink_metadata(&sidecar) {
            Ok(meta) if meta.is_file() => Some(crate::read::<serde_json::Value>(&sidecar)?),
            Ok(_) => return Ok(()),
            Err(err) if err.kind() == io::ErrorKind::NotFound => None,
            Err(err) => return Err(err.into()),
        }
    } else {
        None
    };
    let owner = lesson.as_ref().and_then(|l| l["recordingId"].as_str());
    if owner.is_some_and(|id| id != recording) {
        return Ok(());
    }
    if let (Some(lesson), Some((platform, post))) = (&lesson, recording.split_once(':')) {
        if lesson["platform"].as_str().is_some_and(|id| id != platform)
            || lesson["postId"].as_str().is_some_and(|id| id != post)
        {
            return Ok(());
        }
    }
    if owned_movie && file_identity(&file)?.as_deref() == identity {
        fs::remove_file(&file)?;
    }
    if owner == Some(recording)
        && !retained.contains(&sidecar)
        && file_identity(&sidecar)?.as_deref() == Some(sidecar_identity)
    {
        fs::remove_file(sidecar)?;
    }
    for dir in parent.ancestors().take_while(|dir| *dir != root) {
        if fs::remove_dir(dir).is_err() {
            break;
        }
    }
    Ok(())
}

pub(super) type PostKey = (String, String);

pub(super) fn movie_references(db: &Connection) -> Result<HashMap<PathBuf, HashSet<PostKey>>> {
    let mut stmt = db.prepare(
        "SELECT platform,post,attached_movie FROM video WHERE attached_movie IS NOT NULL
        UNION SELECT platform,post,movie FROM active_observation WHERE movie IS NOT NULL",
    )?;
    let mut owners = HashMap::<_, HashSet<_>>::new();
    for row in stmt.query_map([], |r| Ok(((r.get(0)?, r.get(1)?), r.get::<_, String>(2)?)))? {
        let (key, path) = row?;
        if let Ok(path) = fs::canonicalize(path) {
            owners.entry(path).or_default().insert(key);
        }
    }
    Ok(owners)
}

/// An unlabelled legacy movie is usable only when the entire catalog has one owner for its ID.
pub(super) fn sources(
    db: &Connection,
    root: &Path,
    missing: &HashSet<PostKey>,
) -> Result<HashMap<PostKey, Option<PathBuf>>> {
    let mut matches = HashMap::new();
    visit_sources(
        db,
        root,
        missing,
        |key, path, _| add_source(&mut matches, key, Some(path)),
        |_| {},
    )?;
    Ok(matches)
}

fn add_source(
    matches: &mut HashMap<PostKey, Option<PathBuf>>,
    key: PostKey,
    path: Option<PathBuf>,
) {
    matches
        .entry(key)
        .and_modify(|value| *value = None)
        .or_insert(path);
}

fn visit_sources(
    db: &Connection,
    root: &Path,
    missing: &HashSet<PostKey>,
    mut found: impl FnMut(PostKey, PathBuf, bool),
    mut ambiguous: impl FnMut(PostKey),
) -> Result<()> {
    if missing.is_empty() {
        return Ok(());
    }
    let references = movie_references(db)?;
    let mut platforms = HashMap::<String, Vec<String>>::new();
    let mut stmt = db.prepare("SELECT platform,post FROM video UNION SELECT platform,post FROM deferred_media_post WHERE root=?1")?;
    for row in stmt.query_map([root.to_str()], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })? {
        let (platform, post) = row?;
        platforms.entry(post).or_default().push(platform);
    }
    let mut incomplete = None;
    let mut pending = vec![root.to_owned()];
    while let Some(dir) = pending.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(entries) => entries,
            Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
            Err(e) => {
                incomplete = Some((dir, e));
                continue;
            }
        };
        for entry in entries {
            let entry = entry?;
            if entry.file_name().as_encoded_bytes().starts_with(b".") {
                continue;
            }
            let kind = entry.file_type()?;
            let path = entry.path();
            if kind.is_dir() {
                pending.push(path);
                continue;
            }
            if !kind.is_file()
                || !path
                    .extension()
                    .and_then(|s| s.to_str())
                    .is_some_and(|s| s.eq_ignore_ascii_case("mp4") || s.eq_ignore_ascii_case("mov"))
            {
                continue;
            }
            if let Some(owners) = references.get(&path) {
                for key in owners.intersection(missing) {
                    found(key.clone(), path.clone(), true);
                }
                continue;
            }
            let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            let mut tokens = stem
                .split(|c: char| !c.is_ascii_digit())
                .filter(|s| platforms.contains_key(*s));
            let matched = if stem.eq_ignore_ascii_case("source") {
                dir.file_name()
                    .and_then(|s| s.to_str())
                    .filter(|s| platforms.contains_key(*s))
            } else {
                tokens
                    .next()
                    .filter(|first| tokens.all(|other| other == *first))
            };
            let Some(id) = matched else { continue };
            let mut platform = None;
            if stem.eq_ignore_ascii_case("source") {
                let lesson = dir.join("lesson.json");
                if lesson.is_file() {
                    let Ok(meta) = crate::read::<serde_json::Value>(&lesson) else {
                        continue;
                    };
                    if meta["postId"].as_str().is_some_and(|post| post != id) {
                        continue;
                    }
                    platform = meta["platform"].as_str().map(str::to_owned);
                    if let Some((owner, post)) = meta["recordingId"]
                        .as_str()
                        .and_then(|key| key.split_once(':'))
                    {
                        if post != id || platform.as_deref().is_some_and(|p| p != owner) {
                            continue;
                        }
                        platform = Some(owner.to_owned());
                    }
                }
                if platform.is_none() {
                    let components: Vec<_> =
                        dir.strip_prefix(root)?.iter().map(|c| c.to_str()).collect();
                    let hint = match components.as_slice() {
                        [_, _, platform, Some("Content" | "Ads"), _] | [platform, _] => *platform,
                        _ => None,
                    };
                    platform = hint
                        .filter(|p| matches!(*p, "tiktok" | "youtube"))
                        .map(str::to_owned);
                }
            }
            let key = match platform {
                Some(platform) => (platform, id.to_owned()),
                None => match platforms[id].as_slice() {
                    [only] => (only.clone(), id.to_owned()),
                    others => {
                        for platform in others {
                            let key = (platform.clone(), id.to_owned());
                            if missing.contains(&key) {
                                ambiguous(key);
                            }
                        }
                        continue;
                    }
                },
            };
            if missing.contains(&key) {
                found(key, path, false);
            }
        }
    }
    if let Some((dir, error)) = incomplete {
        return Err(error).with_context(|| format!("reading media folder {}", dir.display()));
    }
    Ok(())
}
