use anyhow::{Context, Result, ensure};
use reqwest::{Client, StatusCode, Url, redirect::Policy};
use std::{fs, path::Path, time::Duration};
use tokio::io::AsyncWriteExt;

// The playlist helper validates the offered URL. Apply the same boundary to
// each subsequent HTTP redirect, before issuing a request to its destination.
fn allowed_redirect(url: &Url) -> bool {
    let domains = [
        "tiktok.com",
        "tiktokcdn.com",
        "tiktokcdn-us.com",
        "tiktokcdn-eu.com",
        "tiktokv.com",
        "tiktokv.us",
        "tiktokv.eu",
    ];
    url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none()
        && url.host_str().is_some_and(|host| {
            domains.iter().any(|domain| {
                host == *domain
                    || host
                        .strip_suffix(domain)
                        .is_some_and(|prefix| prefix.ends_with('.'))
            })
        })
}

pub(super) fn download(offered_url: &str, playlist_url: &str, movie: &Path) -> Result<()> {
    download_with_agent(
        offered_url,
        playlist_url,
        movie,
        concat!("SMAnalysis/", env!("CARGO_PKG_VERSION")),
    )
}

fn download_with_agent(offered_url: &str, referer: &str, movie: &Path, agent: &str) -> Result<()> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            let client = Client::builder()
                .timeout(Duration::from_secs(180))
                .redirect(Policy::custom(|attempt| {
                    if attempt.previous().len() < 10 && allowed_redirect(attempt.url()) {
                        attempt.follow()
                    } else {
                        attempt.error("movie redirect refused")
                    }
                }))
                .build()?;
            let mut resp = client
                .get(offered_url)
                .header("Accept", "*/*")
                .header("Referer", referer)
                .header("User-Agent", agent)
                .send()
                .await
                .map_err(reqwest::Error::without_url)
                .context("requesting the movie")?;
            ensure!(
                resp.status() == StatusCode::OK,
                "movie server returned HTTP {}",
                resp.status()
            );
            if let Some(parent) = movie.parent().filter(|p| !p.as_os_str().is_empty()) {
                fs::create_dir_all(parent)?;
            }
            let temp = movie.with_extension("part.mp4");
            let mut file = tokio::fs::File::create(&temp).await?;
            while let Some(chunk) = resp.chunk().await.map_err(reqwest::Error::without_url)? {
                file.write_all(&chunk).await?;
            }
            file.flush().await?;
            drop(file);
            tokio::fs::rename(&temp, movie).await?;
            Ok(())
        })
}

pub(super) fn download_post_url(post_url: &str, cookie: &str, movie: &Path) -> Result<()> {
    const BROWSER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/136.0.0.0 Safari/537.36";
    let page = Url::parse(post_url)?;
    let header = super::cookies::tiktok_header(cookie, &page)?;
    ensure!(
        !header.is_empty(),
        "no session cookies for the selected TikTok post"
    );
    let html = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            let client = Client::builder()
                .timeout(Duration::from_secs(60))
                .redirect(Policy::none())
                .build()?;
            let response = client
                .get(page)
                .header("Cookie", header)
                .header("User-Agent", BROWSER_AGENT)
                .header("Referer", "https://www.tiktok.com/")
                .send()
                .await?;
            ensure!(
                response.status() == StatusCode::OK,
                "TikTok post returned HTTP {}",
                response.status()
            );
            Ok::<_, anyhow::Error>(response.text().await?)
        })?;
    let play_addr = regex::Regex::new(r#""playAddr"\s*:\s*("(?:\\.|[^"\\])*")"#)?;
    let capture = play_addr
        .captures(&html)
        .context("TikTok post contains no playback URL")?;
    let url: String = serde_json::from_str(&capture[1])?;
    ensure!(
        allowed_redirect(&Url::parse(&url)?),
        "invalid TikTok playback destination"
    );
    download_with_agent(&url, post_url, movie, BROWSER_AGENT)
}
