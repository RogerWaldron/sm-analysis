use anyhow::{Context, Result, ensure};
use reqwest::{Client, StatusCode, Url, redirect::Policy};
use rtkd::TikTokDownloader;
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
                .header("Referer", playlist_url)
                .header(
                    "User-Agent",
                    concat!("SMAnalysis/", env!("CARGO_PKG_VERSION")),
                )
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
    let mut headers = std::collections::HashMap::new();
    headers.insert(
        "User-Agent".to_string(),
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36".to_string(),
    );
    headers.insert("Accept".to_string(), "*/*".to_string());
    headers.insert("Referer".to_string(), "https://www.tiktok.com/".to_string());
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            TikTokDownloader::builder()
                .with_headers(headers)
                .with_cookie(cookie)
                .build()?
                .download_video(post_url, movie)
                .await
        })
}
