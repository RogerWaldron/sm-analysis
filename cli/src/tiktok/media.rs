use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
};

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
    tx.execute("INSERT OR IGNORE INTO pending_hashtag_export SELECT term,platform FROM deferred_root_export WHERE root=?1", [root_key])?;
    tx.execute("DELETE FROM deferred_root_export WHERE root=?1", [root_key])?;
    tx.commit()?;
    Ok(())
}

pub(super) fn finish_pending_cleanup(db: &mut Connection) -> Result<()> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let selected = super::playlist::selected_root(&tx)?;
    let root_key = selected.to_str().context("invalid media folder path")?;
    let paths = tx
        .prepare("SELECT path,recording FROM pending_media_cleanup WHERE root=?1")?
        .query_map([root_key], |r| {
            Ok((
                PathBuf::from(r.get::<_, String>(0)?),
                r.get::<_, String>(1)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if paths.is_empty() {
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
            "SELECT movie FROM observation WHERE movie IS NOT NULL
            UNION SELECT thumbnail FROM observation WHERE thumbnail IS NOT NULL
            UNION SELECT attached_movie FROM video WHERE attached_movie IS NOT NULL",
        )?;
        for raw in stmt.query_map([], |r| r.get::<_, String>(0))? {
            if let Ok(path) = fs::canonicalize(raw?) {
                retained.insert(path);
            }
        }
    }
    let mut errors = Vec::new();
    for (path, recording) in paths {
        let restored = recording
            .split_once(':')
            .context("invalid pending recording ID")?;
        if !tx
            .prepare("SELECT 1 FROM video WHERE platform=?1 AND post=?2")?
            .exists([restored.0, restored.1])?
        {
            if let Err(error) = remove_retired_file(&root, &path, &recording, &retained) {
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
        UNION SELECT platform,post,movie FROM observation WHERE movie IS NOT NULL",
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
    if missing.is_empty() {
        return Ok(matches);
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
                    matches
                        .entry(key.clone())
                        .and_modify(|value| *value = None)
                        .or_insert_with(|| Some(path.clone()));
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
                    let components: Vec<_> = dir.strip_prefix(root)?.iter().map(|c| c.to_str()).collect();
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
                matches
                    .entry(key)
                    .and_modify(|value| *value = None)
                    .or_insert(Some(path));
            }
        }
    }
    Ok(matches)
}
