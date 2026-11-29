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

/// Match complete numeric tokens against known post IDs. Multiple files for the
/// same post, or a filename naming multiple posts, need a manual selection.
pub(super) fn sources(
    root: &Path,
    ids: &HashSet<&str>,
) -> Result<HashMap<String, Option<PathBuf>>> {
    let mut matches = HashMap::new();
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
            let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            let mut tokens = stem
                .split(|c: char| !c.is_ascii_digit())
                .filter(|s| ids.contains(*s));
            let matched = if stem.eq_ignore_ascii_case("source") {
                dir.file_name()
                    .and_then(|s| s.to_str())
                    .filter(|s| ids.contains(*s))
            } else {
                tokens
                    .next()
                    .filter(|first| tokens.all(|other| other == *first))
            };
            if let Some(id) = matched {
                matches
                    .entry(id.to_owned())
                    .and_modify(|value| *value = None)
                    .or_insert(Some(path));
            }
        }
    }
    Ok(matches)
}
