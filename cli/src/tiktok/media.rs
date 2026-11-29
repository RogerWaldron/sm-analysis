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
    tx.execute(
        "INSERT INTO media_folder(id,path) VALUES (1,?) ON CONFLICT(id) DO UPDATE SET path=excluded.path",
        [root.to_str().context("media folder path must be valid UTF-8")?],
    )?;
    let ids = tx
        .prepare("SELECT id FROM playlist ORDER BY id")?
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for id in ids {
        super::playlist::write_index(&tx, database, &id)?;
    }
    tx.commit()?;
    Ok(())
}

pub(super) fn remove_unreferenced_files(
    db: &mut Connection,
    root: &Path,
    media_paths: Vec<(PathBuf, String)>,
) -> Result<()> {
    if media_paths.is_empty() {
        return Ok(());
    }
    // Recheck current ownership after commit and exclude competing catalog writers during cleanup.
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if configured(&tx)?
        .and_then(|p| fs::canonicalize(p).ok())
        .as_deref()
        != Some(root)
    {
        return Ok(());
    }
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
    for (path, recording) in media_paths {
        let Ok(file) = fs::canonicalize(&path) else {
            continue;
        };
        if !file.starts_with(root)
            || retained.contains(&file)
            || path.is_symlink()
            || !file.is_file()
        {
            continue;
        }
        if let Some(parent) = file.parent() {
            let sidecar = parent.join("lesson.json");
            let lesson = if file.file_name().is_some_and(|name| name == "source.mp4")
                && !sidecar.is_symlink()
            {
                crate::read::<serde_json::Value>(&sidecar).ok()
            } else {
                None
            };
            let owner = lesson.as_ref().and_then(|l| l["recordingId"].as_str());
            if owner.is_some_and(|id| id != recording) {
                continue;
            }
            if fs::remove_file(&file).is_err() {
                continue;
            }
            if owner == Some(&recording) && !retained.contains(&sidecar) {
                let _ = fs::remove_file(sidecar);
            }
            for dir in parent.ancestors().take_while(|dir| *dir != root) {
                if fs::remove_dir(dir).is_err() {
                    break;
                }
            }
        }
    }

    tx.commit()?;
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
                    let parent = dir
                        .parent()
                        .and_then(Path::file_name)
                        .and_then(|s| s.to_str());
                    let hint = match parent {
                        Some("Content" | "Ads") => dir
                            .parent()
                            .and_then(Path::parent)
                            .and_then(Path::file_name)
                            .and_then(|s| s.to_str()),
                        name => name,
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
