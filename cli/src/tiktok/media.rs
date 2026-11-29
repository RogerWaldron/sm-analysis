use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
};

// Resolve existing parent directories (including macOS /var aliases), retaining
// missing components while a volume is offline. Never follow the final file link.
fn file_location(path: &Path) -> Option<PathBuf> {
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
fn file_identity(path: &Path) -> io::Result<Option<String>> {
    use std::os::unix::fs::MetadataExt;
    let metadata = match fs::symlink_metadata(path) {
        Ok(m) => m,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    Ok(metadata.is_file().then(|| {
        format!(
            "{}:{}:{}:{}:{}",
            metadata.dev(),
            metadata.ino(),
            metadata.len(),
            metadata.mtime(),
            metadata.mtime_nsec()
        )
    }))
}

// An unreadable attachment can still be recorded without authorizing its removal.
fn observed_identity(path: &Path) -> io::Result<Option<String>> {
    match file_identity(path) {
        Err(error) if error.kind() == io::ErrorKind::PermissionDenied => Ok(None),
        other => other,
    }
}

pub(super) fn remember_path(
    db: &Connection,
    root: &Path,
    platform: &str,
    post: &str,
    path: &Path,
) -> Result<()> {
    if file_location(path).is_some_and(|file| file.starts_with(root)) {
        db.execute("INSERT INTO managed_media_file(platform,post,path,root,identity) VALUES (?1,?2,?3,?4,?5)
            ON CONFLICT(platform,post,path) DO UPDATE SET discovered=0, root=excluded.root,
            identity=COALESCE(excluded.identity,managed_media_file.identity)",
            rusqlite::params![platform,post,path.to_str(),root.to_str(),observed_identity(path)?])?;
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
    let root = super::playlist::selected_root(db)?;
    let mut paths = db.prepare(
        "WITH refs(platform,post,path) AS (
        SELECT platform,post,movie FROM active_observation WHERE movie IS NOT NULL
        UNION SELECT platform,post,thumbnail FROM active_observation WHERE thumbnail IS NOT NULL
        UNION SELECT platform,post,attached_movie FROM video WHERE attached_movie IS NOT NULL)
        SELECT platform,post,path FROM refs r WHERE ?1<20 OR EXISTS (
            SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path,m.root)=
                (r.platform,r.post,r.path,?2) AND NOT m.discovered)",
    )?;
    for row in paths.query_map(rusqlite::params![prior, root.to_str()], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })? {
        let (platform, post, path) = row?;
        remember_path(db, &root, &platform, &post, Path::new(&path))?;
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

pub(super) fn attach(db: &Connection, platform: &str, post: &str, path: &Path) -> Result<()> {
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
    remember_path(
        db,
        &super::playlist::selected_root(db)?,
        platform,
        post,
        path,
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
    let mut matches = HashMap::new();
    let mut stored = HashSet::new();
    visit_sources(db, root, missing, |key, path, explicit| {
        if explicit {
            stored.insert(path.clone());
        }
        add_source(&mut matches, key, Some(path));
    })?;
    let mut forget = db.prepare(
        "DELETE FROM managed_media_file WHERE platform=?1 AND post=?2 AND root=?3
        AND discovered AND path IS NOT ?4",
    )?;
    let mut remember = db.prepare(
        "INSERT INTO managed_media_file(platform,post,path,root,discovered,identity)
        VALUES (?1,?2,?3,?4,1,?5) ON CONFLICT(platform,post,path) DO NOTHING",
    )?;
    for key in inspected {
        let (platform, post) = key;
        let path = matches
            .get(key)
            .and_then(Option::as_ref)
            .filter(|p| !stored.contains(*p));
        forget.execute(rusqlite::params![
            platform,
            post,
            root.to_str(),
            path.and_then(|p| p.to_str())
        ])?;
        if let Some(path) = path {
            remember.execute(rusqlite::params![
                platform,
                post,
                path.to_str(),
                root.to_str(),
                observed_identity(path)?
            ])?;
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
            if let Err(error) = remember_discoveries(&tx, &previous, &catalog_posts(&tx)?) {
                if error.downcast_ref::<io::Error>().is_none() {
                    return Err(error);
                }
                tx.execute(
                    "INSERT OR IGNORE INTO deferred_media_scan VALUES (?1)",
                    [previous.to_str()],
                )?;
            }
        }
        tx.execute("INSERT OR IGNORE INTO deferred_root_export SELECT ?1,term,platform FROM pending_hashtag_export",
            [previous.to_str().context("invalid previous media folder path")?])?;
    }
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

pub(super) fn finish_pending_cleanup(db: &mut Connection) -> Result<()> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let selected = super::playlist::selected_root(&tx)?;
    let root_key = selected.to_str().context("invalid media folder path")?;
    if tx
        .prepare("SELECT 1 FROM deferred_media_scan WHERE root=?1")?
        .exists([root_key])?
    {
        ensure!(
            selected.is_dir(),
            "media folder is unavailable: {}",
            selected.display()
        );
        remember_discoveries(&tx, &selected, &catalog_posts(&tx)?)?;
        tx.execute("DELETE FROM deferred_media_scan WHERE root=?1", [root_key])?;
    }
    let paths = tx
        .prepare("SELECT path,recording,identity FROM pending_media_cleanup WHERE root=?1")?
        .query_map([root_key], |r| {
            Ok((
                PathBuf::from(r.get::<_, String>(0)?),
                r.get::<_, String>(1)?,
                r.get::<_, Option<String>>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if paths.is_empty() {
        tx.commit()?;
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
    visit_sources(
        &tx,
        &root,
        &missing_movies(&tx, &catalog_posts(&tx)?)?,
        |_, path, _| {
            retained.insert(path);
        },
    )?;
    let mut errors = Vec::new();
    for (path, recording, identity) in paths {
        let restored = recording
            .split_once(':')
            .context("invalid pending recording ID")?;
        if !tx
            .prepare("SELECT 1 FROM video WHERE platform=?1 AND post=?2")?
            .exists([restored.0, restored.1])?
        {
            if let Err(error) =
                remove_retired_file(&root, &path, &recording, identity.as_deref(), &retained)
            {
                errors.push(format!("cleaning {}: {error}", path.display()));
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

fn remove_retired_file(
    root: &Path,
    path: &Path,
    recording: &str,
    identity: Option<&str>,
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
    if !parent.starts_with(root) || retained.contains(&file) || file.is_symlink() {
        return Ok(());
    }
    if identity.is_none() || file_identity(&file)?.as_deref() != identity {
        return Ok(());
    }
    let sidecar = parent.join("lesson.json");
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
    match fs::symlink_metadata(&file) {
        Ok(metadata) if metadata.is_file() => fs::remove_file(&file)?,
        Ok(_) => return Ok(()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => (),
        Err(e) => return Err(e.into()),
    }
    if owner == Some(recording) && !retained.contains(&sidecar) {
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
    visit_sources(db, root, missing, |key, path, _| {
        add_source(&mut matches, key, Some(path))
    })?;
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
) -> Result<()> {
    if missing.is_empty() {
        return Ok(());
    }
    let references = movie_references(db)?;
    let mut platforms = HashMap::<String, Vec<String>>::new();
    let mut stmt = db.prepare("SELECT platform,post FROM video")?;
    for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (platform, post) = row?;
        platforms.entry(post).or_default().push(platform);
    }
    let mut pending = vec![root.to_owned()];
    while let Some(dir) = pending.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(entries) => entries,
            Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
            Err(e) => {
                return Err(e).with_context(|| format!("reading media folder {}", dir.display()));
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
                    _ => continue,
                },
            };
            if missing.contains(&key) {
                found(key, path, false);
            }
        }
    }
    Ok(())
}
