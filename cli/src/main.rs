mod tiktok;

use std::fs::File;
use std::io::BufReader;
use std::path::Path;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use serde::de::DeserializeOwned;

#[derive(Parser)]
#[command(
    version,
    about = "Local-first TikTok and YouTube niche, creator, and competitor ad analysis"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Track creators, platform accounts (TikTok, YouTube), engagement, and local downloads on this Mac.
    Creator(tiktok::CatalogArgs),
    /// Print the CLI version.
    Version,
}

pub(crate) fn read<T: DeserializeOwned>(p: &Path) -> Result<T> {
    serde_json::from_reader(BufReader::new(
        File::open(p).with_context(|| format!("opening {}", p.display()))?,
    ))
    .with_context(|| format!("reading {}", p.display()))
}

fn main() -> Result<()> {
    match Cli::parse().command {
        Command::Creator(args) => tiktok::run(args),
        Command::Version => {
            println!("sm-analysis {}", env!("CARGO_PKG_VERSION"));
            Ok(())
        }
    }
}
