use serde_json::{Value, json};
use std::{
    fs,
    process::{Command, Output},
};
use tempfile::TempDir;

struct Catalog(TempDir);
impl Catalog {
    fn new() -> Self {
        Self(tempfile::tempdir().unwrap())
    }
    fn cmd(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_sm-analysis"))
            .args(["creator", "--database"])
            .arg(self.0.path().join("creators.sqlite3"))
            .args(args)
            .output()
            .unwrap()
    }
    fn ok(&self, args: &[&str]) -> Vec<u8> {
        let result = self.cmd(args);
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        result.stdout
    }
    fn json(&self, args: &[&str]) -> Value {
        serde_json::from_slice(&self.ok(args)).unwrap()
    }
    fn record(&self, check: &Value) -> Output {
        let file = self.0.path().join("check.json");
        fs::write(&file, check.to_string()).unwrap();
        self.cmd(&["record-check", file.to_str().unwrap()])
    }
    fn save(&self, check: &Value) {
        let result = self.record(check);
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
}
fn check(at: i64, videos: Value) -> Value {
    json!({"platform":"tiktok","creator":"@ASL","source":"test","checkedAt":at,"status":"complete","videos":videos})
}

#[test]
fn hashtag_history_download_and_scoped_check_times_survive_restart() {
    let db = Catalog::new();
    db.ok(&["track", "@ASL"]);
    assert!(db.json(&["library"])["creators"][0]["accounts"][0]["lastAccountCheck"].is_null());
    let first = check(
        1000,
        json!([{"postId":"42","hashtags":["#ASL","asl","#FLOWER"],"likes":5,"comments":0,"shares":null,"moviePath":"lesson.mp4"}]),
    );
    db.save(&first);
    db.save(&first);
    let mut next = check(2000, json!([{"postId":"42","likes":4,"shares":3}]));
    next["playlistUrl"] = json!("https://www.tiktok.com/@asl/playlist/demo-123");
    db.save(&next);
    let mut failed = check(3000, json!([]));
    failed["status"] = json!("failed");
    failed["reason"] = json!("unavailable");
    db.save(&failed);
    let lib = db.json(&["library"]);
    assert_eq!(lib["creators"][0]["accounts"][0]["lastAttempt"], 3000);
    assert_eq!(lib["creators"][0]["accounts"][0]["lastAccountCheck"], 1000);
    let card = &lib["videos"][0];
    assert_eq!(card["hashtags"], json!(["asl", "flower"]));
    assert_eq!(card["likes"], 4);
    assert!(card["comments"].is_null());
    assert_eq!(card["downloaded"], false);
    let file = db.0.path().join("lesson.mp4");
    fs::write(&file, b"stored movie").unwrap();
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    fs::remove_file(&file).unwrap();
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], false);
    let history = db.json(&["history", "42"]);
    assert_eq!(history.as_array().unwrap().len(), 2);
    assert_eq!(history[0]["comments"], 0);
    assert!(history[0]["shares"].is_null());
    let mut revised = check(4000, json!([{"postId":"42","hashtags":["#Color"]}]));
    revised["singlePost"] = true.into();
    db.save(&revised);
    db.save(&check(1500, json!([{"postId":"42","hashtags":["older"]}])));
    assert_eq!(
        db.json(&["library"])["videos"][0]["hashtags"],
        json!(["color"])
    );
    let mut cleared = check(5000, json!([{"postId":"42","hashtags":[]}]));
    cleared["singlePost"] = true.into();
    db.save(&cleared);
    assert_eq!(db.json(&["library"])["videos"][0]["hashtags"], json!([]));
    assert_eq!(
        db.json(&["library"])["creators"][0]["accounts"][0]["lastAccountCheck"],
        1500
    );
}

#[test]
fn topic_and_hashtag_outliers_use_independent_metrics_and_distinct_comparable_videos() {
    let db = Catalog::new();
    let mut posts: Vec<_> = (1..=5).map(|i|json!({"postId":i.to_string(),"publishedAt":900,"shares":i,"likes":10,"comments":0,"hashtags":["asl"]})).collect();
    posts.push(json!({"postId":"6","topic":"Greetings","hashtags":["asl","Hello"],"publishedAt":900,"shares":40,"likes":10,"comments":0}));
    posts.push(json!({"postId":"7","topic":"greetings","hashtags":["asl","hello"],"publishedAt":900,"shares":60,"likes":10,"comments":0}));
    posts.push(json!({"postId":"8","topic":"older","publishedAt":1,"shares":999}));
    db.save(&check(87000, json!(posts)));
    let lib = db.json(&["library"]);
    let results = lib["outliers"].as_array().unwrap();
    assert_eq!(results.len(), 2);
    for row in results {
        assert_eq!(row["metric"], "shares");
        assert_eq!(row["median"], 50.0);
        assert_eq!(row["peerCount"], 5);
        assert_eq!(row["peerMedian"], 3.0);
        assert_eq!(row["posts"], json!(["6", "7"]));
    }
    assert!(
        results
            .iter()
            .any(|r| r["kind"] == "hashtag" && r["topic"] == "hello")
    );
    assert!(
        results
            .iter()
            .any(|r| r["kind"] == "topic" && r["topic"] == "greetings")
    );
}

#[test]
fn conflicting_retry_and_invalid_batch_preserve_prior_library() {
    let db = Catalog::new();
    db.save(&check(1000, json!([{"postId":"99","likes":5}])));
    assert!(
        !db.record(&check(1000, json!([{"postId":"99","likes":9}])))
            .status
            .success()
    );
    let mut wrong = check(2000, json!([{"postId":"11"},{"postId":"99"}]));
    wrong["creator"] = json!("elsewhere");
    assert!(!db.record(&wrong).status.success());
    let library = db.json(&["library"]);
    assert_eq!(library["creators"].as_array().unwrap().len(), 1);
    assert_eq!(library["videos"].as_array().unwrap().len(), 1);
    assert_eq!(library["videos"][0]["likes"], 5);
}

#[test]
fn manual_channel_check_and_movie_link_update_the_gallery() {
    let db = Catalog::new();
    let mut one = check(1000, json!([{"postId":"19","hashtags":["outdoors"]}]));
    one["singlePost"] = true.into();
    db.save(&one);
    let movie = db.0.path().join("local.mp4");
    fs::write(&movie, b"stored movie").unwrap();
    db.ok(&["attach-movie", "19", movie.to_str().unwrap()]);
    let video_only = db.json(&["library"]);
    assert!(video_only["creators"][0]["accounts"][0]["lastAccountCheck"].is_null());
    assert_eq!(video_only["videos"][0]["downloaded"], true);
    db.ok(&["mark-checked", "asl"]);
    let after = db.json(&["library"]);
    assert!(after["creators"][0]["accounts"][0]["lastAccountCheck"].as_i64().unwrap() > 1000);
    assert_eq!(after["videos"][0]["checkedAt"], 1000);
}

#[test]
fn playlist_import_and_download_publish_only_the_selected_lesson() {
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let bin = dir.path().join("sm-analysis");
    fs::copy(env!("CARGO_BIN_EXE_sm-analysis"), &bin).unwrap();
    let stub = dir.path().join("sm-analysis-playlist");
    fs::write(
        &stub,
        r#"#!/bin/sh
set -eu
case "$1" in
list) cat "$INPUT_LISTING" ;;
prepare)
  if test "$3" = 25 || test "$3" = 83; then
    echo '{"timedSubtitles":[],"subtitleTracks":[]}'
    exit 0
  fi
  test "$3" = 81
  printf '{"downloadURL":"%s","timedSubtitles":[],"subtitleTracks":[]}' "$OFFERED_URL" ;;
verify)
  cmp "$INPUT_MOVIE" "$2" >&2
  echo null ;;
*) exit 1 ;;
esac
"#,
    )
    .unwrap();
    fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).unwrap();
    let input = dir.path().join("listing.json");
    let database = dir.path().join("catalog.db");
    let old = rusqlite::Connection::open(&database).unwrap();
    old.execute_batch(include_str!("../src/tiktok/schema.sql"))
        .unwrap();
    old.execute_batch("INSERT INTO creator(id, display_name) VALUES ('existing', 'existing'); INSERT INTO creator_account(platform, handle, creator_id) VALUES ('tiktok', 'existing', 'existing');")
        .unwrap();
    drop(old);
    let list_url = "https://www.tiktok.com/@example/playlist/ASL-123";
    let mut listing = json!({"name":"ASL","id":"123","url":list_url,"channel":"example","entries":[
        {"post":{"postId":"81","hashtags":["ASL"],"comments":0,"shares":4},"cursor":"0","saveAvailable":false},
        {"post":{"postId":"25","hashtags":["Hello"]},"cursor":"20","saveAvailable":false},
        {"post":{"postId":"83"},"cursor":"20","saveAvailable":true}
    ]});
    fs::write(&input, listing.to_string()).unwrap();
    let server = TcpListener::bind("127.0.0.1:0").unwrap();
    let offered_url = format!("http://{}/movie", server.local_addr().unwrap());
    let fixture_path = dir.path().join("sample.mp4");
    let fixture = b"valid sample movie bytes".to_vec();
    fs::write(&fixture_path, &fixture).unwrap();
    let serving = std::thread::spawn(move || {
        // rtkd fetches the selected bytes. Exercise both transfer and playback
        // failures before allowing a valid movie to reach the catalog.
        for (status, headers, bytes) in [
            (
                "302 Found",
                "Location: https://example.invalid/movie\r\n",
                &b""[..],
            ),
            ("403 Forbidden", "", &b"denied"[..]),
            ("200 OK", "", &b"bad movie"[..]),
            ("200 OK", "", fixture.as_slice()),
        ] {
            let (mut socket, _) = server.accept().unwrap();
            let mut reader = BufReader::new(&socket);
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            assert_eq!(line.trim_end(), "GET /movie HTTP/1.1");
            loop {
                line.clear();
                assert!(reader.read_line(&mut line).unwrap() > 0);
                if line == "\r\n" {
                    break;
                }
            }
            write!(
                socket,
                "HTTP/1.1 {status}\r\n{headers}Content-Length: {}\r\nConnection: close\r\n\r\n",
                bytes.len()
            )
            .unwrap();
            socket.write_all(bytes).unwrap();
        }
    });
    let run = |args: &[&str]| {
        Command::new(&bin)
            .args(["creator", "--database"])
            .arg(&database)
            .args(args)
            .env("INPUT_LISTING", &input)
            .env("INPUT_MOVIE", &fixture_path)
            .env("OFFERED_URL", &offered_url)
            .env("NO_PROXY", "127.0.0.1")
            .output()
            .unwrap()
    };
    let ok = |args: &[&str]| {
        let output = run(args);
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        output.stdout
    };
    ok(&["import-playlist", list_url]);
    let lib: Value = serde_json::from_slice(&ok(&["library"])).unwrap();
    assert!(
        lib["creators"]
            .as_array()
            .unwrap()
            .iter()
            .any(|c| c["accounts"][0]["handle"] == "existing")
    );
    let entries = lib["playlists"][0]["entries"].as_array().unwrap();
    assert_eq!(entries[0]["postId"], "81");
    assert_eq!(entries[0]["saveAvailable"], false);
    assert_eq!(entries[1]["postId"], "25");
    let root = dir.path().join("catalog.db.playlists/123");
    assert!(!root.join("81").exists());
    let unavailable = run(&["download", "123", "25"]);
    assert!(!unavailable.status.success());
    assert!(String::from_utf8_lossy(&unavailable.stderr).contains("does not offer Save video"));
    assert!(!run(&["download", "123", "12345"]).status.success());
    // Switch an existing catalog to an external folder, keeping its metadata and
    // refreshing the offline index before any movie is selected.
    let previous_root = root;
    let external = dir.path().join("TikTok Movies");
    fs::create_dir(&external).unwrap();
    ok(&["media-folder", external.to_str().unwrap()]);
    let root = external.join("123");
    assert!(root.join("index.json").is_file());
    for error in [
        "movie redirect refused",
        "HTTP 403",
        "checking the downloaded movie",
    ] {
        let failed = run(&["download", "123", "81"]);
        assert!(!failed.status.success());
        assert!(
            String::from_utf8_lossy(&failed.stderr).contains(error),
            "{}",
            String::from_utf8_lossy(&failed.stderr)
        );
        assert!(!root.join("81").exists());
        assert_eq!(fs::read_dir(&root).unwrap().count(), 1);
        let index: Value =
            serde_json::from_slice(&fs::read(root.join("index.json")).unwrap()).unwrap();
        assert_eq!(index["entries"][0]["outcome"], "available");
    }
    ok(&["download", "123", "81"]);
    serving.join().unwrap();
    let lesson = root.join("81/lesson.json");
    let mut metadata: Value = serde_json::from_slice(&fs::read(&lesson).unwrap()).unwrap();
    assert_eq!(metadata["recordingId"], "tiktok:81");
    metadata["lessonLabels"] = json!(["reviewed label"]);
    fs::write(&lesson, metadata.to_string()).unwrap();
    ok(&["download", "123", "81"]);
    assert_eq!(fs::read_to_string(&lesson).unwrap(), metadata.to_string());
    assert!(root.join("81/source.mp4").is_file());
    assert!(!previous_root.join("81").exists());
    assert!(!root.join("25").exists());
    let index: Value = serde_json::from_slice(&fs::read(root.join("index.json")).unwrap()).unwrap();
    assert_eq!(index["entries"][0]["outcome"], "downloaded");
    assert_eq!(index["entries"][1]["outcome"], "saveUnavailable");
    let refreshed: Value = serde_json::from_slice(&ok(&["library"])).unwrap();
    assert_eq!(
        refreshed["playlists"][0]["entries"][0]["saveAvailable"],
        true
    );
    listing["entries"][1]["post"]["hashtags"] = json!(["invalid tag"]);
    fs::write(&input, listing.to_string()).unwrap();
    assert!(!run(&["import-playlist", list_url]).status.success());
    assert_eq!(
        serde_json::from_slice::<Value>(&ok(&["library"])).unwrap()["playlists"][0]["entries"],
        refreshed["playlists"][0]["entries"]
    );
    let revoked = run(&["download", "123", "83"]);
    assert!(!revoked.status.success());
    assert!(String::from_utf8_lossy(&revoked.stderr).contains("does not offer Save video"));
    let index: Value = serde_json::from_slice(&fs::read(root.join("index.json")).unwrap()).unwrap();
    assert_eq!(index["entries"][2]["outcome"], "saveUnavailable");
    assert!(!root.join("83").exists());
}

#[test]
fn reload_finds_unique_local_sources_and_handles_a_disconnected_volume() {
    let catalog = Catalog::new();
    let root = catalog.0.path().join("media");
    fs::create_dir(&root).unwrap();
    catalog.save(&check(
        2000,
        json!([
            {"postId":"1234"},{"postId":"5678"},{"postId":"9999"},{"postId":"42"}
        ]),
    ));
    catalog.ok(&["media-folder", root.to_str().unwrap()]);
    let root = fs::canonicalize(root).unwrap();
    let clip = root.join("Class [1234].MOV");
    fs::write(&clip, b"source").unwrap();
    fs::write(root.join("not-actually-99990.mp4"), b"another post").unwrap();
    fs::write(root.join("1234 plus 42.mp4"), b"ambiguous IDs").unwrap();
    let nested = root.join("123").join("5678");
    fs::create_dir_all(&nested).unwrap();
    fs::write(nested.join("source.mp4"), b"lesson movie").unwrap();
    let card = |id: &str| {
        let library = catalog.json(&["library"]);
        library["videos"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["postId"] == id)
            .unwrap()
            .clone()
    };
    assert_eq!(card("1234")["moviePath"], clip.to_str().unwrap());
    assert_eq!(card("5678")["downloaded"], true);
    assert_eq!(card("9999")["downloaded"], false);
    assert_eq!(card("42")["downloaded"], false);
    fs::write(root.join("1234.mp4"), b"second take").unwrap();
    assert_eq!(card("1234")["downloaded"], false);
    catalog.ok(&["attach-movie", "1234", clip.to_str().unwrap()]);
    assert_eq!(card("1234")["moviePath"], clip.to_str().unwrap());
    fs::rename(&root, catalog.0.path().join("disconnected")).unwrap();
    assert_eq!(card("5678")["downloaded"], false);
    assert!(!root.exists());
}

#[test]
fn creator_tracks_tiktok_and_youtube_separately() {
    let db = Catalog::new();
    db.ok(&[
        "track",
        "@asl_creator",
        "--platform",
        "tiktok",
        "--creator",
        "asl-creator",
        "--name",
        "ASL Creator",
    ]);
    db.ok(&[
        "track",
        "@asl_creator_yt",
        "--platform",
        "youtube",
        "--creator",
        "asl-creator",
    ]);
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_creator",
        "source": "test",
        "checkedAt": 1000,
        "status": "complete",
        "videos": [{"postId": "101", "likes": 120, "views": 5000}]
    }));
    db.save(&json!({
        "platform": "youtube",
        "creator": "@asl_creator_yt",
        "source": "test",
        "checkedAt": 1100,
        "status": "complete",
        "videos": [{"postId": "101", "likes": 45, "views": 900}]
    }));
    let lib = db.json(&["library"]);
    let creators = lib["creators"].as_array().unwrap();
    assert_eq!(creators.len(), 1);
    assert_eq!(creators[0]["id"], "asl-creator");
    assert_eq!(creators[0]["displayName"], "ASL Creator");
    let accounts = creators[0]["accounts"].as_array().unwrap();
    assert_eq!(accounts.len(), 2);
    assert_eq!(accounts[0]["platform"], "tiktok");
    assert_eq!(accounts[1]["platform"], "youtube");
    let videos = lib["videos"].as_array().unwrap();
    assert_eq!(videos.len(), 2);
    let tt = videos.iter().find(|v| v["platform"] == "tiktok").unwrap();
    let yt = videos.iter().find(|v| v["platform"] == "youtube").unwrap();
    assert_eq!(tt["creatorId"], "asl-creator");
    assert_eq!(yt["creatorId"], "asl-creator");
    assert_eq!(tt["likes"], 120);
    assert_eq!(yt["likes"], 45);
}

#[test]
fn organize_media_migrates_to_niche_creator_platform_and_writes_dual_hashtags() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let root = fs::canonicalize(root).unwrap();

    // Seed legacy `<search_term>/{Content,Ads}/<post_id>/source.mp4` + legacy `hashtags.json`.
    let legacy_content = root.join("asl/Content/1001/source.mp4");
    let legacy_ad = root.join("asl/Ads/1002/source.mp4");
    fs::create_dir_all(legacy_content.parent().unwrap()).unwrap();
    fs::create_dir_all(legacy_ad.parent().unwrap()).unwrap();
    fs::write(&legacy_content, b"organic clip").unwrap();
    fs::write(&legacy_ad, b"ad clip").unwrap();
    fs::write(root.join("asl/hashtags.json"), b"{}").unwrap();

    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_for_teens",
        "source": "test",
        "checkedAt": 1000,
        "status": "complete",
        "videos": [
            {"postId": "1001", "topic": "asl", "hashtags": ["asl", "signlanguage"], "views": 5000, "likes": 400},
            {"postId": "1002", "topic": "asl", "title": "Sponsored app #ad", "hashtags": ["asl", "ad"], "views": 10000, "likes": 100}
        ]
    }));
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@second_creator",
        "source": "test",
        "checkedAt": 1100,
        "status": "complete",
        "videos": [
            {"postId": "1003", "topic": "asl", "hashtags": ["asl", "deafculture"], "views": 8000, "likes": 600}
        ]
    }));

    db.ok(&["organize-media"]);

    // Verify migrated paths using stable creator_id slug (`asl-for-teens`).
    let new_content = root.join("asl/asl-for-teens/tiktok/Content/1001/source.mp4");
    let new_ad = root.join("asl/asl-for-teens/tiktok/Ads/1002/source.mp4");
    assert!(new_content.is_file());
    assert!(new_ad.is_file());
    assert!(!legacy_content.exists());
    assert!(!legacy_ad.exists());
    assert!(!root.join("asl/hashtags.json").exists());

    // Verify niche-wide hashtags.json covers both creators (3 total posts).
    let niche_tags: Value =
        serde_json::from_slice(&fs::read(root.join("asl/tiktok/hashtags.json")).unwrap()).unwrap();
    assert_eq!(niche_tags["scope"], "niche");
    assert_eq!(niche_tags["platform"], "tiktok");
    assert_eq!(niche_tags["totalPosts"], 3);
    assert_eq!(niche_tags["organicPosts"], 2);
    assert_eq!(niche_tags["sponsoredPosts"], 1);

    // Verify creator-level hashtags.json covers only asl-for-teens (2 posts).
    let creator_tags: Value = serde_json::from_slice(
        &fs::read(root.join("asl/asl-for-teens/tiktok/hashtags.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(creator_tags["scope"], "creator");
    assert_eq!(creator_tags["creatorFolder"], "asl-for-teens");
    assert_eq!(creator_tags["totalPosts"], 2);
    assert_eq!(creator_tags["organicPosts"], 1);
    assert_eq!(creator_tags["sponsoredPosts"], 1);

    // Verify library reports updated attached paths.
    let lib = db.json(&["library"]);
    let v1001 = lib["videos"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["postId"] == "1001")
        .unwrap();
    assert_eq!(v1001["moviePath"], new_content.to_str().unwrap());
    assert_eq!(v1001["downloaded"], true);
}

#[test]
fn session_mode_and_label_separate_anonymous_from_authenticated_observations() {
    let db = Catalog::new();
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_for_teens",
        "source": "Firecrawl Local search",
        "sessionMode": "anonymous",
        "checkedAt": 1000,
        "status": "complete",
        "videos": [{"postId": "201", "topic": "asl", "views": 4000}]
    }));
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_for_teens",
        "source": "Firecrawl Local search",
        "sessionMode": "authenticated",
        "sessionLabel": "ASL Persona",
        "checkedAt": 1100,
        "status": "complete",
        "videos": [{"postId": "202", "topic": "asl", "views": 9000}]
    }));
    let anon_niche = db.0.path().join("niche_anon.json");
    fs::write(
        &anon_niche,
        json!({
            "platform": "tiktok",
            "query": "asl",
            "sessionMode": "anonymous",
            "suggestions": ["asl alphabet"],
            "creators": [{"handle": "cold_creator"}]
        })
        .to_string(),
    )
    .unwrap();
    db.ok(&["niche-save", anon_niche.to_str().unwrap()]);
    let auth_niche = db.0.path().join("niche_auth.json");
    fs::write(
        &auth_niche,
        json!({
            "platform": "tiktok",
            "query": "asl",
            "sessionMode": "authenticated",
            "sessionLabel": "ASL Persona",
            "suggestions": ["asl mobile app"],
            "creators": [{"handle": "warm_creator"}]
        })
        .to_string(),
    )
    .unwrap();
    db.ok(&["niche-save", auth_niche.to_str().unwrap()]);

    let lib = db.json(&["library"]);
    let videos = lib["videos"].as_array().unwrap();
    let v201 = videos.iter().find(|v| v["postId"] == "201").unwrap();
    let v202 = videos.iter().find(|v| v["postId"] == "202").unwrap();
    assert_eq!(v201["sessionMode"], "anonymous");
    assert!(v201["sessionLabel"].is_null());
    assert_eq!(v202["sessionMode"], "authenticated");
    assert_eq!(v202["sessionLabel"], "ASL Persona");

    let sugs = lib["nicheSuggestions"].as_array().unwrap();
    assert_eq!(sugs.len(), 2);
    assert!(sugs.iter().any(|s| s["sessionMode"] == "anonymous" && s["suggestion"] == "asl alphabet"));
    assert!(sugs.iter().any(|s| s["sessionMode"] == "authenticated" && s["sessionLabel"] == "ASL Persona" && s["suggestion"] == "asl mobile app"));
}

#[test]
fn marketing_crm_tagging_comments_and_ad_velocity_work_end_to_end() {
    let db = Catalog::new();
    db.ok(&["track", "@asl_for_teens", "--platform", "tiktok", "--creator", "asl-for-teens"]);
    db.ok(&["link-account", "asl-for-teens", "@ASLForTeensYT", "--platform", "youtube"]);
    db.ok(&[
        "set-outreach",
        "asl-for-teens",
        "--status",
        "negotiating",
        "--notes",
        "Quoted $400 per UGC clip",
    ]);

    // Two observations 2 days apart to verify daysActive and viewsPerDay velocity.
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_for_teens",
        "source": "test",
        "checkedAt": 100_000,
        "status": "complete",
        "videos": [{"postId": "501", "topic": "asl", "title": "ASL Bloom #ad", "views": 10000, "likes": 300}]
    }));
    db.save(&json!({
        "platform": "tiktok",
        "creator": "@asl_for_teens",
        "source": "test",
        "checkedAt": 100_000 + 2 * 86400,
        "status": "complete",
        "videos": [{"postId": "501", "topic": "asl", "title": "ASL Bloom #ad", "views": 30000, "likes": 900}]
    }));

    let decon_file = db.0.path().join("decon.json");
    fs::write(&decon_file, r#"{"hookType":"Problem / Agitation","cta":"Download free today"}"#).unwrap();
    db.ok(&[
        "tag-video",
        "501",
        "--platform",
        "tiktok",
        "--brand",
        "ASL Bloom",
        "--format",
        "UGC talking head",
        "--hook",
        "Problem / Agitation",
        "--cta",
        "Download free today",
        "--deconstruction-file",
        decon_file.to_str().unwrap(),
    ]);

    let comments_file = db.0.path().join("comments.json");
    fs::write(
        &comments_file,
        json!({
            "platform": "tiktok",
            "postId": "501",
            "comments": [
                {"author": "viewer1", "text": "Is this app free for beginners?", "likes": 42},
                {"author": "viewer2", "text": "Love the slow motion mode!", "likes": 18}
            ]
        })
        .to_string(),
    )
    .unwrap();
    db.ok(&["save-comments", comments_file.to_str().unwrap()]);

    let lib = db.json(&["library"]);
    let creator = &lib["creators"][0];
    assert_eq!(creator["outreachStatus"], "negotiating");
    assert_eq!(creator["outreachNotes"], "Quoted $400 per UGC clip");
    assert_eq!(creator["accounts"].as_array().unwrap().len(), 2);

    let video = &lib["videos"][0];
    assert_eq!(video["brand"], "ASL Bloom");
    assert_eq!(video["creativeFormat"], "UGC talking head");
    assert_eq!(video["hookType"], "Problem / Agitation");
    assert_eq!(video["ctaText"], "Download free today");
    assert_eq!(video["daysActive"], 2);
    assert_eq!(video["observationCount"], 2);
    assert_eq!(video["viewsPerDay"], 10000.0);
    assert_eq!(video["savedComments"].as_array().unwrap().len(), 2);
    assert_eq!(video["savedComments"][0]["text"], "Is this app free for beginners?");

    let snapshots = video["snapshots"].as_array().unwrap();
    assert_eq!(snapshots.len(), 2);
    assert_eq!(snapshots[0]["checkedAt"], 100_000);
    assert_eq!(snapshots[0]["views"], 10000);
    assert_eq!(snapshots[0]["likes"], 300);
    assert_eq!(snapshots[1]["checkedAt"], 100_000 + 2 * 86400);
    assert_eq!(snapshots[1]["views"], 30000);
    assert_eq!(snapshots[1]["likes"], 900);

    // Typed ValueEnum CLI validation for set-ad-override and set-topic-state
    db.ok(&["set-ad-override", "501", "--platform", "tiktok", "--state", "ad"]);
    assert_eq!(db.json(&["library"])["videos"][0]["adOverride"], true);
    db.ok(&["set-ad-override", "501", "--platform", "tiktok", "--state", "auto"]);
    assert!(db.json(&["library"])["videos"][0]["adOverride"].is_null());
    assert!(!db.cmd(&["set-ad-override", "501", "--platform", "tiktok", "--state", "bogus"]).status.success());

    db.ok(&["set-topic-state", "asl", "--state", "saved"]);
    assert_eq!(db.json(&["library"])["savedNiches"], json!(["asl"]));
    assert!(!db.cmd(&["set-topic-state", "asl", "--state", "bogus"]).status.success());

    // Custom opportunity keywords per niche (SQLite v8)
    db.ok(&[
        "add-opportunity-keyword",
        "ASL",
        "--category",
        "frustration",
        "--phrase",
        "finger spelling too fast",
    ]);
    db.ok(&[
        "add-opportunity-keyword",
        "asl",
        "--category",
        "mention",
        "--phrase",
        "lingvano",
    ]);
    let kws = db.json(&["library"])["opportunityKeywords"].as_array().unwrap().clone();
    assert_eq!(kws.len(), 2);
    assert_eq!(kws[0]["term"], "asl");
    assert_eq!(kws[0]["category"], "frustration");
    assert_eq!(kws[0]["phrase"], "finger spelling too fast");
    assert_eq!(kws[1]["category"], "mention");
    assert_eq!(kws[1]["phrase"], "lingvano");

    db.ok(&[
        "remove-opportunity-keyword",
        "asl",
        "--category",
        "mention",
        "--phrase",
        "lingvano",
    ]);
    assert_eq!(db.json(&["library"])["opportunityKeywords"].as_array().unwrap().len(), 1);
    assert!(
        !db.cmd(&[
            "add-opportunity-keyword",
            "asl",
            "--category",
            "bogus",
            "--phrase",
            "test"
        ])
        .status
        .success()
    );
}

#[test]
fn top_100_windows_rank_history_pruning_and_favorite_freeze_rules() {
    let db = Catalog::new();
    let write_sync = |name: &str, body: Value| {
        let p = db.0.path().join(name);
        fs::write(&p, body.to_string()).unwrap();
        p
    };

    // Day 1 sync on youtube_long for "adhd": v1 (#1), v2 (#10), v3 (#20), v4 (#30)
    let day1 = 1_700_000_000i64;
    let s1 = write_sync(
        "s1.json",
        json!({
            "term": "ADHD",
            "window": "youtube_long",
            "scrapedAt": day1,
            "source": "sync test",
            "entries": [
                {"rank": 1, "creator": "@creator1", "video": {"postId": "vid1", "title": "V1", "views": 100_000}},
                {"rank": 10, "creator": "@creator2", "video": {"postId": "vid2", "title": "V2", "views": 50_000}},
                {"rank": 20, "creator": "@creator3", "video": {"postId": "vid3", "title": "V3", "views": 25_000}},
                {"rank": 30, "creator": "@creator4", "video": {"postId": "vid4", "title": "V4", "views": 10_000}},
            ]
        }),
    );
    let r1: Value = serde_json::from_slice(&db.ok(&["sync-window", s1.to_str().unwrap()])).unwrap();
    assert_eq!(r1["saved"], 4);
    assert_eq!(r1["top50Count"], 4);

    // Favorite v4 so it survives dropping out of Top 100
    db.ok(&["set-favorite", "vid4", "--platform", "youtube", "--favorite", "true"]);

    // Day 2 (+2 days): v1 drops 1 -> 5, v2 drops 10 -> 60 (Top 51-100 hidden but stats updated), v3 & v4 drop out of 100
    let day2 = day1 + 2 * 86_400;
    let s2 = write_sync(
        "s2.json",
        json!({
            "term": "adhd",
            "window": "youtube_long",
            "scrapedAt": day2,
            "source": "sync test",
            "prune": true,
            "entries": [
                {"rank": 5, "creator": "@creator1", "video": {"postId": "vid1", "title": "V1", "views": 140_000}},
                {"rank": 60, "creator": "@creator2", "video": {"postId": "vid2", "title": "V2", "views": 65_000}},
            ]
        }),
    );
    let r2: Value = serde_json::from_slice(&db.ok(&["sync-window", s2.to_str().unwrap()])).unwrap();
    assert_eq!(r2["prunedCount"], 1, "non-favorited v3 must be purged from DB");
    assert_eq!(r2["droppedFavorites"], 1, "favorited v4 must be marked dropped");
    assert_eq!(r2["top50Count"], 1);
    assert_eq!(r2["top100Count"], 1);

    let lib2 = db.json(&["library"]);
    let vids2 = lib2["videos"].as_array().unwrap();
    assert!(!vids2.iter().any(|v| v["postId"] == "vid3"), "vid3 must be gone from DB");

    let v1 = vids2.iter().find(|v| v["postId"] == "vid1").unwrap();
    assert_eq!(v1["windowMemberships"][0]["status"], "top50");
    assert_eq!(v1["windowMemberships"][0]["currentRank"], 5);
    assert_eq!(v1["windowMemberships"][0]["previousRank"], 1);
    assert_eq!(v1["windowMemberships"][0]["rankDelta"], -4);
    assert_eq!(v1["windowMemberships"][0]["bestRank"], 1);
    assert_eq!(v1["windowMemberships"][0]["daysSeen"], 3);
    assert_eq!(v1["rankHistory"].as_array().unwrap().len(), 2);

    let v2 = vids2.iter().find(|v| v["postId"] == "vid2").unwrap();
    assert_eq!(v2["windowMemberships"][0]["status"], "top100");
    assert_eq!(v2["windowMemberships"][0]["currentRank"], 60);
    assert_eq!(v2["views"], 65_000, "rank 51-100 must still get its stats updated");

    let v4 = vids2.iter().find(|v| v["postId"] == "vid4").unwrap();
    assert_eq!(v4["favorite"], true);
    assert_eq!(v4["windowMemberships"][0]["status"], "dropped");
    assert!(v4["windowMemberships"][0]["currentRank"].is_null());
    assert_eq!(v4["views"], 10_000);

    // Day 3 (+3 days): dropped favorite v4 reappears at rank #65 (outside Top 50) -> MUST NOT update stats
    let day3 = day1 + 3 * 86_400;
    let s3 = write_sync(
        "s3.json",
        json!({
            "term": "adhd",
            "window": "youtube_long",
            "scrapedAt": day3,
            "source": "sync test",
            "prune": false,
            "entries": [
                {"rank": 65, "creator": "@creator4", "video": {"postId": "vid4", "title": "V4", "views": 999_999}},
            ]
        }),
    );
    let r3: Value = serde_json::from_slice(&db.ok(&["sync-window", s3.to_str().unwrap()])).unwrap();
    assert_eq!(r3["skippedFrozenFavorites"], 1);
    let lib3 = db.json(&["library"]);
    let v4_day3 = lib3["videos"].as_array().unwrap().iter().find(|v| v["postId"] == "vid4").unwrap();
    assert_eq!(v4_day3["views"], 10_000, "frozen dropped favorite must NOT update stats at rank #65");
    assert_eq!(v4_day3["windowMemberships"][0]["status"], "dropped");

    // Day 4 (+4 days): dropped favorite v4 reappears at rank #12 (inside Top 50) -> resumes stat & rank updates!
    let day4 = day1 + 4 * 86_400;
    let s4 = write_sync(
        "s4.json",
        json!({
            "term": "adhd",
            "window": "youtube_long",
            "scrapedAt": day4,
            "source": "sync test",
            "prune": false,
            "entries": [
                {"rank": 12, "creator": "@creator4", "video": {"postId": "vid4", "title": "V4", "views": 1_200_000}},
            ]
        }),
    );
    let r4: Value = serde_json::from_slice(&db.ok(&["sync-window", s4.to_str().unwrap()])).unwrap();
    assert_eq!(r4["skippedFrozenFavorites"], 0);
    let lib4 = db.json(&["library"]);
    let v4_day4 = lib4["videos"].as_array().unwrap().iter().find(|v| v["postId"] == "vid4").unwrap();
    assert_eq!(v4_day4["views"], 1_200_000, "reappearing in Top 50 must resume updating stats");
    assert_eq!(v4_day4["windowMemberships"][0]["status"], "top50");
    assert_eq!(v4_day4["windowMemberships"][0]["currentRank"], 12);

    // Per-session isolation (v10): syncing the same term/window under an authenticated account
    // must NEVER overwrite or prune Anonymous window memberships or vice versa.
    let s5_auth = write_sync(
        "s5_auth.json",
        json!({
            "term": "adhd",
            "window": "youtube_long",
            "scrapedAt": day4 + 60,
            "source": "auth sync",
            "sessionMode": "authenticated",
            "sessionLabel": "ADHD YouTube",
            "prune": true,
            "entries": [
                {"rank": 1, "creator": "@auth_creator", "video": {"postId": "auth_vid1", "title": "Auth V1", "views": 90_000}},
                {"rank": 2, "creator": "@creator4", "video": {"postId": "vid4", "title": "V4", "views": 1_250_000}},
            ]
        }),
    );
    let r5: Value = serde_json::from_slice(&db.ok(&["sync-window", s5_auth.to_str().unwrap()])).unwrap();
    assert_eq!(r5["prunedCount"], 0, "Authenticated sync must not prune Anonymous window videos");

    let lib5 = db.json(&["library"]);
    let vids5 = lib5["videos"].as_array().unwrap();
    let v4_multi = vids5.iter().find(|v| v["postId"] == "vid4").unwrap();
    let v4_mems = v4_multi["windowMemberships"].as_array().unwrap();
    assert_eq!(v4_mems.len(), 2, "vid4 must retain separate Anonymous and ADHD YouTube window memberships");
    assert!(v4_mems.iter().any(|m| m["sessionMode"] == "anonymous" && m["currentRank"] == 12));
    assert!(v4_mems.iter().any(|m| m["sessionMode"] == "authenticated" && m["sessionLabel"] == "ADHD YouTube" && m["currentRank"] == 2));
    assert_eq!(v4_multi["observedSessions"].as_array().unwrap().len(), 2);
}
