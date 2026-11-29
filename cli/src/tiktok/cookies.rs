use anyhow::{Context, Result, ensure};
use reqwest::Url;
use std::{
    fs,
    io::Write,
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};
use tempfile::NamedTempFile;

fn domain_matches(host: &str, domain: &str) -> bool {
    host == domain
        || host
            .strip_suffix(domain)
            .is_some_and(|prefix| prefix.ends_with('.'))
}

fn is_jar(raw: &str) -> bool {
    raw.starts_with('#') || raw.contains('\t')
}

pub(super) fn read(file: &Path) -> Result<String> {
    let raw = fs::read_to_string(file).context("opening cookie file")?;
    if fs::canonicalize(file)?
        .parent()
        .is_some_and(|dir| dir.ends_with("SMAnalysis/sessions"))
    {
        ensure!(
            is_jar(&raw),
            "sign in again to replace the old unscoped session"
        );
    }
    Ok(raw)
}

pub(super) fn youtube_jar(file: &Path) -> Result<NamedTempFile> {
    let raw = read(file)?;
    let mut jar = NamedTempFile::new()?;
    writeln!(jar, "# Netscape HTTP Cookie File")?;
    let mut rows = 0;
    if is_jar(&raw) {
        for line in raw.lines() {
            let entry = line.strip_prefix("#HttpOnly_").unwrap_or(line);
            if entry.starts_with('#') || entry.is_empty() {
                continue;
            }
            let fields: Vec<_> = entry.split('\t').collect();
            ensure!(fields.len() == 7, "invalid Netscape cookie row");
            let domain = fields[0].trim_start_matches('.').to_lowercase();
            if ["youtube.com", "google.com"]
                .iter()
                .any(|root| domain_matches(&domain, root))
            {
                writeln!(jar, "{line}")?;
                rows += 1;
            }
        }
    } else {
        for pair in raw.trim().split(';') {
            let (name, value) = pair
                .trim()
                .split_once('=')
                .context("invalid legacy cookie header")?;
            ensure!(
                !name.is_empty() && !pair.chars().any(char::is_control),
                "invalid legacy cookie"
            );
            writeln!(jar, "www.youtube.com\tFALSE\t/\tTRUE\t0\t{name}\t{value}")?;
            rows += 1;
        }
    }
    ensure!(rows > 0, "no YouTube cookies in the selected file");
    Ok(jar)
}

pub(super) fn tiktok_header(raw: &str, url: &Url) -> Result<String> {
    let host = url.host_str().unwrap_or_default();
    ensure!(
        url.scheme() == "https" && domain_matches(host, "tiktok.com"),
        "invalid TikTok cookie destination"
    );
    if !is_jar(raw) {
        ensure!(
            host == "www.tiktok.com" && !raw.trim().chars().any(char::is_control),
            "invalid legacy cookie header"
        );
        return Ok(raw.trim().to_owned());
    }
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() as i64;
    let mut pairs = Vec::new();
    for line in raw.lines() {
        let row = line.strip_prefix("#HttpOnly_").unwrap_or(line);
        if row.starts_with('#') || row.is_empty() {
            continue;
        }
        let fields: Vec<_> = row.split('\t').collect();
        ensure!(fields.len() == 7, "invalid Netscape cookie row");
        let domain = fields[0].trim_start_matches('.').to_lowercase();
        let path = fields[2];
        let expiry: i64 = fields[4].parse().context("invalid cookie expiry")?;
        if domain_matches(&domain, "tiktok.com")
            && (host == domain || (fields[1] == "TRUE" && domain_matches(host, &domain)))
            && (expiry == 0 || expiry > now)
            && path.starts_with('/')
            && (url.path() == path
                || url
                    .path()
                    .strip_prefix(path)
                    .is_some_and(|rest| path.ends_with('/') || rest.starts_with('/')))
        {
            pairs.push((path.len(), format!("{}={}", fields[5], fields[6])));
        }
    }
    pairs.sort_by_key(|p| std::cmp::Reverse(p.0));
    Ok(pairs
        .into_iter()
        .map(|(_, pair)| pair)
        .collect::<Vec<_>>()
        .join("; "))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jar_filters_host_path_and_expiry_and_youtube_uses_a_private_copy() {
        let raw = "# Netscape HTTP Cookie File\n.tiktok.com\tTRUE\t/\tTRUE\t0\tsid\tbase\n#HttpOnly_www.tiktok.com\tFALSE\t/@a\tTRUE\t0\tsid\tscoped\nwww.tiktok.com\tFALSE\t/\tTRUE\t1\told\tx\n.youtube.com\tTRUE\t/\tTRUE\t0\tlogin\tyt\n";
        let url = Url::parse("https://www.tiktok.com/@a/video/42").unwrap();
        assert_eq!(tiktok_header(raw, &url).unwrap(), "sid=scoped; sid=base");
        let other = Url::parse("https://m.tiktok.com/@abc/video/42").unwrap();
        assert_eq!(tiktok_header(raw, &other).unwrap(), "sid=base");
        let input = NamedTempFile::new().unwrap();
        fs::write(input.path(), raw).unwrap();
        let jar = youtube_jar(input.path()).unwrap();
        let content = fs::read_to_string(jar.path()).unwrap();
        assert!(content.contains(".youtube.com\tTRUE"));
        assert!(!content.contains("tiktok.com"));
        assert_eq!(fs::read_to_string(input.path()).unwrap(), raw);
        fs::write(input.path(), "SID=value=with=equals").unwrap();
        let legacy = youtube_jar(input.path()).unwrap();
        assert!(
            fs::read_to_string(legacy.path())
                .unwrap()
                .contains("www.youtube.com\tFALSE\t/\tTRUE\t0\tSID\tvalue=with=equals")
        );
    }
}
