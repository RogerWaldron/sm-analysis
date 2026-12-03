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
fn playlist_import_refreshes_hashtag_exports_and_retries_failed_publications() {
    use std::os::unix::fs::PermissionsExt;

    let db = Catalog::new();
    let dir = db.0.path();
    let root = dir.join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.save(&check(1000, json!([{"postId":"42","topic":"lesson","hashtags":["old"],"views":10}])));

    let bin = dir.join("sm-analysis");
    fs::copy(env!("CARGO_BIN_EXE_sm-analysis"), &bin).unwrap();
    let helper = dir.join("sm-analysis-playlist");
    fs::write(&helper, "#!/bin/sh\nset -eu\ntest \"$1\" = list\ncat \"$INPUT_LISTING\"\n").unwrap();
    fs::set_permissions(&helper, fs::Permissions::from_mode(0o755)).unwrap();
    let import = |id: &str, views: i64| {
        let url = format!("https://www.tiktok.com/@asl/playlist/Examples-{id}");
        let input = dir.join("listing.json");
        fs::write(&input, json!({"id":id,"channel":"asl","name":"Examples","url":url,"entries":[
            {"post":{"postId":"42","hashtags":["new"],"views":views},"cursor":"0","saveAvailable":false}
        ]}).to_string()).unwrap();
        let result = Command::new(&bin).args(["creator", "--database"]).arg(dir.join("creators.sqlite3"))
            .args(["import-playlist", &url, "--report"]).env("INPUT_LISTING", input).output().unwrap();
        assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
        let report: Value = serde_json::from_slice(&result.stdout).unwrap();
        assert_eq!(report["id"], id);
        report["publicationError"].clone()
    };
    let check_exports = |tag: &str, views: i64| {
        for creator in ["", "asl"] {
            let bytes = fs::read(root.join("lesson").join(creator).join("tiktok/hashtags.json")).unwrap();
            let doc: Value = serde_json::from_slice(&bytes).unwrap();
            assert_eq!(doc["hashtags"][0]["tag"], tag);
            assert_eq!(doc["hashtags"][0]["totalViews"], views);
        }
    };
    check_exports("old", 10);
    assert!(import("123", 20).is_null());
    check_exports("new", 20);

    let index = root.join("124/index.json");
    fs::create_dir(index.parent().unwrap()).unwrap();
    fs::write(&index, r#"{"playlistId":"another"}"#).unwrap();
    let export = root.join("lesson/tiktok/hashtags.json");
    fs::remove_file(&export).unwrap();
    fs::create_dir(&export).unwrap();
    let warning = import("124", 30);
    let warning = warning.as_str().unwrap();
    assert!(warning.contains("offline index") && warning.contains("hashtag exports"), "{warning}");
    assert_eq!(db.json(&["library"])["videos"][0]["views"], 30);
    let conn = rusqlite::Connection::open(dir.join("creators.sqlite3")).unwrap();
    let pending = || conn.prepare("SELECT 1 FROM pending_hashtag_export WHERE term='lesson' AND platform='tiktok'")
        .unwrap().exists([]).unwrap();
    assert!(pending());

    fs::remove_file(&index).unwrap();
    let warning = import("124", 30);
    let warning = warning.as_str().unwrap();
    assert!(warning.contains("hashtag exports") && !warning.contains("offline index"), "{warning}");
    let published: Value = serde_json::from_slice(&fs::read(&index).unwrap()).unwrap();
    assert_eq!(published["entries"][0]["postId"], "42");

    fs::write(&index, r#"{"playlistId":"another"}"#).unwrap();
    fs::remove_dir(&export).unwrap();
    let warning = import("124", 30);
    let warning = warning.as_str().unwrap();
    assert!(warning.contains("offline index") && !warning.contains("hashtag exports"), "{warning}");
    check_exports("new", 30);
    assert!(!pending());
    fs::remove_file(index).unwrap();
    assert!(import("124", 30).is_null());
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
  printf 'WEBVTT\n\n00:01.250 --> 00:02.500\nHello\n' > "$5/subtitles.vtt"
  printf '{"downloadURL":"%s","timedSubtitles":[{"text":"Hello","source":"ASR","startSeconds":1.25,"endSeconds":2.5}],"subtitleTracks":[{"file":"subtitles.vtt","source":"ASR","language":"en-US"}]}' "$OFFERED_URL" ;;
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
        // The downloader fetches the selected bytes. Exercise both transfer and playback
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
    let root = dir.path().join("catalog.db.playlists/123");
    fs::create_dir_all(&root).unwrap();
    let index_path = root.join("index.json");
    fs::write(&index_path, r#"{"playlistId":"another"}"#).unwrap();
    let report: Value = serde_json::from_slice(&ok(&["import-playlist", list_url, "--report"])).unwrap();
    assert_eq!(report["id"], "123");
    assert!(report["publicationError"].as_str().unwrap().contains("existing index belongs to another playlist"));
    assert_eq!(serde_json::from_slice::<Value>(&ok(&["library"])).unwrap()["playlists"][0]["entries"].as_array().unwrap().len(), 3);
    let legacy = run(&["import-playlist", list_url]);
    assert!(!legacy.status.success());
    assert!(String::from_utf8_lossy(&legacy.stderr).contains("playlist stored"));
    fs::remove_file(&index_path).unwrap();
    assert_eq!(serde_json::from_slice::<Value>(&ok(&["import-playlist", list_url])).unwrap(), "123");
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
    let conn = rusqlite::Connection::open(&database).unwrap();
    conn.execute_batch("CREATE TRIGGER fail_attachment BEFORE UPDATE OF attached_movie ON video
        BEGIN SELECT RAISE(ABORT,'interrupted attachment'); END;").unwrap();
    let interrupted = run(&["download", "123", "81"]);
    assert!(String::from_utf8_lossy(&interrupted.stderr).contains("interrupted attachment"));
    conn.execute_batch("DROP TRIGGER fail_attachment").unwrap();
    let movie = root.join("81/source.mp4");
    let staged = root.join("original.mp4");
    fs::rename(&movie, &staged).unwrap();
    fs::write(&movie, b"different footage").unwrap();
    ok(&["library"]);
    let replacement = run(&["download", "123", "81"]);
    assert!(String::from_utf8_lossy(&replacement.stderr).contains("could not be verified"));
    fs::rename(&staged, &movie).unwrap();
    // The failed attachment is still absent when the offline index becomes unwritable.
    let attached = || conn.query_row(
        "SELECT attached_movie FROM video WHERE platform='tiktok' AND post='81'",
        [], |row| row.get::<_, Option<String>>(0),
    ).unwrap();
    assert_eq!(attached(), None);
    let index_path = root.join("index.json");
    let original_index = fs::read(&index_path).unwrap();
    fs::write(&index_path, r#"{"playlistId":"another"}"#).unwrap();
    let report: Value = serde_json::from_slice(&ok(&["download", "123", "81", "--report"])).unwrap();
    assert!(report["publicationError"].as_str().unwrap().contains("existing index belongs to another playlist"));
    assert_eq!(attached().as_deref(), movie.canonicalize().unwrap().to_str());
    let legacy = run(&["download", "123", "81"]);
    assert!(!legacy.status.success());
    assert!(String::from_utf8_lossy(&legacy.stderr).contains("movie saved"));
    fs::write(&index_path, original_index).unwrap();
    ok(&["download", "123", "81"]);
    assert_eq!(conn.query_row("SELECT count(*) FROM pending_movie_publication", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
    serving.join().unwrap();
    let lesson = root.join("81/lesson.json");
    let mut metadata: Value = serde_json::from_slice(&fs::read(&lesson).unwrap()).unwrap();
    assert_eq!(metadata["recordingId"], "tiktok:81");
    assert_eq!(
        metadata["subtitleTracks"],
        json!([{"file":"subtitles.vtt","source":"ASR","language":"en-US"}])
    );
    assert_eq!(
        metadata["timedSubtitles"],
        json!([{"text":"Hello","source":"ASR","startSeconds":1.25,"endSeconds":2.5}])
    );
    assert_eq!(
        fs::read_to_string(root.join("81/subtitles.vtt")).unwrap(),
        "WEBVTT\n\n00:01.250 --> 00:02.500\nHello\n"
    );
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
    fs::rename(&movie, &staged).unwrap();
    fs::write(&movie, b"replacement").unwrap();
    let before_revocation = fs::read(&index_path).unwrap();
    let previous_index: Value = serde_json::from_slice(&before_revocation).unwrap();
    assert_eq!(previous_index["entries"][2]["outcome"], "available");
    fs::write(&index_path, r#"{"playlistId":"another"}"#).unwrap();
    let failed_publication = run(&["download", "123", "83"]);
    assert!(!failed_publication.status.success());
    let message = String::from_utf8_lossy(&failed_publication.stderr);
    assert!(message.contains("does not offer Save video") && message.contains("another playlist"), "{message}");
    let library: Value = serde_json::from_slice(&ok(&["library"])).unwrap();
    assert_eq!(library["playlists"][0]["entries"][2]["saveAvailable"], false);
    fs::write(&index_path, before_revocation).unwrap();
    let revoked = run(&["download", "123", "83"]);
    assert!(!revoked.status.success());
    assert!(String::from_utf8_lossy(&revoked.stderr).contains("does not offer Save video"));
    let index: Value = serde_json::from_slice(&fs::read(root.join("index.json")).unwrap()).unwrap();
    assert_eq!(index["entries"][2]["outcome"], "saveUnavailable");
    assert_eq!(index["entries"][0]["outcome"], "available");
    fs::rename(&staged, &movie).unwrap();
    let report: Value = serde_json::from_slice(&ok(&["download", "123", "81", "--report"])).unwrap();
    assert_eq!(report, json!({"publicationError":null}));
    let restored: Value = serde_json::from_slice(&fs::read(&index_path).unwrap()).unwrap();
    assert_eq!(restored["entries"][0]["outcome"], "downloaded");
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
fn organizing_an_interrupted_first_download_requires_the_reserved_movie() {
    use std::os::unix::fs::MetadataExt;
    let db = Catalog::new();
    let root = db.0.path().join("media");
    let lesson = root.join("coffee/author/youtube/Content/first000001");
    fs::create_dir_all(&lesson).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let movie = lesson.canonicalize().unwrap().join("source.mp4");
    fs::write(&movie, b"original").unwrap();
    let meta = fs::metadata(&movie).unwrap();
    let stamp = format!("{}:{}:{}:{}:{}", meta.dev(), meta.ino(), meta.len(), meta.mtime(), meta.mtime_nsec());
    fs::write(lesson.join("lesson.json"), r#"{"platform":"youtube","postId":"first000001","creator":"author","topic":"coffee"}"#).unwrap();
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute("INSERT INTO pending_movie_publication(platform,post,path,identity) VALUES ('youtube','first000001',?1,?2)",
        [movie.to_str().unwrap(), &stamp]).unwrap();
    let backup = root.join("original.mov");
    fs::rename(&movie, &backup).unwrap();
    fs::write(&movie, b"replacement").unwrap();
    db.ok(&["organize-media"]);
    assert_eq!(db.json(&["library"])["videos"], json!([]));
    db.ok(&["delete-topic", "coffee"]);
    assert_eq!(fs::read(&movie).unwrap(), b"replacement");
    assert_eq!(conn.query_row("SELECT count(*) FROM pending_movie_publication", [], |r| r.get::<_, i64>(0)).unwrap(), 1);
    fs::rename(&backup, &movie).unwrap();
    db.ok(&["organize-media"]);
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    assert_eq!(conn.query_row("SELECT count(*) FROM pending_movie_publication", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
}

#[test]
fn organizer_retries_only_its_own_installed_copy() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let original = root.join("legacy.mov");
    fs::write(&original, b"original").unwrap();
    db.save(&check(50, json!([{"postId":"42","topic":"coffee","moviePath":original}])));
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute_batch("CREATE TRIGGER fail_attach BEFORE UPDATE OF attached_movie ON video
        BEGIN SELECT RAISE(ABORT,'test interruption'); END;").unwrap();
    assert!(String::from_utf8_lossy(&db.cmd(&["organize-media"]).stderr).contains("test interruption"));
    conn.execute_batch("DROP TRIGGER fail_attach").unwrap();
    let dest = root.canonicalize().unwrap().join("coffee/asl/tiktok/Content/42/source.mp4");
    let installed = root.join("staged.mov");
    fs::rename(&dest, &installed).unwrap();
    fs::write(&dest, b"replacement").unwrap();
    assert!(!db.cmd(&["organize-media"]).status.success());
    assert_eq!(fs::read(&original).unwrap(), b"original");
    assert_eq!(fs::read(&dest).unwrap(), b"replacement");
    fs::rename(&installed, &dest).unwrap();
    db.ok(&["organize-media"]);
    assert_eq!(db.json(&["library"])["videos"][0]["moviePath"], dest.to_str().unwrap());
    assert!(!original.exists());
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
    let day2_entries: Vec<_> = (1..=60).map(|rank| match rank {
        5 => json!({"rank":5,"creator":"@creator1","video":{"postId":"vid1","title":"V1","views":140_000}}),
        60 => json!({"rank":60,"creator":"@creator2","video":{"postId":"vid2","title":"V2","views":65_000}}),
        _ => ranked(100 + rank, rank),
    }).collect();
    let s2 = write_sync(
        "s2.json",
        json!({
            "term": "adhd",
            "window": "youtube_long",
            "scrapedAt": day2,
            "source": "sync test",
            "prune": true,
            "complete": true,
            "entries": day2_entries
        }),
    );
    let r2: Value = serde_json::from_slice(&db.ok(&["sync-window", s2.to_str().unwrap()])).unwrap();
    assert_eq!(r2["prunedCount"], 1, "non-favorited v3 must be purged from DB");
    assert_eq!(r2["droppedFavorites"], 1, "favorited v4 must be marked dropped");
    assert_eq!(r2["top50Count"], 50);
    assert_eq!(r2["top100Count"], 10);

    let lib2 = db.json(&["library"]);
    let vids2 = lib2["videos"].as_array().unwrap();
    assert!(!vids2.iter().any(|v| v["postId"] == "vid3"), "vid3 must be gone from DB");

    let v1 = vids2.iter().find(|v| v["postId"] == "vid1").unwrap();
    assert_eq!(v1["windowMemberships"][0]["status"], "top50");
    assert_eq!(v1["windowMemberships"][0]["currentRank"], 5);
    assert_eq!(v1["windowMemberships"][0]["previousRank"], 1);
    assert_eq!(v1["windowMemberships"][0]["rankDelta"], -4);
    assert_eq!(v1["windowMemberships"][0]["bestRank"], 1);
    assert_eq!(v1["windowMemberships"][0]["daysSeen"], 2);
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
            "complete": true,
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

fn ranked(post: usize, rank: usize) -> Value {
    json!({"rank": rank, "creator": "author", "video": {"postId": format!("v{post}"), "views": 100}})
}

impl Catalog {
    fn submit_json(&self, command: &str, body: &Value) -> Vec<u8> {
        let path = self.0.path().join("request.json");
        fs::write(&path, body.to_string()).unwrap();
        self.ok(&[command, path.to_str().unwrap()])
    }

    fn sync(&self, at: i64, entries: Vec<Value>, options: Value) -> Value {
        let mut body = json!({"term": "topic", "window": "youtube_long", "source": "test",
                              "scrapedAt": at, "entries": entries});
        body.as_object_mut()
            .unwrap()
            .extend(options.as_object().unwrap().clone());
        serde_json::from_slice(&self.submit_json("sync-window", &body)).unwrap()
    }
}

#[test]
fn only_a_complete_valid_window_prunes_missing_posts() {
    let db = Catalog::new();
    let hundred = || (1..=100).map(|i| ranked(i, i)).collect();
    db.sync(1000, hundred(), json!({}));
    let partial = db.sync(
        2000,
        (1..=10).map(|i| ranked(i, i)).collect(),
        json!({"prune": true}),
    );
    assert_eq!(partial["prunedCount"], 0);
    assert_eq!(
        db.json(&["library"])["videos"].as_array().unwrap().len(),
        100
    );

    let mut next: Vec<_> = (1..100).map(|i| ranked(i, i)).collect();
    next.push(ranked(101, 100));
    let interrupted = db.sync(3000, next.clone(), json!({"complete": false}));
    assert_eq!(interrupted["prunedCount"], 0);
    let mut invalid = next.clone();
    invalid[0]["creator"] = json!("wrong_author");
    let rejected = db.sync(3500, invalid, json!({"complete": true}));
    assert_eq!(rejected["errors"].as_array().unwrap().len(), 1);
    assert_eq!(rejected["prunedCount"], 0);
    assert_eq!(db.sync(4000, next, json!({}))["prunedCount"], 1);
    let videos = db.json(&["library"])["videos"].as_array().unwrap().clone();
    assert_eq!(videos.len(), 100);
    assert!(!videos.iter().any(|v| v["postId"] == "v100"));
}

#[test]
fn a_gapped_complete_window_allows_a_corrected_retry_at_the_same_time() {
    let db = Catalog::new();
    db.sync(1000, vec![ranked(1, 1)], json!({}));
    let options = json!({"complete":true});
    for malformed in [vec![ranked(2, 99)], vec![ranked(2, 99), ranked(2, 100)], vec![ranked(1, 1), ranked(2, 1)]] {
        let rejected = db.sync(2000, malformed, options.clone());
        assert_eq!(rejected["prunedCount"], 0);
        assert_eq!(rejected["saved"], 0);
        assert!(rejected["errors"][0].as_str().unwrap().contains("consecutive"));
    }
    assert_eq!(db.json(&["library"])["videos"][0]["postId"], "v1");
    let retry = db.sync(2000, vec![ranked(1, 1), ranked(2, 2)], options);
    assert_eq!(retry["errors"], json!([]));
    assert_eq!(retry["saved"], 2);
}

#[test]
fn native_ranking_topic_spelling_survives_deletion_and_upgrade() {
    for upgrade_after_deletion in [false, true] {
        let db = Catalog::new();
        let mut entry = ranked(1, 1);
        entry["video"]["topic"] = json!("Cafe\u{301}");
        let options = json!({"term":"coffee"});
        db.sync(1000, vec![entry.clone()], options.clone());
        db.ok(&["delete-topic", "Café"]);
        if upgrade_after_deletion {
            let db_file = db.0.path().join("creators.sqlite3");
            rusqlite::Connection::open(db_file).unwrap().execute_batch(
                "DROP TABLE window_digest_topic; DROP TABLE format_observation; PRAGMA user_version=24;"
            ).unwrap();
        }
        entry["video"]["topic"] = json!("Café");
        assert_eq!(db.sync(1000, vec![entry.clone()], options.clone())["errors"], json!([]));
        entry["video"]["views"] = json!(999);
        assert_eq!(db.sync(1000, vec![entry], options)["saved"], 0);
    }
}

#[test]
fn historical_shorts_pruning_is_independent_of_a_later_format_correction() {
    for (correction_first, upgrade) in [(false, false), (true, false), (false, true), (true, true)] {
        let db = Catalog::new();
        let media = db.0.path().join("media");
        fs::create_dir(&media).unwrap();
        db.ok(&["media-folder", media.to_str().unwrap()]);
        let record = |time, topic, format: Option<&str>, confirmed| {
            let mut check = json!({"platform":"youtube","creator":"author","checkedAt":time,"status":"complete",
                "source":"test","singlePost":true,"videos":[{"postId":"v1","topic":topic,"creativeFormat":format,"formatConfirmed":confirmed}]});
            if confirmed {
                check["sessionMode"] = json!("authenticated");
                check["sessionLabel"] = json!("Work");
            }
            db.save(&check);
        };
        record(50, "neutral", None, false);
        record(100, "coffee", Some("YouTube Short"), false);
        if correction_first { record(300, "tea", Some("YouTube Long-Form"), true); }
        if upgrade {
            let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
            conn.execute_batch("DROP TABLE format_observation; DROP TABLE window_digest_topic; PRAGMA user_version=24;").unwrap();
        }
        db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
        if !correction_first { record(300, "tea", Some("YouTube Long-Form"), true); }
        record(400, "tea", Some("YouTube Short"), true);
        let export: Value = serde_json::from_slice(&fs::read(media.join("coffee/youtube/hashtags.json")).unwrap()).unwrap();
        assert_eq!(export["totalPosts"], 1);
    }
}

#[test]
fn a_contradictory_format_cannot_seal_either_youtube_window() {
    for (window, wrong) in [("youtube_shorts", "YouTube Long-Form"), ("youtube_long", "YouTube Short")] {
        let db = Catalog::new();
        let options = json!({"window":window,"complete":true});
        db.sync(100, vec![ranked(1, 1)], options.clone());
        let mut bad = ranked(2, 2);
        bad["video"]["creativeFormat"] = json!(wrong);
        let rejected = db.sync(200, vec![ranked(3, 1), bad], options.clone());
        assert_eq!(rejected["saved"], 0);
        assert!(!rejected["errors"].as_array().unwrap().is_empty());
        assert_eq!(db.json(&["library"])["videos"].as_array().unwrap().len(), 1);
        assert_eq!(db.sync(200, vec![ranked(1, 1)], options)["errors"], json!([]));
    }
}

#[test]
fn historical_checks_and_future_memberships_use_event_time() {
    for (late, future_first, favorite) in [
        (false, false, false), (true, false, false),
        (false, false, true), (false, true, true), (true, true, true),
    ] {
        let db = Catalog::new();
        let media = db.0.path().join("media");
        fs::create_dir(&media).unwrap();
        db.ok(&["media-folder", media.to_str().unwrap()]);
        let observation = |at, topic, format: Option<&str>| json!({"platform":"youtube","creator":"author",
            "source":"test","status":"complete","singlePost":true,"checkedAt":at,
            "videos":[{"postId":"v1","topic":topic,"creativeFormat":format}]});
        db.save(&observation(50, "neutral", None));
        let coffee = observation(100, "coffee", Some("YouTube Short"));
        let shorts = json!({"term":"coffee","window":"youtube_shorts","complete":true});
        let long = json!({"term":"coffee","window":"youtube_long","complete":true});
        if favorite {
            db.ok(&["set-favorite","v1","--platform","youtube","--favorite","true"]);
        }
        if !late { db.save(&coffee); }
        if future_first { db.sync(300, vec![ranked(1, 1)], long.clone()); }
        db.sync(200, vec![ranked(2, 1)], shorts.clone());
        if late {
            db.submit_json("record-checks", &json!([coffee]));
            db.save(&coffee);
        }
        if !future_first && favorite { db.sync(300, vec![ranked(1, 1)], long); }
        db.sync(200, vec![ranked(2, 1)], shorts);
        if favorite {
            let library = db.json(&["library"]);
            let post = library["videos"].as_array().unwrap().iter().find(|p| p["postId"]=="v1").unwrap();
            let windows = post["windowMemberships"].as_array().unwrap();
            assert!(windows.iter().any(|m| m["window"]=="youtube_shorts" && m["status"]=="dropped"));
            assert!(windows.iter().any(|m| m["window"]=="youtube_long" && m["currentRank"]==1));
        } else {
            let export: Value = serde_json::from_slice(&fs::read(media.join("coffee/youtube/hashtags.json")).unwrap()).unwrap();
            assert_eq!(export["totalPosts"], 1);
        }
    }
}

#[test]
fn historical_short_uses_the_handle_seen_in_the_ranked_account() {
    for owner_first in [true, false] {
        let db = Catalog::new();
        let sight = |owner, at, topic, work, format: Option<&str>| {
            let mut check = json!({"platform":"youtube","creator":owner,"checkedAt":at,"singlePost":true,
                "source":"test","status":"complete","videos":[{"postId":"first","topic":topic,
                    "creativeFormat":format,"formatConfirmed":format.is_some()}]});
            if work {
                check["sessionMode"] = json!("authenticated");
                check["sessionLabel"] = json!("Work");
            }
            db.save(&check);
        };
        sight("youtube_shorts", 50, "neutral", false, None);
        sight("youtube_shorts", 100, "coffee", false, None);
        if owner_first { sight("author", 300, "tea", true, None); }
        db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
        if !owner_first { sight("author", 300, "tea", true, None); }
        sight("author", 400, "tea", true, Some("YouTube Short"));
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        assert_eq!(conn.query_row("SELECT removed_at FROM window_removal WHERE term='coffee' AND post='first'",
            [], |r| r.get::<_, i64>(0)).unwrap(), 200);
    }
}

#[test]
fn format_migration_verifies_original_scope_and_path_spelling_before_pinning() {
    for (version, single, playlist, alias) in [(24, true, None, true), (24, false, None, true),
        (24, false, Some("https://example.org/list"), true), (25, false, None, false)] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let physical = root.join("physical");
        let link = root.join("alias");
        fs::create_dir_all(&physical).unwrap();
        std::os::unix::fs::symlink(&physical, &link).unwrap();
        fs::write(physical.join("clip.mov"), b"movie").unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let movie = if alias { link.join("clip.mov") } else { physical.join("clip.mov").canonicalize().unwrap() };
        let mut videos = vec![json!({"postId":"first","topic":"coffee","creativeFormat":"YouTube Short","moviePath":movie})];
        if playlist.is_some() {
            videos.push(json!({"postId":"another","views":7,"creativeFormat":"YouTube Long-Form"}));
            videos.push(json!({"postId":"third","hashtags":["other"]}));
        }
        db.save(&json!({"platform":"youtube","creator":"author","checkedAt":100,"source":"test","status":"complete",
            "singlePost":single,"playlistUrl":playlist,"videos":videos}));
        db.save(&json!({"platform":"youtube","creator":"author","checkedAt":300,"source":"test","status":"complete",
            "singlePost":true,"videos":[{"postId":"first","topic":"tea","creativeFormat":"YouTube Long-Form","formatConfirmed":true}]}));
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        if version == 24 {
            conn.execute_batch("DROP TABLE format_observation; DROP TABLE window_digest_topic;").unwrap();
            conn.execute("UPDATE observation SET movie=?1 WHERE topic='coffee'", [movie.to_str()]).unwrap();
        } else {
            conn.execute("DELETE FROM format_observation WHERE checked=100", []).unwrap();
        }
        conn.pragma_update(None, "user_version", version).unwrap();
        let report = db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
        assert_eq!(report["errors"], json!([]));
        assert!(conn.prepare("SELECT 1 FROM format_observation WHERE post='first' AND checked=100 AND format='YouTube Short'")
            .unwrap().exists([]).unwrap(), "version {version}, single {single}, playlist {playlist:?}, alias {alias}");
        assert_eq!(conn.query_row("SELECT removed_at FROM window_removal WHERE term='coffee' AND post='first'",
            [], |r| r.get::<_, i64>(0)).unwrap(), 200);
    }
}

#[test]
fn a_direct_shorts_cache_hit_requires_its_acquired_movie() {
    for replace in [false, true] {
        let db = Catalog::new();
        let media = db.0.path().join("media");
        let lesson = media.join("tea/author/youtube/Content/first000001");
        fs::create_dir_all(&lesson).unwrap();
        db.ok(&["media-folder", media.to_str().unwrap()]);
        let movie = lesson.join("source.mp4");
        fs::write(&movie, b"original").unwrap();
        db.save(&json!({"platform":"youtube","creator":"author","source":"test","checkedAt":100,"status":"complete",
            "singlePost":true,"videos":[{"postId":"first000001","topic":"tea","moviePath":movie,"creativeFormat":"YouTube Long-Form"}]}));
        if replace {
            fs::rename(&movie, media.join("backup.mov")).unwrap();
            fs::write(&movie, b"other footage").unwrap();
        }
        let result = db.cmd(&["download-url","https://www.youtube.com/shorts/first000001","--topic","tea"]);
        assert_eq!(result.status.success(), !replace);
        let video = &db.json(&["library"])["videos"][0];
        assert_eq!(video["downloaded"], !replace);
        assert_eq!(video["moviePath"].is_null(), replace);
        let format = video["creativeFormat"].clone();
        assert_eq!(format, if replace { "YouTube Long-Form" } else { "YouTube Short" });
        db.ok(&["delete-topic", "tea"]);
        assert_eq!(movie.exists(), replace);
        if replace { assert_eq!(fs::read(movie).unwrap(), b"other footage"); }
    }
}

#[cfg(unix)]
#[test]
fn redirecting_a_directory_alias_preserves_the_other_movie() {
    for legacy in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let a = root.join("a");
        let b = root.join("b");
        fs::create_dir_all(&a).unwrap();
        fs::create_dir(&b).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let alias = root.join("current");
        std::os::unix::fs::symlink(&a, &alias).unwrap();
        fs::write(a.join("clip.mov"), b"acquired").unwrap();
        fs::write(b.join("clip.mov"), b"other footage").unwrap();
        db.save(&check(100, json!([{"postId":"42","topic":"tea","moviePath":alias.join("clip.mov")}])));
        if legacy {
            let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
            conn.execute("UPDATE observation SET movie=?1", [alias.join("clip.mov").to_str()]).unwrap();
            conn.execute_batch("DROP TABLE window_digest_topic; DROP TABLE format_observation; PRAGMA user_version=24;").unwrap();
        }
        fs::remove_file(&alias).unwrap();
        std::os::unix::fs::symlink(&b, &alias).unwrap();
        db.ok(&["organize-media"]);
        db.ok(&["delete-topic", "tea"]);
        assert_eq!(fs::read(b.join("clip.mov")).unwrap(), b"other footage");
    }
}

#[test]
fn rejected_owner_never_becomes_an_accepted_retry() {
    let db = Catalog::new();
    db.sync(1000, vec![ranked(1, 1)], json!({}));
    let mut invalid = ranked(1, 20);
    invalid["creator"] = json!("wrong_author");
    for _ in 0..2 {
        let report = db.sync(2000, vec![invalid.clone(), ranked(2, 2)], json!({}));
        assert_eq!(report["errors"].as_array().unwrap().len(), 1);
        assert_eq!(report["saved"], 1);
    }
    let lib = db.json(&["library"]);
    let video = lib["videos"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["postId"] == "v1")
        .unwrap();
    assert_eq!(video["windowMemberships"][0]["currentRank"], 1);
    assert_eq!(video["observationCount"], 1);
    let sql = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    let checks: i64 = sql
        .query_row(
            "SELECT COUNT(*) FROM account_check WHERE handle='wrong_author'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(checks, 0);
}

#[test]
fn late_windows_preserve_current_membership_and_pruning() {
    for order in [[1000, 2000], [2000, 1000]] {
        let db = Catalog::new();
        for at in order {
            let entries = if at == 1000 {
                vec![ranked(1, 70)]
            } else {
                vec![ranked(1, 2), ranked(2, 1)]
            };
            db.sync(at, entries, json!({"prune": true, "complete": at == 2000}));
        }
        let lib = db.json(&["library"]);
        let videos = lib["videos"].as_array().unwrap();
        assert_eq!(videos.len(), 2);
        let video = videos.iter().find(|v| v["postId"] == "v1").unwrap();
        let m = &video["windowMemberships"][0];
        assert_eq!(
            (m["firstSeenAt"].as_i64(), m["lastSeenAt"].as_i64()),
            (Some(1000), Some(2000))
        );
        assert_eq!(
            (m["currentRank"].as_i64(), m["status"].as_str()),
            (Some(2), Some("top50"))
        );
        assert_eq!(video["rankHistory"].as_array().unwrap().len(), 2);
        db.ok(&[
            "set-favorite",
            "v1",
            "--platform",
            "youtube",
            "--favorite",
            "true",
        ]);
        db.sync(
            3000,
            vec![ranked(3, 1)],
            json!({"prune": true, "complete": true}),
        );
        db.sync(
            2500,
            vec![ranked(1, 2), ranked(2, 1)],
            json!({"prune": true, "complete": true}),
        );
        let after = db.json(&["library"]);
        let videos = after["videos"].as_array().unwrap();
        assert_eq!(videos.len(), 2);
        assert!(!videos.iter().any(|v| v["postId"] == "v2"));
        assert_eq!(
            videos.iter().find(|v| v["postId"] == "v1").unwrap()["windowMemberships"][0]["status"],
            "dropped"
        );
    }
}

#[test]
fn session_metrics_are_computed_before_chart_truncation() {
    let db = Catalog::new();
    let observed = |at, label: Option<&str>, views| {
        let mut input = check(at, json!([{"postId": "123", "views": views}]));
        if let Some(label) = label {
            input["sessionMode"] = json!("authenticated");
            input["sessionLabel"] = json!(label);
        }
        db.save(&input);
    };
    observed(1000, None, 100);
    observed(2000, Some("Work"), 900);
    for n in 0..65 {
        observed(3000 + n, Some("Personal"), 1000 + n);
    }
    let lib = db.json(&["library"]);
    let video = &lib["videos"][0];
    assert_eq!(video["snapshots"].as_array().unwrap().len(), 60);
    let scopes = video["scopedMetrics"].as_array().unwrap();
    let anon = scopes
        .iter()
        .find(|s| s["sessionMode"] == "anonymous")
        .unwrap();
    assert_eq!(anon["snapshots"][0]["views"], 100);
    assert_eq!(anon["observationCount"], 1);
    assert!(anon["previousViews"].is_null());
    let work = scopes
        .iter()
        .find(|s| s["sessionLabel"] == "Work" && s["allAccounts"] == false)
        .unwrap();
    assert_eq!(work["snapshots"][0]["views"], 900);
    assert!(work["previousViews"].is_null());
    let accounts = scopes.iter().find(|s| s["allAccounts"] == true).unwrap();
    assert_eq!(accounts["firstObservedAt"], 2000);
    assert_eq!(accounts["observationCount"], 66);
    assert_eq!(accounts["previousViews"], 1063);
    assert_eq!(accounts["snapshots"].as_array().unwrap().len(), 60);
}

#[test]
fn named_niche_refreshes_replace_only_their_own_rows() {
    let db = Catalog::new();
    for (label, unique) in [
        ("Work", "old"),
        ("Personal", "private"),
        ("work", "updated"),
    ] {
        db.submit_json("niche-save", &json!({"platform": "tiktok", "query": "coffee",
            "sessionMode": "authenticated", "sessionLabel": label, "suggestions": ["shared", unique],
            "creators": [{"handle": "shared"}, {"handle": unique}]}));
    }
    let lib = db.json(&["library"]);
    for (key, field) in [
        ("nicheSuggestions", "suggestion"),
        ("nicheCreators", "handle"),
    ] {
        let rows = lib[key].as_array().unwrap();
        assert_eq!(rows.len(), 4);
        assert!(
            rows.iter()
                .any(|r| r["sessionLabel"] == "work" && r[field] == "updated")
        );
        assert!(
            rows.iter()
                .any(|r| r["sessionLabel"] == "Personal" && r[field] == "private")
        );
        assert_eq!(rows.iter().filter(|r| r[field] == "shared").count(), 2);
    }
}

#[test]
fn upgrading_v11_preserves_scope_and_recovers_chronological_rank() {
    let db = Catalog::new();
    let path = db.0.path().join("creators.sqlite3");
    {
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch(include_str!("../src/tiktok/schema.sql")).unwrap();
        conn.execute_batch(
            "INSERT INTO creator(id, display_name) VALUES ('a','author');
             INSERT INTO creator_account VALUES ('youtube','author','a',NULL);
             INSERT INTO video(platform,post,handle) VALUES ('youtube','v1','author');
             INSERT INTO account_check(id,platform,handle,checked,scope,status,source,digest) VALUES
                 (1,'youtube','author',1000,'post:v1','complete','test','first'),
                 (2,'youtube','author',2000,'post:v1','complete','test','next');
             INSERT INTO observation(check_id,platform,post,tags_known) VALUES (1,'youtube','v1',0),(2,'youtube','v1',0);
             INSERT INTO rank_snapshot VALUES ('topic','youtube_long','anonymous','','youtube','v1',1000,70),
                 ('topic','youtube_long','anonymous','','youtube','v1',2000,4);
             INSERT INTO window_membership VALUES ('topic','youtube_long','anonymous','','youtube','v1','top50',4,1000,2000);"
        ).unwrap();
        conn.execute_batch(
            "DROP TABLE window_sync_time;
             DROP TABLE niche_suggestion;
             DROP TABLE niche_creator;
             CREATE TABLE niche_suggestion(platform TEXT, query TEXT, session_mode TEXT,
                 session_label TEXT, suggestion TEXT, position INTEGER, scraped_at INTEGER,
                 PRIMARY KEY(platform,query,session_mode,suggestion));
             CREATE TABLE niche_creator(platform TEXT, query TEXT, session_mode TEXT,
                 session_label TEXT, handle TEXT, display_name TEXT, followers TEXT, bio TEXT,
                 position INTEGER, scraped_at INTEGER, PRIMARY KEY(platform,query,session_mode,handle));
             INSERT INTO niche_suggestion VALUES ('youtube','topic','anonymous',NULL,'one',0,1000);
             INSERT INTO niche_creator VALUES ('youtube','topic','authenticated','Work','one',NULL,NULL,NULL,0,1000);
             UPDATE window_membership SET status='top100',current_rank=70,first_seen_at=2000;
             PRAGMA user_version=11;",
        ).unwrap();
    }
    let lib = db.json(&["library"]);
    assert!(lib["nicheSuggestions"][0]["sessionLabel"].is_null());
    assert_eq!(lib["nicheCreators"][0]["sessionLabel"], "Work");
    let m = &lib["videos"][0]["windowMemberships"][0];
    assert_eq!(m["status"], "top50");
    assert_eq!(m["currentRank"], 4);
    assert_eq!(m["firstSeenAt"], 1000);
    assert_eq!(m["lastSeenAt"], 2000);
    db.submit_json("niche-save", &json!({"platform":"youtube","query":"topic","sessionMode":"authenticated",
        "sessionLabel":"Personal","creators":[{"handle":"one"}]}));
    assert_eq!(db.json(&["library"])["nicheCreators"].as_array().unwrap().len(), 2);
    let conn = rusqlite::Connection::open(path).unwrap();
    let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0)).unwrap();
    assert_eq!(version, 37);
}

#[test]
fn complete_removal_preserves_other_topics_and_later_sightings() {
    let mut expected = None;
    for order in [[2000, 3000], [3000, 2000]] {
        let db = Catalog::new();
        db.sync(
            1000,
            vec![ranked(1, 1), ranked(2, 2), ranked(3, 3)],
            json!({}),
        );
        db.save(&json!({"platform":"youtube","creator":"author","source":"manual","singlePost":true,
            "checkedAt":1500,"status":"complete","videos":[{"postId":"v1","topic":"other","views":42}]}));
        for at in order {
            let complete = at == 2000;
            let entry = if complete { ranked(4, 1) } else { ranked(2, 1) };
            db.sync(at, vec![entry], json!({"complete":complete}));
        }
        db.sync(1501, vec![ranked(2, 70)], json!({"complete":false}));
        let lib = db.json(&["library"]);
        let cards = lib["videos"].as_array().unwrap();
        let v1 = cards.iter().find(|v| v["postId"] == "v1").unwrap();
        assert_eq!(v1["topic"], "other");
        assert_eq!(v1["views"], 42);
        assert!(v1["windowMemberships"].as_array().unwrap().is_empty());
        assert!(
            cards
                .iter()
                .any(|v| v["postId"] == "v2" && v["windowMemberships"][0]["lastSeenAt"] == 3000)
        );
        let v2 = cards.iter().find(|v| v["postId"] == "v2").unwrap();
        assert_eq!(v2["observationCount"], 1);
        assert_eq!(v2["windowMemberships"][0]["firstSeenAt"], 3000);
        let state = json!([v2["windowMemberships"], v2["rankHistory"], v2["snapshots"]]);
        assert_eq!(expected.get_or_insert(state.clone()), &state);
        assert!(!cards.iter().any(|v| v["postId"] == "v3"));
    }
}

#[test]
fn favorite_freeze_follows_observation_time_across_restarts() {
    let mut expected = None;
    for order in [
        [2, 3, 4, 5],
        [5, 4, 3, 2],
        [2, 5, 4, 3],
        [5, 2, 3, 4],
        [4, 3, 2, 5],
    ] {
        let db = Catalog::new();
        db.sync(1000, vec![ranked(1, 1)], json!({}));
        db.ok(&[
            "set-favorite",
            "v1",
            "--platform",
            "youtube",
            "--favorite",
            "true",
        ]);
        for t in order {
            let mut entry = match t {
                2 => ranked(2, 1),  // favorite absent from this complete window
                3 => ranked(1, 90), // still frozen
                4 => ranked(1, 4),  // re-entry
                _ => ranked(1, 70),
            };
            entry["video"]["views"] = json!(t * 1000);
            let report = db.sync(t * 1000, vec![entry], json!({"complete":t == 2}));
            assert_eq!(report["errors"], json!([]));
        }
        let lib = db.json(&["library"]);
        let card = lib["videos"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["postId"] == "v1")
            .unwrap();
        assert_eq!(card["windowMemberships"][0]["currentRank"], 70);
        assert_eq!(card["views"], 5000);
        assert_eq!(card["observationCount"], 3);
        let result = json!([
            card["windowMemberships"],
            card["rankHistory"],
            card["snapshots"],
            db.json(&["history", "v1", "--platform", "youtube"])
        ]);
        assert_eq!(result[3].as_array().unwrap().len(), 3);
        assert!(
            result[3]
                .as_array()
                .unwrap()
                .iter()
                .all(|v| v["checkedAt"] != 3000)
        );
        assert_eq!(expected.get_or_insert(result.clone()), &result);
    }
}

#[test]
fn concurrent_session_checks_replay_and_keep_independent_rank_series() {
    let db = Catalog::new();
    let work = json!({"sessionMode":"authenticated","sessionLabel":"Work"});
    for _ in 0..2 {
        for (rank, scope) in [(8, json!({})), (1, work.clone())] {
            let report = db.sync(1000, vec![ranked(1, rank)], scope);
            assert_eq!(report["errors"], json!([]));
        }
    }
    for t in 1001..1122 {
        db.sync(t, vec![ranked(1, 2)], work.clone());
    }
    let card = &db.json(&["library"])["videos"][0];
    assert_eq!(card["observationCount"], 123);
    let history = card["rankHistory"].as_array().unwrap();
    assert_eq!(history.len(), 121);
    assert_eq!(
        history
            .iter()
            .filter(|r| r["sessionMode"] == "anonymous" && r["rank"] == 8)
            .count(),
        1
    );
}

#[test]
fn niche_lists_use_the_same_unicode_identity_after_upgrade_and_refresh() {
    let db = Catalog::new();
    let path = db.0.path().join("creators.sqlite3");
    {
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch(include_str!("../src/tiktok/schema.sql"))
            .unwrap();
        conn.execute_batch("INSERT INTO creator(id,display_name) VALUES ('a','author');
            INSERT INTO creator_account VALUES ('youtube','author','a',NULL);
            INSERT INTO video(platform,post,handle) VALUES ('youtube','v1','author');
            INSERT INTO account_check(id,platform,handle,checked,scope,status,source,digest)
            VALUES (42,'youtube','author',1000,'post:v1','complete','test','legacy');
            INSERT INTO observation(check_id,platform,post,tags_known,views) VALUES (42,'youtube','v1',1,17);
            INSERT INTO hashtag VALUES (42,'youtube','v1','original');").unwrap();
        for (time, label, value) in [(1000, "CAFÉ", "old"), (2000, "café", "new")] {
            conn.execute("INSERT INTO niche_suggestion VALUES ('youtube','topic','authenticated',?1,?2,0,?3)",
                rusqlite::params![label,value,time]).unwrap();
            conn.execute("INSERT INTO niche_creator VALUES ('youtube','topic','authenticated',?1,?2,NULL,NULL,NULL,0,?3)",
                rusqlite::params![label,value,time]).unwrap();
        }
    }
    for _ in 0..2 {
        assert_eq!(
            db.sync(
                1000,
                vec![ranked(1, 1)],
                json!({"sessionMode":"authenticated","sessionLabel":"Work"})
            )["errors"],
            json!([])
        );
    }
    let history = db.json(&["history", "v1", "--platform", "youtube"]);
    assert_eq!(history.as_array().unwrap().len(), 2);
    assert_eq!(history[0]["views"], 17);
    let migrated = rusqlite::Connection::open(&path).unwrap();
    assert_eq!(
        migrated
            .query_row("SELECT tag FROM hashtag WHERE check_id=42", [], |r| r
                .get::<_, String>(0))
            .unwrap(),
        "original"
    );
    assert!(
        !migrated
            .prepare("PRAGMA foreign_key_check")
            .unwrap()
            .exists([])
            .unwrap()
    );
    assert_eq!(
        migrated
            .query_row("PRAGMA integrity_check", [], |r| r.get::<_, String>(0))
            .unwrap(),
        "ok"
    );
    for value in ["new", "fresh"] {
        if value == "fresh" {
            db.submit_json(
                "niche-save",
                &json!({"platform":"youtube","query":"topic","sessionMode":"authenticated",
                "sessionLabel":"CAFE\u{301}","suggestions":[value],"creators":[{"handle":value}]}),
            );
        }
        let lib = db.json(&["library"]);
        for (key, field) in [
            ("nicheSuggestions", "suggestion"),
            ("nicheCreators", "handle"),
        ] {
            assert_eq!(lib[key].as_array().unwrap().len(), 1);
            assert_eq!(lib[key][0][field], value);
        }
    }
}

#[test]
fn account_aliases_share_ranking_and_removal_state() {
    let db = Catalog::new();
    let alias = |label: &str| json!({"sessionMode":"authenticated","sessionLabel":label});
    db.sync(1000, vec![ranked(1, 1)], alias("CAFÉ"));
    db.sync(2000, vec![ranked(2, 1)], json!({"sessionMode":"authenticated","sessionLabel":"café","complete":true}));
    let lib = db.json(&["library"]);
    assert!(!lib["videos"].as_array().unwrap().iter().any(|v| v["postId"]=="v1"));
    db.sync(3000, vec![ranked(2, 4)], alias("CAFE\u{301}"));
    let lib = db.json(&["library"]);
    let card = &lib["videos"][0];
    assert_eq!(card["windowMemberships"].as_array().unwrap().len(),1);
    assert_eq!(card["windowMemberships"][0]["currentRank"],4);
    assert_eq!(card["rankHistory"].as_array().unwrap().len(),2);
}

#[test]
fn shared_post_removal_survives_restart_and_allows_reentry() {
    let db = Catalog::new();
    db.sync(1000, vec![ranked(1, 1)], json!({}));
    db.sync(2000, vec![ranked(1, 1)], json!({"sessionMode":"authenticated","sessionLabel":"Work"}));
    db.sync(3000, vec![ranked(2, 1)], json!({"complete":true}));
    let lib = db.json(&["library"]);
    let card = lib["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
    assert_eq!(card["windowMemberships"].as_array().unwrap().len(),1);
    assert_eq!(card["windowRemovals"].as_array().unwrap().len(),1);
    assert_eq!(card["windowRemovals"][0]["sessionMode"],"anonymous");
    db.sync(4000, vec![ranked(1, 3)], json!({}));
    let lib = db.json(&["library"]);
    let card = lib["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
    assert_eq!(card["windowRemovals"].as_array().unwrap().len(),0);
    assert_eq!(card["windowMemberships"].as_array().unwrap().len(),2);
}

#[test]
fn same_second_overlapping_topics_are_independent_and_idempotent() {
    for order in [["coffee","food"],["food","coffee"]] {
        let db = Catalog::new();
        for _ in 0..2 {
            for term in order {
                let report = db.sync(1000, vec![ranked(1, 1)], json!({"term":term}));
                assert_eq!(report["errors"],json!([]));
            }
        }
        let card = &db.json(&["library"])["videos"][0];
        assert_eq!(card["observationCount"],2);
        assert_eq!(card["windowMemberships"].as_array().unwrap().len(),2);
        let mut changed = ranked(1,1);
        changed["video"]["views"] = json!(200);
        let report = db.sync(1000, vec![changed], json!({"term":"coffee"}));
        assert_eq!(report["saved"],0);
        assert_eq!(report["errors"].as_array().unwrap().len(),1);
    }
}

#[test]
fn upgrade_v13_merges_account_aliases_without_losing_history() {
    let db = Catalog::new();
    db.sync(1000, vec![ranked(1,1)], json!({"sessionMode":"authenticated","sessionLabel":"CAFÉ"}));
    let path = db.0.path().join("creators.sqlite3");
    {
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch("DROP TABLE ranking_account; DROP TABLE window_removal;
            INSERT INTO window_sync_time VALUES ('topic','youtube_long','authenticated','café',2000,0);
            INSERT INTO rank_snapshot(term,window,session_mode,session_label,platform,post,scraped_at,rank)
                VALUES ('topic','youtube_long','authenticated','café','youtube','v1',2000,4);
            INSERT INTO window_membership(term,window,session_mode,session_label,platform,post,status,current_rank,first_seen_at,last_seen_at,removed_through)
                VALUES ('topic','youtube_long','authenticated','café','youtube','v1','top50',4,2000,2000,0);
            PRAGMA user_version=13;").unwrap();
    }
    let lib = db.json(&["library"]);
    let card=&lib["videos"][0];
    assert_eq!(card["windowMemberships"].as_array().unwrap().len(),1);
    assert_eq!(card["windowMemberships"][0]["firstSeenAt"],1000);
    assert_eq!(card["windowMemberships"][0]["currentRank"],4);
    assert_eq!(card["rankHistory"].as_array().unwrap().len(),2);
    let conn=rusqlite::Connection::open(path).unwrap();
    assert!(!conn.prepare("PRAGMA foreign_key_check").unwrap().exists([]).unwrap());
    assert_eq!(conn.query_row("PRAGMA integrity_check",[],|r| r.get::<_,String>(0)).unwrap(),"ok");
    drop(conn);
    db.sync(3000,vec![ranked(2,1)],json!({"sessionMode":"authenticated","sessionLabel":"CAFE\u{301}","complete":true}));
    assert!(!db.json(&["library"])["videos"].as_array().unwrap().iter().any(|v| v["postId"]=="v1"));
}

#[test]
fn upgrading_v13_recovers_shared_post_removal() {
    let db=Catalog::new();
    db.sync(1000,vec![ranked(1,1)],json!({}));
    db.sync(2000,vec![ranked(1,1)],json!({"sessionMode":"authenticated","sessionLabel":"Work"}));
    db.sync(3000,vec![ranked(2,1)],json!({"complete":true}));
    let path=db.0.path().join("creators.sqlite3");
    {
        let conn=rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch("DROP TABLE ranking_account; DROP TABLE window_removal; PRAGMA user_version=13;").unwrap();
    }
    let lib=db.json(&["library"]);
    let card=lib["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
    assert_eq!(card["windowRemovals"][0]["sessionMode"],"anonymous");
    assert_eq!(card["windowRemovals"][0]["window"],"youtube_long");
    assert_eq!(card["windowMemberships"][0]["sessionLabel"],"Work");
}

#[test]
fn deleting_a_topic_preserves_shared_posts_and_other_files_in_its_slug() {
    let db = Catalog::new();
    let media = db.0.path().join("media");
    let folder = media.join("coffee_beans");
    fs::create_dir_all(&folder).unwrap();
    db.ok(&["media-folder", media.to_str().unwrap()]);
    db.sync(
        1000,
        vec![ranked(1, 1), ranked(2, 2)],
        json!({"term":"coffee-beans"}),
    );
    db.sync(
        2000,
        vec![ranked(1, 1), ranked(3, 2)],
        json!({"term":"coffee beans"}),
    );
    for id in ["v1", "v2", "v3"] {
        let file = folder.join(format!("{id}.mp4"));
        fs::write(&file, id).unwrap();
        db.ok(&[
            "attach-movie",
            id,
            file.to_str().unwrap(),
            "--platform",
            "youtube",
        ]);
    }
    fs::write(folder.join("notes.txt"), "user notes").unwrap();
    db.ok(&["delete-topic", "coffee-beans"]);
    let lib = db.json(&["library"]);
    let videos = lib["videos"].as_array().unwrap();
    assert_eq!(videos.len(), 2);
    for video in videos {
        assert_eq!(video["windowMemberships"].as_array().unwrap().len(), 1);
        assert_eq!(video["windowMemberships"][0]["term"], "coffee beans");
        assert_eq!(video["downloaded"], true);
    }
    assert!(!folder.join("v2.mp4").exists());
    assert!(folder.join("notes.txt").is_file());
}

#[test]
fn organizing_a_conflicting_movie_keeps_both_versions_and_the_attachment() {
    let db = Catalog::new();
    let media = db.0.path().join("media");
    let source = media.join("legacy/42/source.mp4");
    let dest = media.join("coffee/asl/tiktok/Content/42/source.mp4");
    for (path, bytes) in [(&source, "source"), (&dest, "edited")] {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, bytes).unwrap();
    }
    db.ok(&["media-folder", media.to_str().unwrap()]);
    db.save(&check(1000, json!([{"postId":"42","topic":"coffee"}])));
    db.ok(&["attach-movie", "42", source.to_str().unwrap()]);
    for _ in 0..2 {
        assert!(!db.cmd(&["organize-media"]).status.success());
        assert_eq!(fs::read(&dest).unwrap(), b"edited");
        assert_eq!(fs::read(&source).unwrap(), b"source");
        assert_eq!(
            db.json(&["library"])["videos"][0]["moviePath"],
            source.canonicalize().unwrap().to_str().unwrap()
        );
    }
}

#[test]
fn rank_retry_checks_rank_and_counts_only_observed_utc_dates() {
    let db = Catalog::new();
    for time in [86398, 86399, 86400, 86400 * 8] {
        assert_eq!(db.sync(time, vec![ranked(1, 1)], json!({}))["saved"], 1);
    }
    assert_eq!(
        db.sync(86400, vec![ranked(1, 1)], json!({}))["errors"],
        json!([])
    );
    let conflict = db.sync(86400, vec![ranked(1, 70)], json!({}));
    assert_eq!(conflict["saved"], 0);
    assert_eq!(conflict["errors"].as_array().unwrap().len(), 1);
    let lib = db.json(&["library"]);
    let v = &lib["videos"][0];
    assert!(
        v["rankHistory"]
            .as_array()
            .unwrap()
            .iter()
            .all(|r| r["rank"] == 1)
    );
    assert_eq!(v["windowMemberships"][0]["daysSeen"], 3);
}

#[test]
fn pruning_uses_scoped_structured_tags_and_explicit_formats() {
    for (window, tags, format) in [
        ("youtube_long", json!(["shorts"]), None),
        (
            "youtube_shorts",
            json!(["short"]),
            Some("YouTube Long-Form"),
        ),
    ] {
        let db = Catalog::new();
        let mut post = json!({"postId":"legacy","title":"Neutral","topic":"topic","hashtags":tags});
        if let Some(format) = format {
            post["creativeFormat"] = json!(format);
        }
        db.save(
            &json!({"platform":"youtube","creator":"author","checkedAt":1000,"source":"manual",
            "status":"complete","singlePost":true,"videos":[post]}),
        );
        db.sync(
            2000,
            (1..=100).map(|i| ranked(i, i)).collect(),
            json!({"window":window,"prune":true}),
        );
        assert!(
            db.json(&["library"])["videos"]
                .as_array()
                .unwrap()
                .iter()
                .any(|v| v["postId"] == "legacy")
        );
    }
}

#[test]
fn resolving_owner_records_no_new_measurement_and_topic_import_is_idempotent() {
    let db = Catalog::new();
    db.save(
        &json!({"platform":"youtube","creator":"youtube_creator","checkedAt":1000,"source":"manual",
        "sessionMode":"authenticated","sessionLabel":"Work","status":"complete","singlePost":true,
        "videos":[{"postId":"example","views":300,"likes":17}]}),
    );
    db.ok(&["resolve-youtube-owner", "example", "real"]);
    db.ok(&["resolve-youtube-owner", "example", "real"]);
    assert!(
        !db.cmd(&["resolve-youtube-owner", "example", "other"])
            .status
            .success()
    );
    db.ok(&["set-topic-state", "old", "--state", "archived"]);
    for _ in 0..2 {
        db.submit_json(
            "import-topic-states",
            &json!({"saved":["old","saved","both"],"archived":["both"]}),
        );
    }
    let lib = db.json(&["library"]);
    assert_eq!(lib["videos"][0]["handle"], "real");
    assert_eq!(lib["videos"][0]["observationCount"], 1);
    assert_eq!(lib["videos"][0]["sessionLabel"], "Work");
    assert_eq!(lib["savedNiches"], json!(["saved"]));
    assert_eq!(lib["archivedTopics"], json!(["both", "old"]));
}

#[test]
fn upgrading_v14_replays_absence_only_from_a_complete_retained_window() {
    let db = Catalog::new();
    let scope = json!({"sessionMode":"authenticated","sessionLabel":"Work","prune":false});
    db.sync(1000, vec![ranked(1, 1), ranked(2, 2)], scope.clone());
    db.ok(&[
        "set-favorite",
        "v2",
        "--platform",
        "youtube",
        "--favorite",
        "true",
    ]);
    db.sync(2000, (1..=100).map(|i| ranked(i + 2, i)).collect(), scope);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute_batch("DROP TABLE format_observation; DROP TABLE window_digest_topic; DROP TABLE ranking_account; UPDATE window_sync_time SET last_pruned_at=2000; PRAGMA user_version=14;").unwrap();
    let lib = db.json(&["library"]);
    let rows = lib["videos"].as_array().unwrap();
    assert!(!rows.iter().any(|v| v["postId"] == "v1"));
    let fav = rows.iter().find(|v| v["postId"] == "v2").unwrap();
    assert_eq!(fav["windowMemberships"][0]["status"], "dropped");
    assert_eq!(
        rows.iter()
            .filter(|v| v["windowMemberships"][0]["currentRank"] == 1)
            .count(),
        1
    );
    assert!(
        !conn
            .prepare("PRAGMA foreign_key_check")
            .unwrap()
            .exists([])
            .unwrap()
    );
}

#[test]
fn attachments_use_the_selected_platform_and_title_disclosures_are_whole_tags() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir_all(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.save(&check(
        1000,
        json!([
            {"postId":"42","title":"Living with #adhd","topic":"topic"},
            {"postId":"43","title":"#adventure","topic":"topic"},
            {"postId":"44","title":"#AD!","topic":"topic"}
        ]),
    ));
    db.save(&json!({"platform":"youtube","creator":"author","checkedAt":2000,"source":"manual","status":"complete",
                    "videos":[{"postId":"42","title":"A video"}]}));
    let movie = root.join("selected.mp4");
    fs::write(&movie, b"youtube movie").unwrap();
    db.ok(&[
        "attach-movie",
        "42",
        movie.to_str().unwrap(),
        "--platform",
        "youtube",
    ]);
    let lib = db.json(&["library"]);
    for v in lib["videos"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|v| v["postId"] == "42")
    {
        assert_eq!(
            v["downloaded"].as_bool().unwrap(),
            v["platform"] == "youtube"
        );
    }
    db.ok(&["organize-media"]);
    let metrics: Value =
        serde_json::from_slice(&fs::read(root.join("topic/tiktok/hashtags.json")).unwrap())
            .unwrap();
    assert_eq!(metrics["sponsoredPosts"], 1);
    assert_eq!(metrics["organicPosts"], 2);
}

#[test]
fn interrupted_legacy_topic_import_rolls_back_before_retry() {
    let db = Catalog::new();
    db.ok(&["library"]);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute_batch(
        "CREATE TRIGGER fail_import BEFORE INSERT ON topic_state WHEN NEW.term='second'
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .unwrap();
    let file = db.0.path().join("topics.json");
    fs::write(&file, br#"{"archived":["first"],"saved":["second"]}"#).unwrap();
    let command = ["import-topic-states", file.to_str().unwrap()];
    assert!(!db.cmd(&command).status.success());
    assert_eq!(
        conn.query_row("SELECT count(*) FROM topic_state", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
    conn.execute_batch("DROP TRIGGER fail_import").unwrap();
    db.ok(&command);
    let library = db.json(&["library"]);
    assert_eq!(library["archivedTopics"], json!(["first"]));
    assert_eq!(library["savedNiches"], json!(["second"]));
}

#[test]
fn completed_window_seals_its_membership_and_unicode_legacy_pruning() {
    for partial_first in [true, false] {
        let db = Catalog::new();
        let mut legacy = check(
            900,
            json!([{"postId":"legacy","topic":"ÉCOLE","creativeFormat":"YouTube Long-Form"}]),
        );
        legacy["platform"] = json!("youtube");
        db.save(&legacy);
        let options = json!({"term":"école","complete":false});
        db.sync(950, vec![ranked(101, 1)], options.clone());
        if partial_first {
            db.sync(1000, vec![ranked(101, 1)], options.clone());
        }
        let full: Vec<_> = (1..=100).map(|i| ranked(i, i)).collect();
        let complete = json!({"term":"école","complete":true});
        let report = db.sync(1000, full.clone(), complete.clone());
        assert_eq!(report["prunedCount"], 2);
        let late = db.sync(1000, vec![ranked(101, 1)], options.clone());
        assert_eq!(late["saved"], 0);
        assert!(!late["errors"].as_array().unwrap().is_empty());
        let retry = db.sync(1000, full, complete.clone());
        assert_eq!(retry["errors"], json!([]));
        assert_eq!(retry["prunedCount"], 0);
        let short = db.sync(1000, vec![ranked(1, 1)], complete);
        assert!(!short["errors"].as_array().unwrap().is_empty());
        let lib = db.json(&["library"]);
        let videos = lib["videos"].as_array().unwrap();
        assert_eq!(videos.len(), 100);
        assert!(videos.iter().all(|v| v["observationCount"] == 1));
        assert_eq!(
            videos
                .iter()
                .filter(|v| v["windowMemberships"][0]["currentRank"] == 1)
                .count(),
            1
        );
    }
}

#[test]
fn same_second_favorite_absence_wins_in_either_order() {
    for partial_first in [true, false] {
        let db = Catalog::new();
        db.sync(900, vec![ranked(1, 1)], json!({}));
        db.ok(&[
            "set-favorite",
            "v1",
            "--platform",
            "youtube",
            "--favorite",
            "true",
        ]);
        if partial_first {
            db.sync(1000, vec![ranked(1, 1)], json!({}));
        }
        db.sync(1000, vec![ranked(2, 1)], json!({"complete":true}));
        let rejected = db.sync(1000, vec![ranked(1, 1)], json!({}));
        assert_eq!(rejected["saved"], 0);
        let replay = db.sync(1000, vec![ranked(2, 1)], json!({"complete":true}));
        assert_eq!(replay["errors"], json!([]));
        let lib = db.json(&["library"]);
        let favorite = lib["videos"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["postId"] == "v1")
            .unwrap();
        assert_eq!(favorite["windowMemberships"][0]["status"], "dropped");
        assert_eq!(favorite["rankHistory"].as_array().unwrap().len(), 1);
    }
}

#[test]
fn movie_organization_preserves_owners_and_selected_filenames() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.save(&check(
        1000,
        json!([{"postId":"42"},{"postId":"43"},{"postId":"44"},{"postId":"45"}]),
    ));
    let mut youtube = check(1000, json!([{"postId":"42"}]));
    youtube["platform"] = json!("youtube");
    db.save(&youtube);
    let shared = root.join("shared.mov");
    fs::write(&shared, b"shared").unwrap();
    for post in ["43", "44"] {
        db.ok(&["attach-movie", post, shared.to_str().unwrap()]);
    }
    let attach = |subpath: &str, post: &str, platform: &str, bytes: &[u8]| {
        let path = root.join(subpath);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, bytes).unwrap();
        db.ok(&[
            "attach-movie",
            post,
            path.to_str().unwrap(),
            "--platform",
            platform,
        ]);
    };
    attach("youtube/42/source.mp4", "42", "youtube", b"youtube");
    attach("legacy/45/edited.mov", "45", "tiktok", b"custom");
    fs::write(root.join("42.mov"), b"ambiguous").unwrap();
    for organize in [false, true, true] {
        if organize {
            db.ok(&["organize-media"]);
        }
        for card in db.json(&["library"])["videos"].as_array().unwrap() {
            if card["postId"] == "42" && card["platform"] == "tiktok" {
                assert_eq!(card["downloaded"], false);
                continue;
            }
            let expected: &[u8] = match card["postId"].as_str().unwrap() {
                "42" => b"youtube",
                "45" => b"custom",
                _ => b"shared",
            };
            assert_eq!(card["downloaded"], true);
            assert_eq!(
                fs::read(card["moviePath"].as_str().unwrap()).unwrap(),
                expected
            );
        }
    }
}

#[test]
fn fully_resolved_catalog_never_scans_unrelated_directories() {
    use std::os::unix::fs::PermissionsExt;
    let db = Catalog::new();
    let root = db.0.path().join("media");
    let unrelated = root.join("unrelated");
    fs::create_dir_all(&unrelated).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    fs::set_permissions(&unrelated, fs::Permissions::from_mode(0)).unwrap();
    assert_eq!(db.json(&["library"])["videos"], json!([]));
    let movie = root.join("attached.mov");
    fs::write(&movie, b"attached").unwrap();
    db.save(&check(1000, json!([{"postId":"42","moviePath":movie}])));
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    fs::set_permissions(&unrelated, fs::Permissions::from_mode(0o700)).unwrap();
}

#[test]
fn exports_report_committed_changes_and_include_each_current_topic() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.sync(
        900,
        vec![ranked(2, 2)],
        json!({"term":"coffee","complete":false}),
    );
    let target = root.join("coffee/youtube/hashtags.json");
    fs::remove_file(&target).unwrap();
    fs::create_dir(&target).unwrap();
    let report = db.sync(
        1000,
        vec![ranked(1, 1)],
        json!({"term":"coffee","complete":true}),
    );
    assert_eq!(report["saved"], 1);
    assert_eq!(report["prunedCount"], 1);
    assert!(report["exportError"].is_string());
    assert_eq!(db.json(&["library"])["videos"].as_array().unwrap().len(), 1);
    fs::remove_dir(&target).unwrap();
    db.sync(
        2000,
        vec![ranked(1, 1)],
        json!({"term":"food","complete":true}),
    );
    let count = |topic: &str, creator: &str| {
        let file = root.join(topic).join(creator).join("youtube/hashtags.json");
        serde_json::from_slice::<Value>(&fs::read(file).unwrap()).unwrap()["totalPosts"].clone()
    };
    db.ok(&["export-hashtags", "coffee", "--platform", "youtube"]);
    for topic in ["coffee", "food"] {
        for creator in ["", "author"] {
            assert_eq!(count(topic, creator), 1);
        }
    }
    let mut replacement = ranked(3, 1);
    replacement["creator"] = json!("second");
    db.sync(
        3000,
        vec![replacement],
        json!({"term":"coffee","complete":true}),
    );
    assert_eq!(count("coffee", "author"), 0);
    assert_eq!(count("coffee", "second"), 1);
    assert_eq!(count("food", "author"), 1);
}

#[test]
fn title_only_enrichment_retains_measured_snapshots_and_scope() {
    let db = Catalog::new();
    db.save(&check(
        1000,
        json!([{"postId":"42","views":100,"likes":9,"comments":4}]),
    ));
    db.save(&check(2000, json!([{"postId":"42","title":"New title"}])));
    let lib = db.json(&["library"]);
    let video = &lib["videos"][0];
    assert_eq!(video["title"], "New title");
    assert_eq!(video["views"], 100);
    assert_eq!(video["likes"], 9);
    assert_eq!(video["comments"], 4);
    assert_eq!(video["checkedAt"], 1000);
    assert_eq!(video["lastObservedAt"], 2000);
    assert_eq!(video["snapshots"].as_array().unwrap().len(), 1);
    let mut named = check(3000, json!([{"postId":"42","title":"Work only"}]));
    named["sessionMode"] = json!("authenticated");
    named["sessionLabel"] = json!("Work");
    db.save(&named);
    let lib = db.json(&["library"]);
    let series = lib["videos"][0]["scopedMetrics"].as_array().unwrap();
    let anon = series
        .iter()
        .find(|s| s["sessionMode"] == "anonymous")
        .unwrap();
    assert_eq!(anon["snapshots"][0]["views"], 100);
    assert_eq!(anon["lastObservedAt"], 2000);
    let work = series.iter().find(|s| s["sessionLabel"] == "Work").unwrap();
    assert!(work["snapshots"][0]["views"].is_null());
}

#[test]
fn old_completed_windows_and_partial_positions_survive_conflicting_retries() {
    let db = Catalog::new();
    let complete = json!({"complete":true});
    let first = vec![ranked(1, 1), ranked(2, 2)];
    db.sync(1000, first.clone(), complete.clone());
    db.sync(2000, first.clone(), complete.clone());
    let before = db.json(&["library"])["videos"].clone();
    for conflicting in [vec![ranked(1, 1)], vec![ranked(1, 1), ranked(3, 2)]] {
        let report = db.sync(1000, conflicting, complete.clone());
        assert_eq!(report["saved"], 0);
        assert!(!report["errors"].as_array().unwrap().is_empty());
        assert_eq!(db.json(&["library"])["videos"], before);
    }
    assert_eq!(db.sync(1000, first, complete)["errors"], json!([]));
    let partial = json!({"complete":false});
    let report = db.sync(3000, vec![ranked(3, 1), ranked(4, 1)], partial.clone());
    assert_eq!(report["saved"], 1);
    assert_eq!(report["errors"].as_array().unwrap().len(), 1);
    assert_eq!(
        db.sync(3000, vec![ranked(4, 1)], partial.clone())["saved"],
        0
    );
    assert_eq!(
        db.sync(3000, vec![ranked(3, 1)], partial)["errors"],
        json!([])
    );

    // An invalid replacement cannot commit two simultaneous owners by skipping its prune.
    let mut invalid = ranked(1, 2);
    invalid["creator"] = json!("unrelated");
    let rejected = db.sync(3000, vec![ranked(4, 1), invalid], json!({"complete":true}));
    assert_eq!(rejected["saved"], 0);
    assert!(
        !db.json(&["library"])["videos"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["postId"] == "v4")
    );
}

#[test]
fn media_discovery_respects_legacy_topics_and_explicit_deletion() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    let dir = root.join("youtube/Content/42");
    fs::create_dir_all(&dir).unwrap();
    let movie = dir.join("source.mp4");
    fs::write(&movie, b"shared movie").unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.save(&check(
        1000,
        json!([{"postId":"42","topic":"youtube"},{"postId":"43","topic":"other"}]),
    ));
    let downloaded = |platform: &str| {
        db.json(&["library"])["videos"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["platform"] == platform && v["postId"] == "42")
            .unwrap()["downloaded"]
            .clone()
    };
    assert_eq!(downloaded("tiktok"), true);
    let mut other = check(1000, json!([{"postId":"42","topic":"other"}]));
    other["platform"] = json!("youtube");
    db.save(&other);
    assert_eq!(downloaded("tiktok"), false);
    assert_eq!(downloaded("youtube"), false);
    fs::write(
        dir.join("lesson.json"),
        br#"{"postId":"42","creator":"asl","platform":"tiktok","topic":"youtube"}"#,
    )
    .unwrap();
    fs::write(dir.join("captions.vtt"), b"WEBVTT").unwrap();
    for id in ["42", "43"] {
        db.ok(&[
            "attach-movie",
            id,
            movie.to_str().unwrap(),
            "--platform",
            "tiktok",
        ]);
    }
    db.ok(&["organize-media"]);
    db.ok(&["delete-topic", "youtube"]);
    db.ok(&["organize-media"]);
    let lib = db.json(&["library"]);
    let videos = lib["videos"].as_array().unwrap();
    assert!(
        !videos
            .iter()
            .any(|v| v["postId"] == "42" && v["platform"] == "tiktok")
    );
    let other = videos.iter().find(|v| v["postId"] == "43").unwrap();
    assert_eq!(
        fs::read(other["moviePath"].as_str().unwrap()).unwrap(),
        b"shared movie"
    );
    assert!(dir.join("captions.vtt").is_file());
}

#[test]
fn shared_hashtag_exports_are_fresh_and_legacy_slug_owners_migrate_independently() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let mut entry = ranked(1, 1);
    entry["video"]["hashtags"] = json!(["coffee"]);
    db.sync(1000, vec![entry.clone()], json!({"term":"coffee beans"}));
    entry["video"]["views"] = json!(800);
    db.sync(
        2000,
        vec![entry, ranked(2, 2)],
        json!({"term":"coffee-beans"}),
    );
    let exports = || {
        let mut documents = std::collections::BTreeMap::new();
        for dir in fs::read_dir(&root).unwrap().flatten() {
            let file = dir.path().join("youtube/hashtags.json");
            if let Ok(bytes) = fs::read(file) {
                let niche: Value = serde_json::from_slice(&bytes).unwrap();
                let creator: Value = serde_json::from_slice(
                    &fs::read(dir.path().join("author/youtube/hashtags.json")).unwrap(),
                )
                .unwrap();
                assert_eq!(niche["hashtags"], creator["hashtags"]);
                assert_eq!(niche["hashtags"][0]["totalViews"], 800);
                documents.insert(
                    niche["searchTerm"].as_str().unwrap().to_owned(),
                    (dir.path(), niche["totalPosts"].as_i64().unwrap()),
                );
            }
        }
        documents
    };
    let before = exports();
    assert_eq!(before["coffee beans"].1, 1);
    assert_eq!(before["coffee-beans"].1, 2);
    let legacy = root.join("coffee_beans");
    fs::rename(&before["coffee beans"].0, &legacy).unwrap();
    fs::write(legacy.join("notes.txt"), b"keep").unwrap();
    for term in ["coffee-beans", "coffee beans", "coffee-beans"] {
        db.ok(&["export-hashtags", term, "--platform", "youtube"]);
    }
    assert_eq!(exports(), before);
    assert!(legacy.join("notes.txt").is_file());
    assert!(!legacy.join("author/youtube/hashtags.json").exists());
}

#[test]
fn legacy_structured_markers_retain_disclosure_time_and_window() {
    let db = Catalog::new();
    let media = db.0.path().join("media");
    fs::create_dir(&media).unwrap();
    db.ok(&["media-folder", media.to_str().unwrap()]);
    let mut legacy = check(100, json!([{"postId":"legacy","topic":"topic","hashtags":["ad","shorts","café","alias"]}]));
    legacy["platform"] = json!("youtube");
    db.save(&legacy);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute("UPDATE hashtag SET tag=CASE WHEN tag='alias' THEN ?1 ELSE '  #' || upper(tag) || '  ' END
                  WHERE post='legacy'", ["##Cafe\u{301}"]).unwrap();

    let library = db.json(&["library"]);
    let long = db.sync(200, vec![ranked(1, 1)], json!({"window":"youtube_long","complete":true}));
    let export: Value = serde_json::from_slice(&fs::read(media.join("topic/youtube/hashtags.json")).unwrap()).unwrap();
    let shorts = db.sync(300, vec![ranked(2, 1)], json!({"window":"youtube_shorts","complete":true}));
    assert_eq!(long["errors"], json!([]));
    assert_eq!(shorts["errors"], json!([]));
    assert_eq!((long["prunedCount"].as_i64(), shorts["prunedCount"].as_i64()), (Some(0), Some(1)));
    assert_eq!(library["videos"][0]["adDisclosedAt"], 100);
    let tags = export["hashtags"].as_array().unwrap();
    assert_eq!(tags.len(), 3);
    let cafe = tags.iter().find(|entry| entry["tag"] == "café").unwrap();
    assert_eq!(cafe["postCount"], 1);
    assert_eq!(cafe["sponsoredPostCount"], 1);
}

#[test]
fn ad_disclosure_keeps_its_own_observation_time() {
    let db = Catalog::new();
    db.save(&check(
        1000,
        json!([{"postId":"42","views":100,"title":"Coffee"}]),
    ));
    db.save(&check(2000, json!([{"postId":"42","hashtags":["ad"]}])));
    db.save(&check(
        3000,
        json!([{"postId":"42","title":"Fresh coffee"}]),
    ));
    let card = &db.json(&["library"])["videos"][0];
    assert_eq!(card["adDisclosedAt"], 2000);
    assert_eq!(card["lastObservedAt"], 3000);
    assert_eq!(card["checkedAt"], 1000);
    db.save(&check(4000, json!([{"postId":"42","hashtags":[]}])));
    assert!(db.json(&["library"])["videos"][0]["adDisclosedAt"].is_null());
}

#[test]
fn v15_upgrade_preserves_observations_and_protects_incomplete_historical_evidence() {
    let db = Catalog::new();
    let original = vec![ranked(1, 1), ranked(2, 2)];
    db.sync(1000, original.clone(), json!({"complete":true}));
    db.sync(2000, original.clone(), json!({"complete":true}));
    db.sync(3000, original.clone(), json!({"complete":false}));
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute_batch(
        "DROP TABLE completed_ranking;
        DROP TABLE legacy_ranking_cutoff;
        DROP TABLE disk_import_exclusion;
        UPDATE rank_snapshot SET rank=1 WHERE post='v2' AND scraped_at=3000;
        UPDATE window_membership SET current_rank=1 WHERE post='v2';
        PRAGMA user_version=15;",
    )
    .unwrap();
    drop(conn);
    let lib = db.json(&["library"]);
    let cards = lib["videos"].as_array().unwrap();
    assert_eq!(cards.len(), 2);
    for card in cards {
        assert_eq!(card["observationCount"], 3);
        if card["postId"] == "v2" {
            assert_eq!(card["windowMemberships"][0]["currentRank"], 2);
            assert_eq!(card["rankHistory"].as_array().unwrap().len(), 2);
        }
    }
    assert_eq!(
        db.sync(2000, original.clone(), json!({"complete":true}))["errors"],
        json!([])
    );
    assert_eq!(
        db.sync(1000, original, json!({"complete":true}))["errors"],
        json!([])
    );
    let rejected = db.sync(1000, vec![ranked(1, 1)], json!({"complete":true}));
    assert_eq!(rejected["saved"], 0);
    assert!(!rejected["errors"].as_array().unwrap().is_empty());
    let lib = db.json(&["library"]);
    assert_eq!(lib["videos"].as_array().unwrap(), cards);
}

#[test]
fn delayed_completion_validates_skipped_entries_before_pruning() {
    let db = Catalog::new();
    db.sync(400, vec![ranked(3, 1)], json!({"term":"other"}));
    let full = json!({"complete":true});
    db.sync(500, vec![ranked(1, 1)], full.clone());
    db.sync(2000, vec![ranked(1, 1)], full.clone());
    let before = db.json(&["library"])["videos"].clone();
    let mut invalid = ranked(3, 1);
    invalid["creator"] = json!("wrong");
    let report = db.sync(1000, vec![invalid], full.clone());
    assert!(
        report["errors"][0]
            .as_str()
            .unwrap()
            .contains("already belongs")
    );
    assert_eq!(db.json(&["library"])["videos"], before);
    let corrected = db.sync(1000, vec![ranked(1, 1)], full);
    assert_eq!(corrected["errors"], json!([]));
    assert_eq!(corrected["saved"], 1);
}

#[test]
fn favorite_rank_events_converge_across_delivery_orders() {
    for order in [
        [1, 2, 3],
        [1, 3, 2],
        [2, 1, 3],
        [2, 3, 1],
        [3, 1, 2],
        [3, 2, 1],
    ] {
        let db = Catalog::new();
        db.sync(100, vec![ranked(1, 1)], json!({"term":"other"}));
        db.ok(&[
            "set-favorite",
            "v1",
            "--platform",
            "youtube",
            "--favorite",
            "true",
        ]);
        for step in order {
            let entry = match step {
                1 => ranked(1, 5),
                2 => ranked(2, 1),
                _ => ranked(1, 75),
            };
            db.sync(step * 1000, vec![entry], json!({"complete":step==2}));
        }
        let favorite = || {
            db.json(&["library"])["videos"]
                .as_array()
                .unwrap()
                .iter()
                .find(|v| v["postId"] == "v1")
                .unwrap()
                .clone()
        };
        let membership = |v: Value| {
            v["windowMemberships"]
                .as_array()
                .unwrap()
                .iter()
                .find(|m| m["term"] == "topic")
                .unwrap()
                .clone()
        };
        assert_eq!(membership(favorite())["status"], "dropped", "{order:?}");
        assert_eq!(favorite()["observationCount"], 2);
        db.sync(4000, vec![ranked(1, 48)], json!({}));
        assert_eq!(membership(favorite())["currentRank"], 48);
        assert_eq!(favorite()["observationCount"], 3);
    }
}

#[test]
fn pruned_lesson_cannot_reimport_but_later_ranking_can_restore_it() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    db.sync(1000, vec![ranked(1, 1)], json!({}));
    let dir = root.join("topic/author/youtube/Content/v1");
    fs::create_dir_all(&dir).unwrap();
    fs::write(dir.join("source.mp4"), b"lesson").unwrap();
    fs::write(
        dir.join("lesson.json"),
        br#"{"postId":"v1","creator":"author","platform":"youtube","topic":"topic"}"#,
    )
    .unwrap();
    db.ok(&[
        "attach-movie",
        "v1",
        dir.join("source.mp4").to_str().unwrap(),
        "--platform",
        "youtube",
    ]);
    assert_eq!(
        db.sync(2000, vec![ranked(2, 1)], json!({"complete":true}))["prunedCount"],
        1
    );
    db.ok(&["organize-media"]);
    assert_eq!(db.json(&["library"])["videos"].as_array().unwrap().len(), 1);
    assert_eq!(db.sync(3000, vec![ranked(1, 2)], json!({}))["saved"], 1);
    assert_eq!(db.json(&["library"])["videos"].as_array().unwrap().len(), 2);
}

#[test]
fn batch_export_failure_preserves_entry_errors_and_save_count() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    fs::write(root.join("coffee"), b"occupied").unwrap();
    let report: Value = serde_json::from_slice(&db.submit_json(
        "record-checks",
        &json!([
            check(1000, json!([{"postId":"42","topic":"coffee"}])),
            check(2000, json!([{"postId":"bad","topic":"coffee"}]))
        ]),
    ))
    .unwrap();
    assert_eq!(report["saved"], 1);
    assert_eq!(report["errors"].as_array().unwrap().len(), 1);
    assert!(report["exportError"].is_string());
    assert_eq!(db.json(&["library"])["videos"][0]["observationCount"], 1);
    fs::remove_file(root.join("coffee")).unwrap();
    db.ok(&["export-hashtags", "coffee", "--platform", "tiktok"]);
    assert!(root.join("coffee/tiktok/hashtags.json").is_file());
}

#[test]
fn deletion_and_ad_overrides_refresh_each_affected_export() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let mut entry = ranked(1, 1);
    entry["video"]["hashtags"] = json!(["coffee"]);
    db.sync(1000, vec![entry.clone()], json!({"term":"coffee"}));
    entry["video"]["views"] = json!(800);
    db.sync(2000, vec![entry], json!({"term":"food"}));
    let export = |term: &str, creator: &str| -> Value {
        serde_json::from_slice(
            &fs::read(root.join(term).join(creator).join("youtube/hashtags.json")).unwrap(),
        )
        .unwrap()
    };
    for (state, count) in [("ad", 1), ("auto", 0)] {
        db.ok(&[
            "set-ad-override",
            "v1",
            "--platform",
            "youtube",
            "--state",
            state,
        ]);
        for term in ["coffee", "food"] {
            for creator in ["", "author"] {
                assert_eq!(export(term, creator)["sponsoredPosts"], count);
            }
        }
    }
    db.ok(&["delete-topic", "food"]);
    for creator in ["", "author"] {
        assert_eq!(export("coffee", creator)["hashtags"][0]["totalViews"], 100);
        assert_eq!(export("food", creator)["totalPosts"], 0);
    }
}

#[test]
fn legacy_export_counts_each_surviving_account_once() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    for account in ["A", "Z"] {
        db.save(
            &json!({"platform":"youtube","creator":"author","source":"fixture","status":"complete",
            "checkedAt":1000,"sessionMode":"authenticated","sessionLabel":account,
            "videos":[{"postId":"legacy","topic":"coffee","views":100,"hashtags":["coffee"]}]}),
        );
    }
    for (account, expected) in [("A", 2), ("Z", 1)] {
        db.sync(2000,vec![ranked(1,1)],json!({"term":"coffee","complete":true,"sessionMode":"authenticated","sessionLabel":account}));
        db.ok(&["export-hashtags", "coffee", "--platform", "youtube"]);
        let export: Value =
            serde_json::from_slice(&fs::read(root.join("coffee/youtube/hashtags.json")).unwrap())
                .unwrap();
        assert_eq!(export["totalPosts"], expected);
        assert_eq!(export["hashtags"].as_array().unwrap().len(), expected - 1);
    }
}

#[test]
fn colliding_handle_slugs_keep_creator_identity_independent() {
    let db = Catalog::new();
    for (i, handle) in ["coffee.lover", "coffee_lover"].into_iter().enumerate() {
        db.save(
            &json!({"platform":"youtube","creator":handle,"source":"test","checkedAt":1000,
            "status":"complete","videos":[{"postId":i.to_string(),"topic":"coffee"}]}),
        );
    }
    let lib = db.json(&["library"]);
    let creators = lib["creators"].as_array().unwrap();
    assert_eq!(creators.len(), 2);
    let first = creators[0]["id"].as_str().unwrap();
    let second = creators[1]["id"].as_str().unwrap();
    assert_ne!(first, second);
    db.ok(&[
        "track",
        "second_channel",
        "--platform",
        "tiktok",
        "--creator",
        first,
    ]);
    let lib = db.json(&["library"]);
    let accounts = |id: &str| {
        lib["creators"]
            .as_array()
            .unwrap()
            .iter()
            .find(|c| c["id"] == id)
            .unwrap()["accounts"]
            .as_array()
            .unwrap()
            .len()
    };
    assert_eq!(accounts(first), 2);
    assert_eq!(accounts(second), 1);
}

#[test]
fn canonical_topic_replaces_all_equivalent_rankings_on_write_and_upgrade() {
    use sha2::{Digest, Sha256};
    let composed = "café";
    let decomposed = "cafe\u{301}";
    for upgrade in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        fs::create_dir(&root).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        db.sync(
            1000,
            vec![ranked(1, 1)],
            json!({"term":composed,"complete":true}),
        );
        let mut entry = ranked(2, 1);
        entry["video"]["topic"] = json!(decomposed);
        let second = if upgrade { "old-spelling" } else { decomposed };
        db.sync(
            2000,
            vec![entry.clone()],
            json!({"term":second,"complete":true}),
        );
        let canonical_dir = root.join(format!("caf~{:x}", Sha256::digest(composed.as_bytes())));
        let retired_dir = root.join(format!("cafe~{:x}", Sha256::digest(decomposed.as_bytes())));
        if upgrade {
            let generated = root.join(format!("old_spelling~{:x}", Sha256::digest(second.as_bytes())));
            fs::rename(generated, &retired_dir).unwrap();
            for file in ["youtube/hashtags.json", "author/youtube/hashtags.json"] {
                let path = retired_dir.join(file);
                let mut meta: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
                meta["searchTerm"] = json!(decomposed);
                fs::write(path, meta.to_string()).unwrap();
            }
            fs::write(retired_dir.join("notes.txt"), b"keep").unwrap();
            // Restore v16's decomposed SQLite keys, including its embedded idempotency scope.
            let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
            for table in [
                "window_membership",
                "rank_snapshot",
                "completed_ranking",
                "window_sync_time",
            ] {
                conn.execute(
                    &format!("UPDATE {table} SET term=?1 WHERE term=?2"),
                    [decomposed, second],
                )
                .unwrap();
            }
            conn.execute(
                "UPDATE account_check SET scope=REPLACE(scope,?2,?1) WHERE checked=2000",
                [decomposed, second],
            )
            .unwrap();
            conn.execute_batch("DROP TABLE topic_export_alias; PRAGMA user_version=16;")
                .unwrap();
        }
        let library = db.json(&["library"]);
        let cards = library["videos"].as_array().unwrap();
        assert_eq!(cards.len(), 1);
        assert_eq!(cards[0]["postId"], "v2");
        assert_eq!(cards[0]["windowMemberships"][0]["term"], composed);
        let replay = db.sync(
            2000,
            vec![ranked(2, 1)],
            json!({"term":composed,"complete":true}),
        );
        assert_eq!(replay["errors"], json!([]));
        assert_eq!(db.json(&["library"])["videos"][0]["observationCount"], 1);
        for file in ["youtube/hashtags.json", "author/youtube/hashtags.json"] {
            let meta: Value = serde_json::from_slice(&fs::read(canonical_dir.join(file)).unwrap()).unwrap();
            assert_eq!(meta["totalPosts"], 1);
            assert!(!retired_dir.join(file).exists());
        }
        if upgrade { assert!(retired_dir.join("notes.txt").is_file()); }
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        assert!(
            !conn
                .prepare("PRAGMA foreign_key_check")
                .unwrap()
                .exists([])
                .unwrap()
        );
    }
}

/// Restore a second topic's pre-NFC identity after seeding it through the CLI.
fn restore_v16_alias(db: &Catalog) {
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    for table in [
        "window_membership",
        "rank_snapshot",
        "completed_ranking",
        "window_sync_time",
        "window_removal",
        "favorite_drop",
    ] {
        conn.execute(
            &format!("UPDATE {table} SET term=?1 WHERE term='alias'"),
            ["cafe\u{301}"],
        )
        .unwrap();
    }
    conn.execute(
        "UPDATE account_check SET scope=replace(scope,':youtube_long:alias',?1)
        WHERE scope LIKE '%:youtube_long:alias'",
        [":youtube_long:cafe\u{301}"],
    )
    .unwrap();
    conn.execute(
        "UPDATE observation SET topic=?1 WHERE topic='alias'",
        ["cafe\u{301}"],
    )
    .unwrap();
    conn.execute_batch("DELETE FROM pending_hashtag_export; PRAGMA user_version=16")
        .unwrap();
}

#[test]
fn winning_completion_owns_ranks_drops_and_measurements_after_upgrade() {
    for favorite in [false, true] {
        let db = Catalog::new();
        db.sync(500, vec![ranked(1, 1)], json!({"term":"alias"}));
        if favorite {
            db.ok(&[
                "set-favorite",
                "v1",
                "--platform",
                "youtube",
                "--favorite",
                "true",
            ]);
        }
        let accepted = vec![ranked(1, 1), ranked(2, 2)];
        let options = json!({"term":"café","complete":true});
        db.sync(1000, accepted.clone(), options.clone());
        let mut conflicting = ranked(2, 2);
        conflicting["video"]["views"] = json!(999);
        db.sync(
            1000,
            vec![ranked(3, 1), conflicting],
            json!({"term":"alias","complete":true}),
        );
        restore_v16_alias(&db);

        for _ in 0..2 {
            let lib = db.json(&["library"]);
            let videos = lib["videos"].as_array().unwrap();
            assert_eq!(videos.len(), 2);
            for (id, rank) in [("v1", 1), ("v2", 2)] {
                let card = videos.iter().find(|v| v["postId"] == id).unwrap();
                assert_eq!(card["windowMemberships"][0]["currentRank"], rank);
            }
            let history = db.json(&["history", "v2", "--platform", "youtube"]);
            assert_eq!(history.as_array().unwrap().len(), 1);
            assert_eq!(history[0]["views"], 100);
            assert_eq!(
                db.sync(1000, accepted.clone(), options.clone())["errors"],
                json!([])
            );
        }
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        let retired: i64 = conn
            .query_row(
                "SELECT views FROM observation JOIN superseded_window_check USING(check_id)",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(retired, 999);
        assert!(
            !conn
                .prepare("PRAGMA foreign_key_check")
                .unwrap()
                .exists([])
                .unwrap()
        );
    }
}

#[test]
fn upgrade_applies_completed_rankings_to_legacy_observations_in_their_session() {
    let db = Catalog::new();
    let account = |label: &str| json!({"term":"café","sessionMode":"authenticated","sessionLabel":label,"complete":true});
    for label in ["A", "Z"] {
        db.save(
            &json!({"platform":"youtube","creator":"author","checkedAt":500,"source":"test",
            "status":"complete","sessionMode":"authenticated","sessionLabel":label,
            "videos":[{"postId":"legacy","topic":"formerly-distinct","hashtags":["legacy"]}]}),
        );
    }
    db.sync(1000, vec![ranked(1, 1)], account("A"));
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute(
        "UPDATE observation SET topic=?1 WHERE topic='formerly-distinct'",
        ["cafe\u{301}"],
    )
    .unwrap();
    conn.execute_batch("PRAGMA user_version=17").unwrap();
    let lib = db.json(&["library"]);
    let legacy = lib["videos"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["postId"] == "legacy")
        .unwrap();
    assert_eq!(legacy["windowRemovals"].as_array().unwrap().len(), 1);
    assert_eq!(legacy["windowRemovals"][0]["sessionLabel"], "A");
    assert_eq!(
        db.sync(1000, vec![ranked(1, 1)], account("A"))["errors"],
        json!([])
    );
    db.sync(2000, vec![ranked(1, 1)], account("Z"));
    let count: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM window_removal WHERE post='legacy'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(count, 2);
}

#[test]
fn export_retries_survive_deletion_and_report_committed_overrides() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let mut entry = ranked(1, 1);
    entry["video"]["hashtags"] = json!(["shared"]);
    db.sync(1000, vec![entry.clone()], json!({"term":"coffee"}));
    entry["video"]["views"] = json!(800);
    db.sync(2000, vec![entry], json!({"term":"food"}));
    let offline = db.0.path().join("disconnected");
    fs::rename(&root, &offline).unwrap();
    let args = [
        "set-ad-override",
        "v1",
        "--platform",
        "youtube",
        "--state",
        "ad",
    ];
    assert!(db.json(&args)["exportError"].is_string());
    assert_eq!(db.json(&["library"])["videos"][0]["adOverride"], true);
    fs::rename(&offline, &root).unwrap();
    for term in ["coffee", "food"] {
        db.ok(&["export-hashtags", term, "--platform", "youtube"]);
    }
    // A successful override repair must leave no prior work for the deletion to inherit.
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    assert!(
        !conn
            .prepare("SELECT 1 FROM pending_hashtag_export")
            .unwrap()
            .exists([])
            .unwrap()
    );
    fs::rename(&root, &offline).unwrap();
    assert!(db.json(&["delete-topic", "food"])["publicationError"].is_string());
    assert_eq!(db.json(&["library"])["videos"][0]["views"], 100);
    fs::rename(&offline, &root).unwrap();
    // The second deletion has no rows from which to rediscover either topic.
    db.ok(&["delete-topic", "food"]);
    for creator in ["", "author"] {
        let read = |term: &str| -> Value {
            serde_json::from_slice(
                &fs::read(root.join(term).join(creator).join("youtube/hashtags.json")).unwrap(),
            )
            .unwrap()
        };
        assert_eq!(read("food")["totalPosts"], 0);
        assert_eq!(read("coffee")["hashtags"][0]["totalViews"], 100);
        assert_eq!(read("coffee")["sponsoredPosts"], 1);
    }
    assert!(db.json(&args)["exportError"].is_null());
}

#[test]
fn adjacent_library_refreshes_old_and_new_creators_after_relink() {
    let db = Catalog::new();
    let root = db.0.path().join("creators.sqlite3.videos");
    for (i, handle) in ["coffee.lover", "coffee_lover"].into_iter().enumerate() {
        db.save(
            &json!({"platform":"youtube","creator":handle,"source":"test","checkedAt":1000,
            "status":"complete","videos":[{"postId":i.to_string(),"topic":"coffee"}]}),
        );
    }
    assert!(!root.exists());
    fs::create_dir(&root).unwrap();
    db.ok(&["organize-media"]);
    db.ok(&[
        "link-account",
        "coffee-lover",
        "coffee_lover",
        "--platform",
        "youtube",
    ]);
    let read = |creator: &str| -> Value {
        serde_json::from_slice(
            &fs::read(
                root.join("coffee")
                    .join(creator)
                    .join("youtube/hashtags.json"),
            )
            .unwrap(),
        )
        .unwrap()
    };
    assert_eq!(read("coffee-lover")["totalPosts"], 2);
    assert_eq!(read("coffee-lover-2")["totalPosts"], 0);
    db.ok(&[
        "set-ad-override",
        "1",
        "--platform",
        "youtube",
        "--state",
        "ad",
    ]);
    for (creator, total, ads) in [("", 2, 1), ("coffee-lover", 2, 1), ("coffee-lover-2", 0, 0)] {
        assert_eq!(read(creator)["totalPosts"], total);
        assert_eq!(read(creator)["sponsoredPosts"], ads);
    }
    db.ok(&["delete-topic", "coffee"]);
    for creator in ["", "coffee-lover", "coffee-lover-2"] {
        assert_eq!(read(creator)["totalPosts"], 0);
    }
    db.ok(&["export-hashtags", "coffee", "--platform", "youtube"]);
    assert_eq!(read("")["totalPosts"], 0);
}

#[test]
fn unicode_topic_aliases_supply_no_outside_outlier_peers() {
    let db = Catalog::new();
    let posts: Vec<_> = (0..6).map(|i| json!({"postId": i.to_string(),"publishedAt":500,
        "topic":if i == 0 { "café" } else { "cafe\u{301}" }, "views":if i == 0 { 10000 } else { 10 }})).collect();
    db.save(&check(1000, json!(posts)));
    assert_eq!(db.json(&["library"])["outliers"], json!([]));
}

#[test]
fn v17_recovers_a_missing_winning_rank_from_the_retained_observation_or_replay() {
    for (retained, altered_first) in [(false, true), (false, false), (true, false)] {
        let db = Catalog::new();
        let options = json!({"term":"café","complete":true});
        db.sync(1000, vec![ranked(1, 1)], options.clone());
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute(
            "INSERT INTO topic_export_alias VALUES ('café',?1)",
            ["cafe\u{301}"],
        )
        .unwrap();
        conn.execute_batch(
            "DROP TABLE format_observation; DROP TABLE window_digest_topic; DELETE FROM rank_snapshot; DELETE FROM window_membership; PRAGMA user_version=17;",
        )
        .unwrap();
        if retained {
            conn.execute("INSERT INTO window_removal VALUES ('café','youtube_long','anonymous','','youtube','v1',1000)", []).unwrap();
            assert_eq!(
                db.json(&["library"])["videos"][0]["windowMemberships"][0]["currentRank"],
                1
            );
        } else {
            conn.execute_batch("DELETE FROM observation; DELETE FROM video;")
                .unwrap();
            assert_eq!(db.json(&["library"])["videos"], json!([]));
        }
        if altered_first {
            let mut altered = ranked(1, 1);
            altered["video"]["views"] = json!(999);
            assert_eq!(db.sync(1000, vec![altered], options.clone())["saved"], 0);
            let mut other = ranked(1, 1);
            other["creator"] = json!("other");
            assert_eq!(db.sync(1000, vec![other], options.clone())["saved"], 0);
            assert_eq!(db.json(&["library"])["videos"], json!([]));
        }
        assert_eq!(
            db.sync(1000, vec![ranked(1, 1)], options.clone())["errors"],
            json!([])
        );
        let mut altered = ranked(1, 1);
        altered["video"]["views"] = json!(999);
        assert_eq!(db.sync(1000, vec![altered], options)["saved"], 0);
        let lib = db.json(&["library"]);
        assert_eq!(lib["videos"][0]["views"], 100);
        assert_eq!(lib["videos"][0]["observationCount"], 1);
        assert_eq!(lib["videos"][0]["windowMemberships"][0]["currentRank"], 1);
    }
}

#[test]
fn v18_missing_digest_cannot_be_replaced_by_an_unverified_observation() {
    let db = Catalog::new();
    let options = json!({"term":"café","complete":true});
    db.sync(1000, vec![ranked(1, 1)], options.clone());
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute(
        "INSERT INTO topic_export_alias VALUES ('café',?1)",
        ["cafe\u{301}"],
    )
    .unwrap();
    conn.execute_batch(
        "DELETE FROM rank_snapshot; DELETE FROM window_membership; DELETE FROM observation;
        DROP TABLE format_observation; DROP TABLE window_digest_topic; DELETE FROM account_check; DELETE FROM video; PRAGMA user_version=18;",
    )
    .unwrap();
    let result = db.sync(1000, vec![ranked(1, 1)], options);
    assert_eq!(result["saved"], 0);
    assert!(
        result["errors"][0]
            .as_str()
            .unwrap()
            .contains("digest is unavailable")
    );
    assert_eq!(db.json(&["library"])["videos"], json!([]));
}

#[test]
fn migration_retires_unopposed_losing_measurement_and_republishes_shared_post() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let mut q = ranked(2, 1);
    q["video"]["views"] = json!(50);
    q["video"]["hashtags"] = json!(["beans"]);
    db.sync(500, vec![q.clone()], json!({"term":"shared"}));
    db.sync(
        1000,
        vec![ranked(1, 1)],
        json!({"term":"café","complete":true}),
    );
    let outtake = root.join("outtake.mov");
    fs::write(&outtake, b"rejected movie").unwrap();
    q["video"]["moviePath"] = json!(outtake);
    q["video"]["views"] = json!(999);
    db.sync(1000, vec![q], json!({"term":"alias","complete":true}));
    let total = |creator: &str| -> Value {
        let file = root
            .join("shared")
            .join(creator)
            .join("youtube/hashtags.json");
        let data: Value = serde_json::from_slice(&fs::read(file).unwrap()).unwrap();
        data["hashtags"][0]["totalViews"].clone()
    };
    assert_eq!(total("author"), 999);
    restore_v16_alias(&db);
    let history = db.json(&["history", "v2", "--platform", "youtube"]);
    assert_eq!(history.as_array().unwrap().len(), 1);
    assert_eq!(history[0]["views"], 50);
    db.sync(2000, vec![ranked(3, 1)], json!({"term":"unrelated"}));
    assert_eq!(total(""), 50);
    assert_eq!(total("author"), 50);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    let archived: i64 = conn.query_row("SELECT views FROM superseded_window_check JOIN observation USING(check_id) WHERE post='v2'", [], |r| r.get(0)).unwrap();
    assert_eq!(archived, 999);
    let library = db.json(&["library"]);
    let q = library["videos"].as_array().unwrap().iter().find(|v| v["postId"] == "v2").unwrap();
    assert_eq!(q["downloaded"], false);
    db.ok(&["organize-media"]);
    assert_eq!(db.json(&["delete-topic", "shared"])["removed"], 1);
    assert_eq!(fs::read(outtake).unwrap(), b"rejected movie");
    let mut replacement = ranked(2, 1);
    replacement["creator"] = json!("newowner");
    assert_eq!(db.sync(3000, vec![replacement], json!({"term":"new"}))["saved"], 1);
}

#[test]
fn offline_deletion_rechecks_owners_and_publishes_to_both_destinations() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    let other = db.0.path().join("second");
    let offline = db.0.path().join("offline");
    fs::create_dir(&root).unwrap();
    fs::create_dir(&other).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let keep = root.join("shared.mp4");
    let remove = root.join("deleted.mp4");
    fs::write(&keep, b"shared").unwrap();
    fs::write(&remove, b"remove").unwrap();
    db.save(&check(
        1000,
        json!([{"postId":"1","topic":"gone","moviePath":keep},
                                {"postId":"2","topic":"gone","moviePath":remove}]),
    ));
    fs::rename(&root, &offline).unwrap();
    let result = db.json(&["delete-topic", "gone"]);
    assert_eq!(result["removed"], 2);
    assert!(result["publicationError"].is_string());
    db.save(&check(
        2000,
        json!([{"postId":"3","topic":"survives","moviePath":keep}]),
    ));
    db.ok(&["media-folder", other.to_str().unwrap()]);
    fs::rename(&offline, &root).unwrap();
    assert!(remove.is_file());
    db.ok(&["media-folder", root.to_str().unwrap()]);
    assert!(!remove.exists());
    assert_eq!(fs::read(&keep).unwrap(), b"shared");
    for folder in [root, other] {
        let metrics: Value =
            serde_json::from_slice(&fs::read(folder.join("gone/tiktok/hashtags.json")).unwrap())
                .unwrap();
        assert_eq!(metrics["totalPosts"], 0);
    }
}

#[test]
fn default_discovery_and_owner_exports_follow_the_same_post() {
    let db = Catalog::new();
    let root = db.0.path().join("creators.sqlite3.videos");
    let movie = root.join("coffee/youtube-shorts/youtube/Content/first/source.mp4");
    fs::create_dir_all(movie.parent().unwrap()).unwrap();
    fs::write(&movie, b"movie").unwrap();
    db.save(
        &json!({"platform":"youtube","creator":"youtube_shorts","checkedAt":1000,"source":"test",
        "status":"complete","videos":[{"postId":"first","topic":"coffee","hashtags":["beans"]}]}),
    );
    for explicit in [false, true] {
        if explicit {
            db.ok(&["media-folder", root.to_str().unwrap()]);
        }
        let library = db.json(&["library"]);
        let found = library["videos"][0]["moviePath"].as_str().unwrap();
        assert_eq!(library["videos"][0]["downloaded"], true);
        assert_eq!(
            fs::canonicalize(found).unwrap(),
            fs::canonicalize(&movie).unwrap()
        );
    }
    assert!(db.json(&["resolve-youtube-owner", "first", "confirmed"])["exportError"].is_null());
    for (creator, count) in [("youtube-shorts", 0), ("confirmed", 1)] {
        let metrics: Value = serde_json::from_slice(
            &fs::read(
                root.join("coffee")
                    .join(creator)
                    .join("youtube/hashtags.json"),
            )
            .unwrap(),
        )
        .unwrap();
        assert_eq!(metrics["totalPosts"], count);
    }
}

#[test]
fn hashtag_exports_preserve_totals_beyond_u64_and_allow_other_writes() {
    let db = Catalog::new();
    let root = db.0.path().join("creators.sqlite3.videos");
    fs::create_dir(&root).unwrap();
    let videos: Vec<_> = (1..=3)
        .map(|n| {
            json!({"postId":n.to_string(),"topic":"large","hashtags":["x"],
        "views":i64::MAX,"likes":i64::MAX,"comments":i64::MAX,"shares":i64::MAX})
        })
        .collect();
    db.save(&check(1000, json!(videos)));
    let data: Value =
        serde_json::from_slice(&fs::read(root.join("large/tiktok/hashtags.json")).unwrap())
            .unwrap();
    for key in ["totalViews", "totalLikes", "totalComments", "totalShares"] {
        assert_eq!(
            data["hashtags"][0][key].to_string(),
            (3 * i128::from(i64::MAX)).to_string()
        );
    }
    db.save(&check(
        2000,
        json!([{"postId":"4","topic":"coffee","views":7,"hashtags":["x"]}]),
    ));
    assert!(
        db.json(&[
            "set-ad-override",
            "4",
            "--platform",
            "tiktok",
            "--state",
            "ad"
        ])["exportError"]
            .is_null()
    );
    let coffee: Value =
        serde_json::from_slice(&fs::read(root.join("coffee/tiktok/hashtags.json")).unwrap())
            .unwrap();
    assert_eq!(coffee["sponsoredPosts"], 1);
}

#[test]
fn sealed_replays_validate_the_observation_across_owner_resolution() {
    for first in ["youtube_creator", "author"] {
        let db = Catalog::new();
        let mut accepted = ranked(1, 1);
        accepted["creator"] = json!(first);
        let options = json!({"term":"coffee","complete":true});
        assert_eq!(
            db.sync(1000, vec![accepted.clone()], options.clone())["saved"],
            1
        );
        db.ok(&["resolve-youtube-owner", "v1", "author"]);
        let mut changed = accepted.clone();
        changed["creator"] = json!(if first == "author" {
            "youtube_creator"
        } else {
            "author"
        });
        changed["video"]["views"] = json!(999);
        assert_eq!(db.sync(1000, vec![changed], options.clone())["saved"], 0);
        assert_eq!(db.sync(1000, vec![accepted], options)["errors"], json!([]));
        let history = db.json(&["history", "v1", "--platform", "youtube"]);
        assert_eq!(history.as_array().unwrap().len(), 1);
        assert_eq!(history[0]["views"], 100);
    }
}

#[test]
fn switching_folders_retains_owned_paths_and_rechecks_discovery() {
    let db = Catalog::new();
    let a = db.0.path().join("A");
    let b = db.0.path().join("B");
    let away = db.0.path().join("offline");
    fs::create_dir(&a).unwrap();
    fs::create_dir(&b).unwrap();
    db.ok(&["media-folder", a.to_str().unwrap()]);
    let discovered = a.join("retired.mov");
    let lesson = a.join("tea/author/tiktok/Content/1/source.mp4");
    let retained = a.join("123.mp4");
    fs::create_dir_all(lesson.parent().unwrap()).unwrap();
    for path in [&discovered, &lesson, &retained] {
        fs::write(path, b"movie").unwrap();
    }
    db.save(&check(
        1000,
        json!([{"postId":"1","topic":"tea"},
        {"postId":"2","topic":"tea","moviePath":retained},
        {"postId":"3","topic":"tea","moviePath":discovered}]),
    ));
    db.ok(&["media-folder", b.to_str().unwrap()]);
    assert!(b.join("tea/tiktok/hashtags.json").is_file());
    fs::rename(&a, &away).unwrap();
    assert_eq!(db.json(&["delete-topic", "tea"])["removed"], 3);
    db.save(&check(2000, json!([{"postId":"123","topic":"coffee"}])));
    fs::rename(away, &a).unwrap();
    db.ok(&["media-folder", a.to_str().unwrap()]);
    assert!(a.join("coffee/tiktok/hashtags.json").is_file());
    assert!(!lesson.exists() && !discovered.exists());
    assert_eq!(fs::read(retained).unwrap(), b"movie");
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
}

#[test]
fn merged_alias_partial_history_survives_v18_and_v19_upgrades() {
    for version in [18, 19] {
        let db = Catalog::new();
        db.sync(500, vec![ranked(2, 1)], json!({"term":"shared"}));
        let mut partial = ranked(2, 1);
        partial["video"]["views"] = json!(999);
        partial["video"]["topic"] = json!("cafe\u{301}");
        db.sync(1000, vec![partial], json!({"term":"café"}));
        db.sync(
            1000,
            vec![ranked(1, 1)],
            json!({"term":"café","complete":true}),
        );
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute(
            "INSERT OR IGNORE INTO topic_export_alias VALUES ('café',?1)",
            ["cafe\u{301}"],
        )
        .unwrap();
        if version == 19 {
            conn.execute_batch("UPDATE window_removal SET removed_at=3000 WHERE post='v2';
                INSERT INTO superseded_window_check
                SELECT id,scope FROM account_check WHERE checked=1000 AND scope LIKE 'post:v2:%';
                UPDATE account_check SET scope='post:retired-window:'||id WHERE id IN (SELECT check_id FROM superseded_window_check);").unwrap();
        }
        conn.pragma_update(None, "user_version", version).unwrap();
        let history = db.json(&["history", "v2", "--platform", "youtube"]);
        assert_eq!(history.as_array().unwrap().len(), 2);
        assert_eq!(history[1]["views"], 999);
        assert_eq!(history[1]["needsMigrationReview"], true);
    }
}

#[test]
fn upgrade_reconciles_replays_and_preserves_separate_owner_evidence() {
    for corroborated in [false, true] {
        let db = Catalog::new();
        let mut accepted = ranked(1, 1);
        accepted["creator"] = json!("youtube_creator");
        db.sync(
            1000,
            vec![accepted],
            json!({"term":"coffee","complete":true}),
        );
        let mut duplicate = ranked(1, 1);
        duplicate["video"]["views"] = json!(999);
        duplicate["video"]["topic"] = json!("coffee");
        db.sync(1000, vec![duplicate], json!({"term":"other"}));
        if corroborated {
            db.sync(2000, vec![ranked(1, 1)], json!({"term":"confirmed"}));
        }
        // Before schema 20, changing the handle could write a second check for the same rank.
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute_batch("DELETE FROM rank_snapshot WHERE term='other';
            DELETE FROM window_membership WHERE term='other';
            UPDATE account_check SET scope=replace(scope,':youtube_long:other',':youtube_long:coffee')
                WHERE scope LIKE '%:youtube_long:other';
            PRAGMA user_version=19;").unwrap();
        let videos = db.json(&["library"])["videos"].as_array().unwrap().clone();
        assert_eq!(videos.len(), 1);
        assert_eq!(
            videos[0]["handle"],
            if corroborated {
                "author"
            } else {
                "youtube_creator"
            }
        );
        let history = db.json(&["history", "v1", "--platform", "youtube"]);
        assert_eq!(
            history.as_array().unwrap().len(),
            if corroborated { 2 } else { 1 }
        );
        assert_eq!(history[0]["views"], 100);
        if !corroborated {
            db.ok(&["resolve-youtube-owner", "v1", "confirmed"]);
        }
    }
}

#[test]
fn deletion_preserves_external_attachments_and_ambiguous_discoveries() {
    let db = Catalog::new();
    let external = db.0.path().join("external.mov");
    fs::write(&external, b"external").unwrap();
    db.save(&check(
        1000,
        json!([{"postId":"1","topic":"old","moviePath":external}]),
    ));
    let result = db.json(&["delete-topic", "old"]);
    assert_eq!(result["removed"], 1);
    assert!(result["publicationError"].is_null());
    assert!(external.is_file());
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    for ext in ["mp4", "mov"] {
        fs::write(root.join(format!("42.{ext}")), b"candidate").unwrap();
    }
    db.save(&check(2000, json!([{"postId":"42","topic":"old"}])));
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], false);
    assert_eq!(db.json(&["delete-topic", "old"])["removed"], 1);
    assert!(root.join("42.mp4").is_file() && root.join("42.mov").is_file());
}

#[test]
fn retired_discoveries_require_the_file_seen_by_the_library() {
    for disconnect in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let offline = db.0.path().join("offline");
        fs::create_dir(&root).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let unchanged = root.join("41.mp4");
        let changed = root.join("42.mp4");
        fs::write(&unchanged, b"owned").unwrap();
        fs::write(&changed, b"original").unwrap();
        db.save(&check(
            1000,
            json!([{"postId":"41","topic":"tea"},{"postId":"42","topic":"tea"}]),
        ));
        let library = db.json(&["library"]);
        assert!(
            library["videos"]
                .as_array()
                .unwrap()
                .iter()
                .all(|v| v["downloaded"] == true)
        );
        fs::rename(&changed, root.join("archive.mov")).unwrap();
        db.json(&["library"]);
        fs::write(&changed, b"replacement").unwrap();
        if !disconnect {
            db.ok(&["organize-media"]);
        }
        if disconnect {
            fs::rename(&root, &offline).unwrap();
        }
        assert_eq!(db.json(&["delete-topic", "tea"])["removed"], 2);
        if disconnect {
            fs::rename(&offline, &root).unwrap();
            db.ok(&["delete-topic", "tea"]);
        }
        assert_eq!(fs::read(changed).unwrap(), b"replacement");
        assert_eq!(fs::read(root.join("archive.mov")).unwrap(), b"original");
        assert!(!unchanged.exists());
        assert!(!root.join("tea/asl/tiktok/Content/41/source.mp4").exists());
    }
}

#[test]
fn only_posts_missing_a_movie_can_claim_a_retired_numeric_file() {
    for missing in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        fs::create_dir(&root).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let path = root.join("123.mp4");
        let own = root.join("attached.mov");
        fs::write(&path, b"discovery").unwrap();
        if !missing {
            fs::write(&own, b"attached").unwrap();
        }
        db.save(&check(
            1000,
            json!([{"postId":"1","topic":"old","moviePath":path},
            {"postId":"123","topic":"new","moviePath":own}]),
        ));
        assert_eq!(db.json(&["delete-topic", "old"])["removed"], 1);
        assert_eq!(path.exists(), missing);
        assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    }
}

#[test]
fn folder_selection_exports_absent_and_blank_topics_together() {
    let db = Catalog::new();
    db.save(&check(
        1000,
        json!([{"postId":"1"},{"postId":"2","topic":"  "},
        {"postId":"3","topic":"\t"},{"postId":"4","topic":"\u{2003}"}]),
    ));
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let export: Value =
        serde_json::from_slice(&fs::read(root.join("uncategorized/tiktok/hashtags.json")).unwrap())
            .unwrap();
    assert_eq!(export["totalPosts"], 4);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    assert!(
        !conn
            .prepare("SELECT 1 FROM pending_hashtag_export")
            .unwrap()
            .exists([])
            .unwrap()
    );
}

#[test]
fn reused_checks_survive_session_aliases_and_legacy_cross_topic_ranks() {
    for legacy in [false, true] {
        for altered_first in [false, true] {
            let db = Catalog::new();
            let video = json!({"postId":"p","views":100,"topic":"Cafe\u{301}","creativeFormat":"YouTube Long-Form"});
            db.save(&json!({"platform":"youtube","creator":"author","source":"test","status":"complete","singlePost":true,
                "checkedAt":1000,"sessionMode":"authenticated","sessionLabel":" Work ","videos":[video]}));
            let mut original = json!({"rank":1,"creator":"author","video":video});
            original["video"]["topic"] = json!("Café");
            let mut options = json!({"term":"coffee","complete":true,"sessionMode":"authenticated","sessionLabel":"work"});
            assert_eq!(
                db.sync(1000, vec![original.clone()], options.clone())["saved"],
                1
            );
            if legacy {
                let conn =
                    rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
                conn.execute_batch("DELETE FROM window_recovery; PRAGMA user_version=19;")
                    .unwrap();
            }
            options["sessionLabel"] = json!("Work");
            for altered in [altered_first, !altered_first] {
                let mut entry = original.clone();
                if altered {
                    entry["video"]["views"] = json!(999);
                }
                assert_eq!(
                    db.sync(1000, vec![entry], options.clone())["saved"],
                    if altered { 0 } else { 1 }
                );
            }
            let history = db.json(&["history", "p", "--platform", "youtube"]);
            assert_eq!(history.as_array().unwrap().len(), 1);
            assert_eq!(history[0]["views"], 100);
        }
    }
}

#[test]
fn contradictory_legacy_rank_candidates_need_a_snapshot_link() {
    for linked in [false, true] {
        for altered_first in [false, true] {
            let db = Catalog::new();
            let mut v = json!({"postId":"p","views":100,"topic":"coffee","creativeFormat":"YouTube Long-Form"});
            let original = json!({"rank":1,"creator":"author","video":v});
            db.save(
                &json!({"platform":"youtube","creator":"author","source":"test","status":"complete",
                "singlePost":true,"checkedAt":1000,"videos":[v]}),
            );
            let options = json!({"term":"coffee","complete":true});
            assert_eq!(
                db.sync(1000, vec![original.clone()], options.clone())["saved"],
                1
            );
            v["views"] = json!(999);
            let altered = json!({"rank":1,"creator":"youtube_creator","video":v});
            // Schema 19 could insert the altered check after sealing the rank with the single-post check.
            assert_eq!(
                db.sync(1000, vec![altered.clone()], json!({"term":"other"}))["saved"],
                1
            );
            let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
            conn.execute_batch("DELETE FROM rank_snapshot WHERE term='other';
                DELETE FROM window_membership WHERE term='other';
                DELETE FROM window_recovery;
                UPDATE account_check SET scope='post:p:window:12:youtube_long:coffee' WHERE scope LIKE '%:youtube_long:other';
                PRAGMA user_version=19;").unwrap();
            if linked {
                conn.execute("UPDATE rank_snapshot SET check_id=(SELECT id FROM account_check WHERE scope='post:p')",[]).unwrap();
            }
            for is_altered in [altered_first, !altered_first] {
                let entry = if is_altered { &altered } else { &original };
                assert_eq!(
                    db.sync(1000, vec![entry.clone()], options.clone())["saved"],
                    if linked && !is_altered { 1 } else { 0 }
                );
            }
            let history = db.json(&["history", "p", "--platform", "youtube"]);
            let rows = history.as_array().unwrap();
            assert_eq!(rows.len(), if linked { 1 } else { 2 });
            assert_eq!(rows[0]["views"], 100);
            if !linked {
                assert!(rows.iter().all(|r| r["needsMigrationReview"] == true));
            }
        }
    }
}

#[test]
fn automatic_pruning_counts_surviving_observations_after_migration() {
    for shared in [false, true] {
        let db = Catalog::new();
        db.sync(500, vec![ranked(2, 1)], json!({"term":"shared"}));
        if shared {
            db.sync(600, vec![ranked(2, 1)], json!({"term":"another"}));
        }
        db.sync(
            1000,
            vec![ranked(1, 1)],
            json!({"term":"café","complete":true}),
        );
        db.sync(
            1000,
            vec![ranked(2, 1)],
            json!({"term":"alias","complete":true}),
        );
        restore_v16_alias(&db);
        let result = db.sync(
            2000,
            vec![ranked(3, 1)],
            json!({"term":"shared","complete":true,"prune":true}),
        );
        assert_eq!(result["prunedCount"], if shared { 0 } else { 1 });
        assert_eq!(
            db.json(&["history", "v2", "--platform", "youtube"])
                .as_array()
                .unwrap()
                .is_empty(),
            !shared
        );
    }
}

#[cfg(unix)]
#[test]
fn selecting_a_folder_defers_an_unreadable_previous_folder() {
    use std::os::unix::fs::PermissionsExt;

    let db = Catalog::new();
    let previous = db.0.path().join("media");
    let next = db.0.path().join("new");
    let restricted = previous.join("private");
    fs::create_dir_all(&restricted).unwrap();
    fs::create_dir(&next).unwrap();
    db.ok(&["media-folder", previous.to_str().unwrap()]);
    db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
    let movie = restricted.join("42.mov");
    fs::write(&movie, b"file").unwrap();
    fs::set_permissions(&restricted, fs::Permissions::from_mode(0)).unwrap();
    let inaccessible = fs::read_dir(&restricted).is_err();
    let switch = db.cmd(&["media-folder", next.to_str().unwrap()]);
    fs::set_permissions(&restricted, fs::Permissions::from_mode(0o700)).unwrap();
    assert!(
        switch.status.success(),
        "{}",
        String::from_utf8_lossy(&switch.stderr)
    );
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    assert_eq!(
        conn.query_row("SELECT path FROM media_folder", [], |r| r
            .get::<_, String>(0))
            .unwrap(),
        next.canonicalize().unwrap().to_str().unwrap()
    );
    assert_eq!(
        conn.prepare("SELECT 1 FROM deferred_media_scan")
            .unwrap()
            .exists([])
            .unwrap(),
        inaccessible
    );
    db.ok(&["media-folder", previous.to_str().unwrap()]);
    assert!(
        !conn
            .prepare("SELECT 1 FROM deferred_media_scan")
            .unwrap()
            .exists([])
            .unwrap()
    );
    assert!(conn.prepare("SELECT 1 FROM managed_media_file WHERE post='42' AND discovered AND identity IS NOT NULL").unwrap().exists([]).unwrap());
}

#[test]
fn a_recorded_rank_digest_survives_an_independent_single_post_check_on_upgrade() {
    let db = Catalog::new();
    let check = |creator: &str, views: i64| {
        json!({"platform":"youtube","creator":creator,"source":"test",
        "status":"complete","singlePost":true,"checkedAt":1000,"videos":[{"postId":"p","views":views,
        "topic":"coffee","creativeFormat":"YouTube Long-Form"}]})
    };
    let entry = |creator: &str, views: i64| json!({"rank":1,"creator":creator,"video":check(creator,views)["videos"][0]});
    let options = json!({"term":"coffee","complete":true});
    db.save(&check("author", 100));
    assert_eq!(
        db.sync(1000, vec![entry("author", 100)], options.clone())["saved"],
        1
    );
    db.save(&check("youtube_creator", 999));
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute_batch("PRAGMA user_version=20").unwrap();
    assert_eq!(
        db.sync(1000, vec![entry("youtube_creator", 999)], options.clone())["saved"],
        0
    );
    assert_eq!(
        db.sync(1000, vec![entry("author", 100)], options)["saved"],
        1
    );
    let history = db.json(&["history", "p", "--platform", "youtube"]);
    let rows = history.as_array().unwrap();
    assert_eq!(rows.len(), 2);
    assert!(rows.iter().all(|r| r["needsMigrationReview"] != true));
}

#[test]
fn reattaching_in_a_new_folder_retires_the_old_discovery() {
    for upgrading in [false, true] {
        let db = Catalog::new();
        let old = db.0.path().join("old");
        let new = db.0.path().join("new");
        fs::create_dir(&old).unwrap();
        fs::create_dir(&new).unwrap();
        db.ok(&["media-folder", old.to_str().unwrap()]);
        let discovered = old.join("42.mp4");
        fs::write(&discovered, b"original").unwrap();
        db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
        assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
        db.ok(&["media-folder", new.to_str().unwrap()]);
        let explicit = new.join("now.mov");
        fs::write(&explicit, b"new").unwrap();
        db.ok(&["attach-movie", "42", explicit.to_str().unwrap()]);
        if upgrading {
            let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
            conn.execute_batch("UPDATE managed_media_file SET discovery_active=1 WHERE discovered;
                PRAGMA user_version=21").unwrap();
        }
        db.ok(&["delete-topic", "tea"]);
        db.ok(&["media-folder", old.to_str().unwrap()]);
        assert_eq!(fs::read(discovered).unwrap(), b"original");
        assert!(!explicit.exists());
    }
}

#[test]
fn upgrading_a_path_only_claim_requires_explicit_confirmation_to_delete() {
    for confirm in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        fs::create_dir(&root).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let movie = root.join("42.mp4");
        fs::write(&movie, b"original").unwrap();
        db.save(&check(
            1000,
            json!([{"postId":"42","topic":"tea","moviePath":movie}]),
        ));
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute_batch("UPDATE managed_media_file SET identity=NULL; PRAGMA user_version=20")
            .unwrap();
        fs::rename(&movie, root.join("archived.mov")).unwrap();
        fs::write(&movie, b"replacement").unwrap();
        assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
        if confirm {
            db.ok(&["attach-movie", "42", movie.to_str().unwrap()]);
        }
        db.ok(&["delete-topic", "tea"]);
        assert_eq!(movie.exists(), !confirm);
        assert_eq!(fs::read(root.join("archived.mov")).unwrap(), b"original");
    }
}

#[test]
fn blank_measurements_keep_the_topic_in_each_projection() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let mut first = check(1000, json!([{"postId":"42","topic":"coffee","views":10}]));
    first["sessionMode"] = json!("authenticated");
    first["sessionLabel"] = json!("Work");
    db.save(&first);
    db.save(&check(
        1100,
        json!([{"postId":"42","topic":"coffee","views":15}]),
    ));
    for (index, topic) in [Value::Null, json!("  "), json!("\t"), json!("\u{2003}")]
        .into_iter()
        .enumerate()
    {
        let mut later = first.clone();
        later["checkedAt"] = json!(2000 + index);
        later["videos"][0]["views"] = json!(30 + index);
        later["videos"][0]["topic"] = topic;
        db.save(&later);
        let lib = db.json(&["library"]);
        let post = &lib["videos"][0];
        assert_eq!(post["topic"], "coffee");
        let scopes = post["scopedMetrics"].as_array().unwrap();
        assert!(!scopes.is_empty());
        assert!(scopes.iter().all(|scope| scope["topic"] == "coffee"));
        let export: Value =
            serde_json::from_slice(&fs::read(root.join("coffee/tiktok/hashtags.json")).unwrap())
                .unwrap();
        assert_eq!(export["totalPosts"], 1);
    }
}

#[cfg(unix)]
#[test]
fn returning_to_an_incomplete_scan_reconciles_deleted_posts() {
    use std::os::unix::fs::PermissionsExt;
    let db = Catalog::new();
    let old = db.0.path().join("old");
    let new = db.0.path().join("new");
    let hidden = old.join("restricted");
    fs::create_dir_all(&hidden).unwrap();
    fs::create_dir(&new).unwrap();
    db.ok(&["media-folder", old.to_str().unwrap()]);
    db.save(&check(
        1000,
        json!([{"postId":"42","topic":"tea"},{"postId":"43","topic":"tea"},{"postId":"44","topic":"tea"}]),
    ));
    let previously_observed = hidden.join("44.mp4");
    fs::write(&previously_observed, b"seen before the switch").unwrap();
    db.ok(&["library"]);
    let seen = old.join("42.mp4");
    let unseen = hidden.join("43.mp4");
    fs::write(&seen, b"seen at switch").unwrap();
    fs::write(&unseen, b"unseen at switch").unwrap();
    fs::set_permissions(&hidden, fs::Permissions::from_mode(0)).unwrap();
    let restricted = fs::read_dir(&hidden).is_err();
    let switched = db.cmd(&["media-folder", new.to_str().unwrap()]);
    fs::set_permissions(&hidden, fs::Permissions::from_mode(0o700)).unwrap();
    assert!(switched.status.success());
    db.ok(&["delete-topic", "tea"]);
    let result = db.cmd(&["media-folder", old.to_str().unwrap()]);
    assert!(result.status.success());
    assert!(!seen.exists());
    assert!(!previously_observed.exists());
    assert_eq!(unseen.exists(), restricted);
    if restricted {
        let output = String::from_utf8_lossy(&result.stdout);
        assert!(
            output.contains("tiktok:43") && output.contains("43.mp4"),
            "{output}"
        );
        fs::rename(unseen, hidden.join("archived.mov")).unwrap();
        let retry = db.json(&["delete-topic", "tea"]);
        assert!(retry["publicationError"].is_null());
    }
}

#[cfg(target_os = "macos")]
#[test]
fn retry_removes_only_the_sidecar_fingerprinted_before_the_movie_was_deleted() {
    for replace in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let lesson = root.join("42");
        fs::create_dir_all(&lesson).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let movie = lesson.join("source.mp4");
        let sidecar = lesson.join("lesson.json");
        fs::write(&movie, b"owned movie").unwrap();
        fs::write(
            &sidecar,
            br#"{"recordingId":"tiktok:42","platform":"tiktok","postId":"42"}"#,
        )
        .unwrap();
        db.save(&check(
            1000,
            json!([{"postId":"42","topic":"tea","moviePath":movie}]),
        ));
        let flag = |value| {
            Command::new("chflags")
                .arg(value)
                .arg(&sidecar)
                .status()
                .unwrap()
                .success()
        };
        assert!(flag("uchg"));
        let result = db.cmd(&["delete-topic", "tea"]);
        assert!(flag("nouchg"));
        assert!(result.status.success());
        let first: Value = serde_json::from_slice(&result.stdout).unwrap();
        assert!(first["publicationError"].is_string());
        assert!(!movie.exists());
        fs::write(&movie, b"new footage").unwrap();
        if replace {
            fs::rename(&sidecar, lesson.join("old.json")).unwrap();
            fs::write(&sidecar, b"unrelated document").unwrap();
        }
        assert!(db.json(&["media-folder", lesson.to_str().unwrap()])["publicationError"].is_null());
        assert_eq!(fs::read(&movie).unwrap(), b"new footage");
        assert_eq!(sidecar.exists(), replace);
        if replace {
            assert_eq!(fs::read(sidecar).unwrap(), b"unrelated document");
        }
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        assert!(
            !conn
                .prepare("SELECT 1 FROM pending_media_cleanup")
                .unwrap()
                .exists([])
                .unwrap()
        );
    }
}

#[test]
fn ranked_format_corrections_respect_manual_edits_time_and_evidence() {
    for manual in [false, true] {
        let db = Catalog::new();
        let entry = ranked(1, 1);
        let shorts = json!({"window":"youtube_shorts"});
        db.sync(1000, vec![entry.clone()], shorts.clone());
        if manual {
            db.ok(&[
                "tag-video",
                "v1",
                "--platform",
                "youtube",
                "--format",
                "YouTube Short",
            ]);
        }
        let mut confirmed = entry.clone();
        confirmed["formatConfirmed"] = json!(true);
        db.sync(
            2000,
            vec![confirmed.clone()],
            json!({"window":"youtube_long"}),
        );
        db.sync(1500, vec![confirmed], shorts.clone());
        db.sync(3000, vec![entry], shorts);
        assert_eq!(
            db.json(&["library"])["videos"][0]["creativeFormat"],
            if manual {
                "YouTube Short"
            } else {
                "YouTube Long-Form"
            }
        );
    }
}

#[test]
fn confirmed_format_converges_across_arrival_orders_and_import_paths() {
    for use_check in [false, true] {
        for order in [
            [0, 1, 2],
            [0, 2, 1],
            [1, 0, 2],
            [1, 2, 0],
            [2, 0, 1],
            [2, 1, 0],
        ] {
            let db = Catalog::new();
            for event in order {
                if event == 2 && use_check {
                    db.save(&json!({"platform":"youtube","creator":"author","source":"import","status":"complete",
                        "checkedAt":200,"singlePost":true,"videos":[{"postId":"v1",
                            "creativeFormat":"YouTube Long-Form","formatConfirmed":true}]}));
                } else {
                    let (at, window) = [
                        (100, "youtube_shorts"),
                        (300, "youtube_shorts"),
                        (200, "youtube_long"),
                    ][event];
                    let mut entry = ranked(1, 1);
                    entry["formatConfirmed"] = json!(event == 2);
                    assert_eq!(
                        db.sync(
                            at,
                            vec![entry],
                            json!({"term":format!("t{event}"),"window":window})
                        )["saved"],
                        1
                    );
                }
            }
            assert_eq!(
                db.json(&["library"])["videos"][0]["creativeFormat"],
                "YouTube Long-Form"
            );
        }
    }
    for windows in [
        ["youtube_long", "youtube_shorts"],
        ["youtube_shorts", "youtube_long"],
    ] {
        let db = Catalog::new();
        for window in windows {
            let mut entry = ranked(1, 1);
            entry["formatConfirmed"] = json!(true);
            assert_eq!(
                db.sync(200, vec![entry], json!({"window":window}))["saved"],
                1
            );
        }
        assert_eq!(
            db.json(&["library"])["videos"][0]["creativeFormat"],
            "YouTube Long-Form"
        );
    }
}

#[test]
fn deleting_an_observation_topic_preserves_the_verified_ranking_retry() {
    let db = Catalog::new();
    let mut video = json!({"postId":"p","topic":"Cafe\u{301}","views":100,"creativeFormat":"YouTube Long-Form"});
    db.save(
        &json!({"platform":"youtube","creator":"author","source":"test","checkedAt":1000,
        "status":"complete","singlePost":true,"videos":[video]}),
    );
    video["topic"] = json!("Café");
    let mut entry = json!({"rank":1,"creator":"author","video":video});
    assert_eq!(
        db.sync(1000, vec![entry.clone()], json!({"term":"coffee"}))["saved"],
        1
    );
    db.ok(&["delete-topic", "Café"]);
    assert_eq!(
        db.sync(1000, vec![entry.clone()], json!({"term":"coffee"}))["saved"],
        1
    );
    entry["video"]["views"] = json!(101);
    assert_eq!(
        db.sync(1000, vec![entry], json!({"term":"coffee"}))["saved"],
        0
    );
}

#[test]
fn equivalent_legacy_movie_paths_cannot_reacquire_replacement_footage() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let movie = root.join("42.mp4");
    fs::write(&movie, b"original").unwrap();
    let alias = format!("{}/./42.mp4", root.display());
    db.save(&check(
        1000,
        json!([{"postId":"42","topic":"tea","moviePath":alias}]),
    ));
    db.save(&check(
        2000,
        json!([{"postId":"42","topic":"tea","moviePath":root.join("absent.mov")}]),
    ));
    // Recreate the ownership spelling actually stored by v23. Keep the historical fingerprint.
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute(
        "UPDATE managed_media_file SET path=?1 WHERE path=?2",
        [&alias, movie.to_str().unwrap()],
    )
    .unwrap();
    conn.execute_batch("PRAGMA user_version=23").unwrap();
    fs::rename(&movie, root.join("backup.dat")).unwrap();
    fs::write(&movie, b"replacement").unwrap();
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], false);
    db.ok(&["organize-media"]);
    db.ok(&["delete-topic", "tea"]);
    assert_eq!(fs::read(&movie).unwrap(), b"replacement");
}

#[test]
fn explicit_attachment_cleanup_follows_overlapping_roots() {
    for child_first in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let child = root.join("inner");
        fs::create_dir_all(&child).unwrap();
        let movie = child.join("attached.mov");
        fs::write(&movie, b"original").unwrap();
        let (first, last) = if child_first {
            (&child, &root)
        } else {
            (&root, &child)
        };
        db.ok(&["media-folder", first.to_str().unwrap()]);
        db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
        db.ok(&["attach-movie", "42", movie.to_str().unwrap()]);
        db.ok(&["media-folder", last.to_str().unwrap()]);
        assert!(db.json(&["delete-topic", "tea"])["publicationError"].is_null());
        assert!(!movie.exists());
    }
}

#[test]
fn restored_post_retains_only_its_current_attachment() {
    for (reused, recipient, lesson) in [(true, "42", false), (false, "42", false), (true, "43", false), (true, "43", true)] {
        let db = Catalog::new();
        let root = db.0.path().join("a");
        let other = db.0.path().join("b");
        fs::create_dir(&root).unwrap();
        fs::create_dir(&other).unwrap();
        let movie = if lesson { root.join("source.mp4") } else { root.join("old.mov") };
        if lesson {
            fs::write(root.join("lesson.json"), r#"{"recordingId":"tiktok:42","postId":"42"}"#).unwrap();
        }
        fs::write(&movie, b"original").unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        db.save(&check(
            1000,
            json!([{"postId":"42","topic":"tea","moviePath":movie}]),
        ));
        db.ok(&["media-folder", other.to_str().unwrap()]);
        db.ok(&["delete-topic", "tea"]);
        let new_movie = if reused {
            movie.clone()
        } else {
            other.join("new.mov")
        };
        if !reused {
            fs::write(&new_movie, b"new").unwrap();
        }
        db.save(&check(
            2000,
            json!([{"postId":recipient,"topic":"coffee","moviePath":new_movie}]),
        ));
        assert!(db.json(&["media-folder", root.to_str().unwrap()])["publicationError"].is_null());
        assert!(new_movie.exists());
        assert_eq!(movie.exists(), reused);
        db.ok(&["delete-topic", "coffee"]);
        if !reused { db.ok(&["media-folder", other.to_str().unwrap()]); }
        assert!(!new_movie.exists());
        assert!(!root.join("lesson.json").exists());
    }
}

#[cfg(unix)]
#[test]
fn returning_before_deletion_preserves_a_replacement_seen_during_partial_discovery() {
    use std::os::unix::fs::PermissionsExt;
    let db = Catalog::new();
    let old = db.0.path().join("old");
    let new = db.0.path().join("new");
    let hidden = old.join("hidden");
    fs::create_dir_all(&hidden).unwrap();
    fs::create_dir(&new).unwrap();
    db.ok(&["media-folder", old.to_str().unwrap()]);
    db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
    let movie = old.join("42.mp4");
    fs::write(&movie, b"original").unwrap();
    fs::set_permissions(&hidden, fs::Permissions::from_mode(0)).unwrap();
    let switched = db.cmd(&["media-folder", new.to_str().unwrap()]);
    fs::set_permissions(&hidden, fs::Permissions::from_mode(0o700)).unwrap();
    assert!(switched.status.success());
    fs::rename(&movie, old.join("original.mov")).unwrap();
    fs::write(&movie, b"replacement").unwrap();
    db.ok(&["media-folder", old.to_str().unwrap()]);
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], false);
    db.ok(&["delete-topic", "tea"]);
    assert_eq!(fs::read(movie).unwrap(), b"replacement");
}

#[test]
fn discovering_the_same_movie_from_a_nested_root_cleans_it_in_that_root() {
    let db = Catalog::new();
    let parent = db.0.path().join("media");
    let child = parent.join("movies");
    fs::create_dir_all(&child).unwrap();
    let movie = child.join("42.mp4");
    fs::write(&movie, b"original").unwrap();
    db.ok(&["media-folder", parent.to_str().unwrap()]);
    db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    db.ok(&["media-folder", child.to_str().unwrap()]);
    db.ok(&["delete-topic", "tea"]);
    assert!(!movie.exists());
}

#[test]
fn switching_away_from_an_offline_folder_keeps_unseen_candidates_for_review() {
    for explicit in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("creators.sqlite3.videos");
        let offline = db.0.path().join("offline");
        let next = db.0.path().join("other");
        fs::create_dir(&root).unwrap();
        fs::create_dir(&next).unwrap();
        if explicit {
            db.ok(&["media-folder", root.to_str().unwrap()]);
        }
        db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
        let unseen = root.join("42.mp4");
        fs::write(&unseen, b"unknown").unwrap();
        fs::rename(&root, &offline).unwrap();
        db.ok(&["media-folder", next.to_str().unwrap()]);
        db.ok(&["delete-topic", "tea"]);
        fs::rename(offline, &root).unwrap();
        let result = db.json(&["media-folder", root.to_str().unwrap()]);
        assert!(
            result["publicationError"]
                .as_str()
                .unwrap()
                .contains("42.mp4")
        );
        assert_eq!(fs::read(&unseen).unwrap(), b"unknown");
        fs::rename(unseen, root.join("archived.mov")).unwrap();
        assert!(db.json(&["delete-topic", "tea"])["publicationError"].is_null());
    }
}

#[test]
fn cleanup_uses_the_same_discovery_identity_as_the_library() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let movie = root.join("42.mp4");
    fs::write(&movie, b"first post").unwrap();
    db.save(&check(1000, json!([{"postId":"42","topic":"tea"}])));
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    fs::rename(&movie, root.join("original.mov")).unwrap();
    fs::write(&movie, b"second post").unwrap();
    db.save(&check(
        2000,
        json!([{"postId":"41","topic":"coffee","moviePath":movie}]),
    ));
    db.ok(&["delete-topic", "coffee"]);
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], false);
    assert!(!movie.exists());
    assert_eq!(fs::read(root.join("original.mov")).unwrap(), b"first post");
}

#[test]
fn a_historical_format_correction_preserves_measurements_and_scoped_drops() {
    for (favorite, ranked_correction) in [(false, false), (true, false), (false, true), (true, true)] {
        for late in [false, true] {
            let db = Catalog::new();
            let check = |at, term, format, confirmed, views| json!({"platform":"youtube","creator":"author",
                "source":"test","status":"complete","singlePost":true,"checkedAt":at,
                "videos":[{"postId":"v1","topic":term,"creativeFormat":format,"formatConfirmed":confirmed,"views":views}]});
            let (before, after, term) = if favorite {
                ("YouTube Long-Form", "YouTube Short", "tea")
            } else {
                ("YouTube Short", "YouTube Long-Form", "coffee")
            };
            db.save(&check(100, "coffee", before, false, 42));
            if favorite { db.ok(&["set-favorite","v1","--platform","youtube","--favorite","true"]); }
            let correct = || {
                if ranked_correction {
                    let window = if favorite { "youtube_shorts" } else { "youtube_long" };
                    let entry = json!({"rank":1,"creator":"author","formatConfirmed":true,"video":{"postId":"v1","views":89}});
                    let report = db.sync(150, vec![entry], json!({"term":term,"window":window,"complete":false}));
                    assert_eq!(report["saved"], 1);
                } else {
                    db.save(&check(150, term, after, true, 89));
                }
            };
            if !late { correct(); }
            db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
            if late { correct(); }
            let history = db.json(&["history","v1","--platform","youtube"]);
            assert_eq!(history[0]["views"], 42);
            assert_eq!(history[1]["views"], 89);
            if favorite {
                let lib = db.json(&["library"]);
                let v = lib["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
                assert!(v["windowMemberships"].as_array().unwrap().iter().any(|m| m["term"]=="coffee" && m["status"]=="dropped"));
            }
        }
    }
}

#[test]
fn replay_after_favoriting_keeps_the_original_removal() {
    let db = Catalog::new();
    let check = |at, term| json!({"platform":"youtube","creator":"author","checkedAt":at,"singlePost":true,
        "source":"test","status":"complete","videos":[{"postId":"v1","topic":term,"creativeFormat":"YouTube Short"}]});
    db.save(&check(50, "neutral"));
    db.save(&check(100, "coffee"));
    let options = json!({"term":"coffee","window":"youtube_shorts","complete":true});
    db.sync(200, vec![ranked(2, 1)], options);
    db.ok(&["set-favorite","v1","--platform","youtube","--favorite","true"]);
    db.save(&check(100, "coffee"));
    let mut sighting = ranked(1, 51);
    sighting["video"]["views"] = json!(999);
    let report = db.sync(300, vec![sighting], json!({"term":"coffee","window":"youtube_shorts","complete":false}));
    assert_eq!(report["saved"], 1);
    assert_eq!(report["skippedFrozenFavorites"], 0);
    let history = db.json(&["history", "v1", "--platform", "youtube"]);
    assert_eq!(history.as_array().unwrap().last().unwrap()["views"], 999);
}

#[test]
fn deleting_an_interrupted_copy_preserves_replacement_footage() {
    for replaced in [false, true] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        fs::create_dir(&root).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let source = root.join("legacy.mov");
        fs::write(&source, b"original").unwrap();
        db.save(&check(50, json!([{"postId":"42","topic":"coffee","moviePath":source}])));
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute_batch("CREATE TRIGGER stop BEFORE UPDATE OF attached_movie ON video
            BEGIN SELECT RAISE(ABORT,'test interruption'); END;").unwrap();
        assert!(!db.cmd(&["organize-media"]).status.success());
        conn.execute_batch("DROP TRIGGER stop").unwrap();
        let dest = root.join("coffee/asl/tiktok/Content/42/source.mp4");
        assert_eq!(fs::read(&dest).unwrap(), b"original");
        if replaced {
            fs::rename(&dest, root.join("previous.mov")).unwrap();
            fs::write(&dest, b"replacement").unwrap();
        }
        db.ok(&["delete-topic","coffee"]);
        assert_eq!(dest.exists(), replaced);
        if replaced { assert_eq!(fs::read(dest).unwrap(), b"replacement"); }
        assert_eq!(conn.query_row("SELECT COUNT(*) FROM pending_movie_publication", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
    }
}

#[test]
fn external_playback_verifies_the_file_without_claiming_it_for_cleanup() {
    let db = Catalog::new();
    let movie = db.0.path().join("external.mov");
    fs::write(&movie, b"original").unwrap();
    db.save(&check(50, json!([{"postId":"42","topic":"coffee"}])));
    db.ok(&["attach-movie","42",movie.to_str().unwrap()]);
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    fs::rename(&movie, db.0.path().join("original.mov")).unwrap();
    fs::write(&movie, b"replacement").unwrap();
    assert!(db.json(&["library"])["videos"][0]["moviePath"].is_null());
    db.ok(&["attach-movie","42",movie.to_str().unwrap()]);
    assert_eq!(db.json(&["library"])["videos"][0]["downloaded"], true);
    db.ok(&["delete-topic","coffee"]);
    assert_eq!(fs::read(movie).unwrap(), b"replacement");
}

#[test]
fn archived_checks_keep_their_identity_owner_edits_and_managed_movie() {
    let db = Catalog::new();
    let root = db.0.path().join("media");
    fs::create_dir(&root).unwrap();
    db.ok(&["media-folder", root.to_str().unwrap()]);
    let movie = root.join("original.mov");
    fs::write(&movie, b"footage").unwrap();
    let first = json!({"platform":"youtube","creator":"author","source":"test","status":"complete","singlePost":true,
        "checkedAt":100,"videos":[{"postId":"v1","topic":"coffee","title":"Demo #shorts","hashtags":["shorts"],"views":42,"moviePath":movie}]});
    db.save(&first);
    db.ok(&["tag-video","v1","--platform","youtube","--brand","Acme","--hook","Question"]);
    db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
    db.save(&first);
    let mut conflict = first.clone();
    conflict["videos"][0]["views"] = json!(77);
    assert!(!db.record(&conflict).status.success());
    let mut correction = json!({"platform":"youtube","creator":"otherauthor","source":"test","status":"complete","singlePost":true,
        "checkedAt":150,"videos":[{"postId":"v1","topic":"coffee","title":"Tutorial","hashtags":[],"views":89}]});
    assert!(!db.record(&correction).status.success());
    correction["creator"] = json!("youtube_creator");
    db.save(&correction);
    let library = db.json(&["library"]);
    let card = library["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
    assert_eq!(card["handle"], "author");
    assert_eq!(card["brand"], "Acme");
    assert_eq!(card["hookType"], "Question");
    assert_eq!(card["downloaded"], true);
    let history = db.json(&["history","v1","--platform","youtube"]);
    assert_eq!(history[0]["views"], 42);
    assert_eq!(history[1]["views"], 89);
    db.ok(&["delete-topic","coffee"]);
    assert!(!movie.exists());
}

#[test]
fn late_long_form_correction_unfreezes_a_favorite_after_an_inferred_drop() {
    let db = Catalog::new();
    let check = |at, term, format, confirmed| json!({"platform":"youtube","creator":"author","source":"test",
        "status":"complete","singlePost":true,"checkedAt":at,
        "videos":[{"postId":"v1","topic":term,"creativeFormat":format,"formatConfirmed":confirmed}]});
    db.save(&check(100, "coffee", "YouTube Short", false));
    db.ok(&["set-favorite","v1","--platform","youtube","--favorite","true"]);
    let scope = json!({"term":"coffee","window":"youtube_shorts","complete":true});
    db.sync(200, vec![ranked(2, 1)], scope.clone());
    db.sync(250, vec![ranked(2, 1)], scope);
    let mut sighting = ranked(1, 51);
    sighting["video"]["views"] = json!(999);
    let report = db.sync(300, vec![sighting], json!({"term":"coffee","window":"youtube_shorts","complete":false}));
    assert_eq!(report["skippedFrozenFavorites"], 1);
    db.save(&check(150, "tea", "YouTube Long-Form", true));
    let history = db.json(&["history","v1","--platform","youtube"]);
    assert_eq!(history.as_array().unwrap().last().unwrap()["views"], 999);
}

#[test]
fn confidence_promotion_reconciles_existing_ranks_in_either_delivery_order() {
    for late in [false, true] {
        let db = Catalog::new();
        db.save(&json!({"platform":"youtube","creator":"author","source":"test","status":"complete","singlePost":true,
            "checkedAt":100,"videos":[{"postId":"v1","topic":"coffee","creativeFormat":"YouTube Long-Form","formatConfirmed":true}]}));
        db.ok(&["set-favorite","v1","--platform","youtube","--favorite","true"]);
        let sighting = |confirmed| {
            let mut entry = ranked(1, 1);
            entry["formatConfirmed"] = json!(confirmed);
            db.sync(150, vec![entry], json!({"term":"tea","window":"youtube_shorts","complete":false}))
        };
        sighting(false);
        if !late { sighting(true); }
        db.sync(200, vec![ranked(2, 1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
        if late { sighting(true); }
        let library = db.json(&["library"]);
        let card = library["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
        assert!(card["windowMemberships"].as_array().unwrap().iter().any(|m| m["term"]=="coffee" && m["status"]=="dropped"));
        sighting(true);
        assert_eq!(db.json(&["library"])["videos"], library["videos"]);
    }
}

#[test]
fn external_reacquisition_after_a_folder_switch_requires_movie_evidence() {
    let db = Catalog::new();
    let a = db.0.path().join("media-a");
    let b = db.0.path().join("media-b");
    fs::create_dir(&a).unwrap();
    fs::create_dir(&b).unwrap();
    db.ok(&["media-folder", a.to_str().unwrap()]);
    let movie = a.join("original.mov");
    fs::write(&movie, b"original").unwrap();
    db.save(&check(50, json!([{"postId":"42","topic":"coffee","moviePath":movie}])));
    db.ok(&["media-folder", b.to_str().unwrap()]);
    fs::rename(&movie, a.join("previous.mov")).unwrap();
    fs::write(&movie, b"new footage").unwrap();
    db.save(&check(100, json!([{"postId":"42","topic":"coffee","thumbnailPath":movie}])));
    assert!(db.json(&["library"])["videos"][0]["moviePath"].is_null());
    db.ok(&["attach-movie","42",movie.to_str().unwrap()]);
    assert_eq!(db.json(&["library"])["videos"][0]["moviePath"], json!(movie.canonicalize().unwrap()));
    db.ok(&["delete-topic","coffee"]);
    db.ok(&["media-folder", a.to_str().unwrap()]);
    assert_eq!(fs::read(movie).unwrap(), b"new footage");
}

#[test]
fn sparse_retry_of_pre_upgrade_window_requires_the_original_digest() {
    let db = Catalog::new();
    let options = json!({"term":"coffee","source":"review","complete":false});
    let entry = |title: &str, views: Option<i64>| {
        json!({"creator":"author","rank":1,"video":{
            "postId":"first000001","title":title,"hashtags":[],"views":views
        }})
    };
    let run = |at, title, views| db.sync(at, vec![entry(title, views)], options.clone());
    assert_eq!(run(1000, "Opening", Some(100))["saved"], 1);
    assert_eq!(run(2000, "Corrected caption", Some(100))["saved"], 1);
    assert_eq!(run(3000, "New measurement", Some(900))["saved"], 1);
    {
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        // These digests were captured from a SQLite catalog written by 1ffd081.
        let digests: Vec<String> = conn
            .prepare("SELECT digest FROM account_check ORDER BY checked")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert_eq!(
            digests,
            [
                "a8977129649633b71dfb776dfe3a7952fe850c61d0fb4756269f220ec9e86b85",
                "f273bd5661ba2618014d60075126683ed2d06a618340d0d4a3cf676b730b47c2",
                "be8fb95dd666ce1533a1f8623825e85b5922ad6b5286466b67859c487d35efe5",
            ]
        );
        conn.execute_batch("DROP TABLE legacy_window_input; PRAGMA user_version=29;")
            .unwrap();
    }
    assert_eq!(run(2000, "Corrected caption", None)["saved"], 1);
    assert_eq!(run(2000, "Corrected caption", Some(101))["saved"], 0);
    assert_eq!(run(2000, "Different caption", None)["saved"], 0);
    assert_eq!(run(3000, "New measurement", None)["saved"], 0);
    assert_eq!(run(4000, "Fresh", Some(900))["saved"], 1);
    assert_eq!(run(4000, "Fresh", None)["saved"], 0);
    assert_eq!(db.json(&["library"])["videos"][0]["observationCount"], 4);
}

#[test]
fn known_video_owner_receives_placeholder_checks_without_changing_raw_replay_identity() {
    let db = Catalog::new();
    let submit = |at, creator| {
        db.sync(
            at,
            vec![json!({"creator":creator, "rank":1,
        "video":{"postId":"video1","views":at}})],
            json!({"complete":false}),
        )
    };
    assert_eq!(submit(1000, "author")["saved"], 1);
    assert_eq!(submit(2000, "youtube_creator")["saved"], 1);
    assert_eq!(submit(2000, "youtube_creator")["saved"], 1);
    assert_eq!(submit(2000, "author")["saved"], 0);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM creator", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        1
    );
    assert_eq!(
        conn.query_row(
            "SELECT handle FROM account_check ORDER BY checked DESC LIMIT 1",
            [],
            |r| r.get::<_, String>(0)
        )
        .unwrap(),
        "author"
    );
    let lib = db.json(&["library"]);
    assert_eq!(lib["videos"][0]["handle"], "author");
    assert_eq!(lib["creators"][0]["accounts"][0]["lastAttempt"], 2000);
}

#[test]
fn historical_sparse_replays_are_independent_of_arrival_order() {
    for reverse in [false, true] {
        let db = Catalog::new();
        let run = |time, views: Option<i64>, likes: Option<i64>| {
            db.sync(time, vec![
            json!({"rank":1,"creator":"author","video":{"postId":"video1","title":"Coffee","hashtags":[],
                                                       "views":views,"likes":likes}})
        ], json!({"complete":false}))
        };
        for t in [1000, 2000] {
            assert_eq!(run(t, Some(100), Some(20))["saved"], 1);
        }
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute_batch("DROP TABLE legacy_window_replay; DROP TABLE legacy_window_input; PRAGMA user_version=29;").unwrap();
        let mut retries = [(Some(100), None), (None, Some(20))];
        if reverse {
            retries.reverse();
        }
        assert_eq!(run(2000, retries[0].0, retries[0].1)["saved"], 1);
        // Schema 30 kept only the first verified sparse digest.
        conn.execute_batch(
            "UPDATE legacy_window_input SET input_digest=(
            SELECT digest FROM legacy_window_replay WHERE check_id=legacy_window_input.check_id);
            DROP TABLE legacy_window_replay; PRAGMA user_version=30;",
        )
        .unwrap();
        for (views, likes) in retries.into_iter().rev().cycle().take(4) {
            assert_eq!(run(2000, views, likes)["saved"], 1);
        }
        assert_eq!(run(2000, None, Some(21))["saved"], 0);
    }
}

#[test]
fn outlier_count_and_age_follow_the_metric_observation() {
    let db = Catalog::new();
    let posts: Vec<_> = (0..6)
        .map(|i| {
            json!({"postId":i.to_string(), "publishedAt":100,
        "topic":if i == 0 {"coffee"} else {"peers"}, "views":if i == 0 {1000} else {10}})
        })
        .collect();
    db.save(&check(1000, json!(posts)));
    let views_outliers = || {
        db.json(&["library"])["outliers"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|row| row["topic"] == "coffee" && row["metric"] == "views")
            .cloned()
            .collect::<Vec<_>>()
    };
    let first = views_outliers();
    assert_eq!(first.len(), 1);
    db.save(&check(100_000, json!([{"postId":"0","likes":20}])));
    assert_eq!(views_outliers(), first);
    db.save(&check(101_000, json!([{"postId":"0","views":10}])));
    assert!(views_outliers().is_empty());
}

#[test]
fn crm_clear_and_stage_only_edits_are_distinct() {
    let db = Catalog::new();
    db.ok(&["track", "@alice"]);
    db.ok(&["set-outreach","alice","--status","contacted","--notes","Quoted 400"]);
    db.ok(&["set-outreach","alice","--status","active"]);
    assert_eq!(db.json(&["library"])["creators"][0]["outreachNotes"], "Quoted 400");
    db.ok(&["set-outreach","alice","--status","active","--notes",""]);
    assert!(db.json(&["library"])["creators"][0]["outreachNotes"].is_null());
}

#[test]
fn contact_defaults_respect_unicode_whitespace_in_legacy_notes() {
    let db = Catalog::new();
    db.ok(&["track", "maker"]);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    for (legacy, expected) in [
        (None, "First"),
        (Some(" \t\n\u{85}\u{a0}\u{2003}"), "First"),
        (Some(" \tQuoted 400\n"), " \tQuoted 400\n"),
        (Some("\u{200b}"), "\u{200b}"),
        (Some("\0after"), "\0after"),
    ] {
        conn.execute("UPDATE creator SET outreach_notes=?1 WHERE id='maker'", [legacy]).unwrap();
        for subject in ["First", "Retry"] {
            db.ok(&["set-outreach", "maker", "--status", "contacted", "--notes-if-empty", subject]);
            let creator = &db.json(&["library"])["creators"][0];
            assert_eq!(creator["outreachStatus"], "contacted");
            assert_eq!(creator["outreachNotes"], expected);
        }
    }
}

#[test]
fn invalid_outreach_files_preserve_the_saved_stage_and_note() {
    let db = Catalog::new();
    db.ok(&["track", "maker"]);
    db.ok(&["set-outreach", "maker", "--status", "active", "--notes", "rate"]);
    let file = db.0.path().join("outreach.json");
    for invalid in [
        json!({"creatorID":"maker"}),
        json!({"creatorID":"maker","status":"passed","notes":"one","notesIfEmpty":"two"}),
        json!({"creatorID":"maker","status":"passed","note":"typo"}),
        json!({"creatorID":"maker","status":"unknown","notes":"two"}),
    ] {
        fs::write(&file, invalid.to_string()).unwrap();
        assert!(!db.cmd(&["edit-outreach", file.to_str().unwrap()]).status.success());
        let creator = &db.json(&["library"])["creators"][0];
        assert_eq!(creator["outreachStatus"], "active");
        assert_eq!(creator["outreachNotes"], "rate");
    }
}

#[test]
fn clearing_tags_preserves_unedited_fields_and_rejected_deconstruction_preserves_analysis() {
    let db = Catalog::new();
    db.save(&check(1000, json!([{"postId":"42","views":10}])));
    let path = db.0.path().join("analysis.json");
    let analysis = json!({"hookType":"question","cta":"Download"});
    fs::write(&path, analysis.to_string()).unwrap();
    db.ok(&["tag-video","42","--brand","Acme","--hook","Question","--format","Tutorial","--cta","Download",
            "--deconstruction-file", path.to_str().unwrap()]);
    db.ok(&["tag-video","42","--brand","","--hook","","--format",""]);
    for invalid in ["{", r#"{"hookType":false}"#, r#"{"unknown":1}"#] {
        fs::write(&path, invalid).unwrap();
        assert!(!db.cmd(&["tag-video","42","--cta","changed","--deconstruction-file",path.to_str().unwrap()]).status.success());
    }
    let lib = db.json(&["library"]);
    let video = &lib["videos"][0];
    for key in ["brand","creativeFormat","hookType"] { assert!(video[key].is_null()); }
    assert_eq!(video["ctaText"], "Download");
    let retained: Value = serde_json::from_str(video["deconstructionJson"].as_str().unwrap()).unwrap();
    assert_eq!(retained["hookType"], analysis["hookType"]);
    assert_eq!(retained["cta"], analysis["cta"]);
    assert_eq!(retained["onScreenHookText"], json!([]));
}

#[test]
fn analysis_style_survives_classification_updates_and_legacy_upgrade() {
    let db = Catalog::new();
    let observe = |at, format: &str| db.save(&json!({"platform":"youtube","creator":"alice","checkedAt":at,
        "source":"test","status":"complete","singlePost":true,"videos":[{"postId":"clip","creativeFormat":format,"formatConfirmed":true}]}));
    observe(1000, "YouTube Short");
    let file = db.0.path().join("analysis.json");
    fs::write(&file, r#"{"creativeFormat":"Tutorial"}"#).unwrap();
    db.ok(&["tag-video","clip","--platform","youtube","--format","Tutorial","--deconstruction-file",file.to_str().unwrap()]);
    let assert_fields = |expected: &str| {
        let lib = db.json(&["library"]);
        assert_eq!(lib["videos"][0]["creativeFormat"], expected);
        assert_eq!(lib["videos"][0]["creativeStyle"], "Tutorial");
    };
    assert_fields("YouTube Short");
    {
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute_batch("ALTER TABLE video DROP COLUMN creative_style;
            ALTER TABLE pruned_video DROP COLUMN creative_style;
            UPDATE video SET creative_format='Tutorial', format_observed_at=NULL;
            PRAGMA user_version=31;").unwrap();
    }
    assert_fields("YouTube Short");
    observe(2000,"YouTube Long-Form");
    assert_fields("YouTube Long-Form");
    db.ok(&["tag-video","clip","--platform","youtube","--creative-style",""]);
    let lib = db.json(&["library"]);
    assert_eq!(lib["videos"][0]["creativeFormat"], "YouTube Long-Form");
    assert!(lib["videos"][0]["creativeStyle"].is_null());
}

#[test]
fn legacy_style_clear_and_platform_override_clear_target_independent_fields() {
    let db = Catalog::new();
    db.save(&json!({"platform":"youtube","creator":"alice","checkedAt":1000,"source":"test","status":"complete",
        "singlePost":true,"videos":[{"postId":"clip","creativeFormat":"YouTube Short","formatConfirmed":true}]}));
    let tag = |flag, value| db.ok(&["tag-video", "clip", "--platform", "youtube", flag, value]);
    let fields = || {
        let lib = db.json(&["library"]);
        let video = &lib["videos"][0];
        json!([video["creativeFormat"], video["creativeStyle"]])
    };
    tag("--format", "Tutorial");
    tag("--format", "");
    assert_eq!(fields(), json!(["YouTube Short", null]));
    tag("--creative-style", "Tutorial");
    tag("--platform-format", "YouTube Long-Form");
    assert_eq!(fields(), json!(["YouTube Long-Form", "Tutorial"]));
    tag("--platform-format", "");
    assert_eq!(fields(), json!(["YouTube Short", "Tutorial"]));
}

#[test]
fn imported_styles_and_platform_evidence_agree_across_arrival_order_and_upgrade() {
    for style_first in [false, true] {
        let db = Catalog::new();
        let observe = |format, at| db.save(&json!({"platform":"youtube","creator":"alice","checkedAt":at,
            "source":"test","singlePost":true,"status":"complete","videos":[{"postId":"clip","creativeFormat":format,"formatConfirmed":true}]}));
        if style_first { observe("Tutorial", 100); }
        observe("YouTube Short", 200);
        if !style_first { observe("Tutorial", 100); }
        let assert_video = |style: &str| {
            let library = db.json(&["library"]);
            assert_eq!(library["videos"][0]["creativeFormat"], "YouTube Short");
            assert_eq!(library["videos"][0]["creativeStyle"], style);
        };
        assert_video("Tutorial");

        // Recreate the version 32 representation that blocked the saved confirmed observation.
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute("UPDATE video SET creative_format='Tutorial',format_observed_at=100,creative_style=?1",
            [if style_first { None } else { Some("Manual edit") }]).unwrap();
        conn.execute_batch("PRAGMA user_version=32").unwrap();
        assert_video(if style_first { "Tutorial" } else { "Manual edit" });
    }
}

#[test]
fn historical_recovery_respects_cleared_and_untouched_tags() {
    let db = Catalog::new();
    let observe = |at, topic, title| db.save(&json!({"platform":"youtube","creator":"author","checkedAt":at,
        "source":"test","singlePost":true,"status":"complete","videos":[{"postId":"v1","topic":topic,"title":title}]}));
    observe(100, "coffee", "Demo #shorts");
    db.ok(&["tag-video","v1","--platform","youtube","--brand","Acme","--creative-style","Tutorial","--hook","Question"]);
    let report = db.sync(200, vec![ranked(2,1)], json!({"term":"coffee","window":"youtube_shorts","complete":true}));
    assert_eq!(report["prunedCount"], 1);
    observe(350, "tea", "Demo");
    db.ok(&["tag-video","v1","--platform","youtube","--brand","New","--creative-style","Walkthrough"]);
    db.ok(&["tag-video","v1","--platform","youtube","--brand","","--creative-style","","--cta","Try"]);
    observe(150, "coffee", "A long tutorial");
    let lib = db.json(&["library"]);
    let card = lib["videos"].as_array().unwrap().iter().find(|v| v["postId"]=="v1").unwrap();
    assert_eq!(card["hookType"], "Question");
    assert_eq!(card["ctaText"], "Try");
    assert!(card["creativeStyle"].is_null() && card["brand"].is_null());
    assert_eq!(db.json(&["history","v1","--platform","youtube"]).as_array().unwrap().len(), 3);
}

#[test]
fn upgrading_topic_revision_trigger_preserves_current_refresh() {
    let db = Catalog::new();
    let set = |state| db.ok(&["set-topic-state", "coffee", "--state", state]);
    let revision = || db.json(&["library"])["savedTopicRevisions"]["coffee"].clone();
    set("saved");
    db.ok(&["set-topic-state", "tea", "--state", "archived"]);
    let original = revision();
    assert!(original.is_string());
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    let states = || {
        let mut query = conn.prepare(
            "SELECT term, status, updated_at, revision FROM topic_state
             JOIN topic_refresh_revision USING(term) ORDER BY term",
        ).unwrap();
        query.query_map([], |row| Ok((
            row.get::<_, String>(0)?, row.get::<_, String>(1)?,
            row.get::<_, i64>(2)?, row.get::<_, String>(3)?,
        ))).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap()
    };
    let before = states();
    assert_eq!(before.len(), 2);
    conn.execute_batch(
        "DROP TRIGGER change_topic_revision;
         CREATE TRIGGER change_topic_revision AFTER UPDATE OF status ON topic_state
         WHEN NEW.status <> OLD.status BEGIN
             INSERT OR REPLACE INTO topic_refresh_revision(term) VALUES (NEW.term);
         END;
         PRAGMA user_version=33;",
    ).unwrap();
    assert_eq!(revision(), original);
    assert_eq!(states(), before);
    db.ok(&["set-topic-state", "tea", "--state", "active"]);
    assert_eq!(db.json(&["library"])["activeTopics"], json!(["tea"]));
    set("saved");
    assert_eq!(revision(), original);
    set("archived");
    assert!(revision().is_null());
    set("saved");
    let restored = revision();
    assert!(restored.is_string());
    assert_ne!(restored, original);
}

#[test]
fn quiet_import_requires_the_original_saved_topic_revision() {
    let db = Catalog::new();
    let rev = || db.json(&["library"])["savedTopicRevisions"]["coffee"].as_str().unwrap().to_owned();
    db.ok(&["set-topic-state","coffee","--state","saved"]);
    let old = rev();
    let path = db.0.path().join("refresh.json");
    fs::write(&path, json!([{"platform":"tiktok","creator":"author","checkedAt":250,"source":"auto","singlePost":true,
        "status":"complete","videos":[{"postId":"1","topic":"Coffee","views":25}]}]).to_string()).unwrap();
    let write = |revision: &str| db.json(&["record-checks",path.to_str().unwrap(),"--saved-topic-revision",revision]);
    db.ok(&["set-topic-state","coffee","--state","archived"]);
    db.ok(&["set-topic-state","coffee","--state","saved"]);
    assert_eq!(write(&old)["saved"], 0);
    let before_delete = rev();
    db.ok(&["delete-topic","coffee"]);
    assert_eq!(write(&before_delete)["saved"], 0);
    db.ok(&["set-topic-state","coffee","--state","saved"]);
    assert_ne!(rev(), before_delete);
    assert_eq!(write(&before_delete)["saved"], 0);
    assert!(db.json(&["library"])["videos"].as_array().unwrap().is_empty());
    assert_eq!(write(&rev())["saved"], 1);
}

#[test]
fn saved_comment_limits_break_ties_by_identity() {
    for reversed in [false, true] {
        let db = Catalog::new();
        db.save(&check(1000, json!([{"postId":"42"}])));
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        for index in 0..32 {
            let n = if reversed { 31 - index } else { index };
            let likes = if n == 31 { 9 } else { 1 };
            let time = if n == 30 { 2000 } else { 1000 };
            conn.execute(
                "INSERT INTO video_comment(platform,post,comment_id,text,likes,scraped_at)
                 VALUES ('tiktok','42',?1,'A saved comment',?2,?3)",
                rusqlite::params![format!("{n:02}"), likes, time],
            ).unwrap();
        }
        let library = db.json(&["library"]);
        let rows = library["videos"][0]["savedComments"].as_array().unwrap();
        let ids: Vec<_> = rows.iter().map(|row| row["commentId"].as_str().unwrap()).collect();
        let expected: Vec<_> = [31, 30].into_iter().chain(0..28).map(|n| format!("{n:02}")).collect();
        assert_eq!(ids, expected);
    }
}

#[test]
fn anonymous_comment_replays_preserve_colons_and_legacy_ids() {
    use sha2::{Digest, Sha256};

    let a = json!({"author":"a:b","text":"sample quote","likes":9});
    let b = json!({"author":"a","text":"b:sample quote","likes":4});
    let legacy_id = format!("{:x}", Sha256::digest("a:b:sample quote"))[..16].to_owned();
    for comments in [[&a, &b], [&b, &a]] {
        for seed_legacy in [true, false] {
            let db = Catalog::new();
            db.save(&check(1000, json!([{"postId":"42"}])));
            if seed_legacy {
                let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
                conn.execute(
                    "INSERT INTO video_comment(platform,post,comment_id,author,text,likes,scraped_at)
                     VALUES ('tiktok','42',?1,'a:b','sample quote',2,1000)", [&legacy_id],
                ).unwrap();
            }
            for _ in 0..2 {
                db.submit_json("save-comments", &json!({"postId":"42", "comments":comments}));
                let library = db.json(&["library"]);
                let rows = library["videos"][0]["savedComments"].as_array().unwrap();
                assert_eq!(rows.len(), 2);
                for (row, expected) in rows.iter().zip([&a, &b]) {
                    for field in ["author", "text", "likes"] {
                        assert_eq!(row[field], expected[field]);
                    }
                }
                if seed_legacy { assert_eq!(rows[0]["commentId"], legacy_id); }
            }
        }
    }
}

#[test]
fn direct_download_receipt_preserves_commits_and_the_acquisition_session() {
    use std::os::unix::fs::MetadataExt;
    for (platform, url, post, cookie, label) in [
        ("tiktok", "https://www.tiktok.com/@author/video/123", "123", Some("sessionid=fixture"), Some("Work")),
        ("youtube", "https://www.youtube-nocookie.com/embed/first000001", "first000001", Some("SID=fixture"), Some("Work")),
        ("tiktok", "https://www.tiktok.com/@author/video/456", "456", Some("sessionid=fixture"), None),
        ("youtube", "https://youtu.be/other000002", "other000002", None, None),
    ] {
        let db = Catalog::new();
        let root = db.0.path().join("media");
        let lesson = root.join("tea/author").join(platform).join("Ads").join(post);
        fs::create_dir_all(&lesson).unwrap();
        db.ok(&["media-folder", root.to_str().unwrap()]);
        let movie = lesson.join("source.mp4");
        fs::write(&movie, b"acquired movie").unwrap();

        // Resume immediately after the download has published its reserved file, before
        // the first observation. This exercises the real attachment transaction offline.
        let movie = movie.canonicalize().unwrap();
        let m = fs::metadata(&movie).unwrap();
        let identity = format!("{}:{}:{}:{}:{}", m.dev(), m.ino(), m.len(), m.mtime(), m.mtime_nsec());
        let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
        conn.execute("INSERT INTO pending_movie_publication(platform,post,path,identity) VALUES (?,?,?,?)",
            rusqlite::params![platform, post, movie.to_str(), identity]).unwrap();
        let export = root.join("tea").join(platform).join("hashtags.json");
        fs::create_dir_all(&export).unwrap();
        let file = db.0.path().join("fixture.txt");
        let mut args = vec!["download-url", url, "--handle", "author", "--ad", "--topic", "tea"];
        if let Some(cookie) = cookie {
            fs::write(&file, cookie).unwrap();
            args.extend(["--cookie-file", file.to_str().unwrap()]);
        }
        if let Some(label) = label { args.extend(["--session-label", label]); }
        args.push("--report");
        if let (Some(cookie), Some(_)) = (cookie, label) {
            let (name, _) = cookie.split_once('=').unwrap();
            let host = format!("www.{platform}.com");
            // A search login and a site-wide preference cannot identify a named movie request.
            for rows in [
                format!("{host}\tFALSE\t/search\tTRUE\t0\t{name}\tfixture\n{host}\tFALSE\t/\tTRUE\t0\ttheme\tlight"),
                format!("{host}\tFALSE\t/\tTRUE\t0\ttheme\tlight; {name}=fixture"),
                format!("{host}\tFALSE\t/\tTRUE\t1\t{name}\texpired"),
            ] {
                fs::write(&file, format!("# Netscape HTTP Cookie File\n{rows}\n")).unwrap();
                let failed = db.cmd(&args);
                assert!(!failed.status.success());
                assert!(String::from_utf8_lossy(&failed.stderr).contains("cookie"));
                assert_eq!(db.json(&["library"])["videos"].as_array().unwrap().len(), 0);
            }
            let path = if platform == "tiktok" { "/@author/video" } else { "/watch" };
            fs::write(&file, format!("# Netscape HTTP Cookie File\n{host}\tFALSE\t{path}\tTRUE\t0\t{name}\tfixture==\n")).unwrap();
        }
        let receipt = db.json(&args);
        assert_eq!(fs::canonicalize(receipt["savedPath"].as_str().unwrap()).unwrap(), movie);
        assert!(receipt["publicationError"].as_str().unwrap().contains("tea"));
        let video = &db.json(&["library"])["videos"][0];
        let expected_mode = if cookie.is_some() { "authenticated" } else { "anonymous" };
        assert_eq!(video["downloaded"], true);
        assert_eq!(video["observedSessions"], json!([{"sessionMode":expected_mode,"sessionLabel":label}]));
        let pending = || conn.prepare("SELECT 1 FROM pending_hashtag_export WHERE term='tea' AND platform=?")
            .unwrap().exists([platform]).unwrap();
        assert!(pending());

        // A retry from another named account must not relabel the original observation.
        if label.is_some() {
            let position = args.iter().position(|arg| *arg == "--session-label").unwrap();
            args[position + 1] = "Another account";
        }
        args.pop();
        assert!(!db.cmd(&args).status.success(), "legacy mode must surface publication failure");
        fs::remove_dir(&export).unwrap();
        let path = String::from_utf8(db.ok(&args)).unwrap();
        assert_eq!(fs::canonicalize(path.trim()).unwrap(), movie);
        assert!(!pending());
        assert_eq!(fs::read(&movie).unwrap(), b"acquired movie");
        let (count, mode, account): (i64, String, Option<String>) = conn.query_row(
            "SELECT COUNT(*),c.session_mode,c.session_label FROM observation o JOIN account_check c ON c.id=o.check_id WHERE o.platform=? AND o.post=?",
            [platform, post], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        assert_eq!(count, 1);
        assert_eq!(mode, expected_mode);
        assert_eq!(account.as_deref(), label);
    }
}

#[test]
fn historical_movie_tag_copies_follow_analysis_until_independently_confirmed() {
    let db = Catalog::new();
    let old_movie = db.0.path().join("old.mp4");
    let new_movie = db.0.path().join("new.mp4");
    fs::write(&old_movie, b"first").unwrap();
    fs::write(&new_movie, b"second").unwrap();
    db.save(&check(100, json!([{"postId":"42","moviePath":old_movie,"views":5},
                               {"postId":"43","views":4}])));
    // Recreate the row written by the old application, including a subsequent manual CTA.
    let sql = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    let old = json!({"sourceMoviePath":old_movie, "hookType":"Tutorial","creativeFormat":"App demo","cta":"Try it"});
    sql.execute("UPDATE video SET deconstruction_json=?1, hook_type='Tutorial', creative_format='App demo',
        format_observed_at=NULL, cta_text='Ask me' WHERE post='42'", [old.to_string()]).unwrap();
    // Pre-revision app records have the complete analysis but no source path.
    let early = json!({"generatedByModel":false, "onScreenHookText":[], "hookType":"Early hook"});
    sql.execute("UPDATE video SET deconstruction_json=?1, hook_type='Early hook' WHERE post='43'",
        [early.to_string()]).unwrap();
    db.ok(&["attach-movie", "42", new_movie.to_str().unwrap()]);
    let card = |id: &str| db.json(&["library"])["videos"].as_array().unwrap().iter()
        .find(|video| video["postId"] == id).unwrap().clone();
    let replaced = card("42");
    assert!(replaced["hookType"].is_null() && replaced["creativeFormat"].is_null());
    assert_eq!(replaced["ctaText"], "Ask me");

    let file = db.0.path().join("analysis.json");
    fs::write(&file, r#"{"hookType":"POV","creativeFormat":"Walkthrough","cta":"Download"}"#).unwrap();
    db.ok(&["tag-video", "42", "--expected-movie", replaced["moviePath"].as_str().unwrap(),
            "--deconstruction-file", file.to_str().unwrap()]);
    db.ok(&["tag-video","43","--deconstruction-file",file.to_str().unwrap()]);
    assert!(card("43")["hookType"].is_null());
    let updated = card("42");
    assert!(updated["hookType"].is_null() && updated["creativeFormat"].is_null());
    let saved: Value = serde_json::from_str(updated["deconstructionJson"].as_str().unwrap()).unwrap();
    assert_eq!(saved["hookType"], "POV");
    assert_eq!(updated["ctaText"], "Ask me");
    let raw: (String,String) = sql.query_row("SELECT hook_type,creative_format FROM video WHERE post='42'", [],
        |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
    assert_eq!(raw, ("Tutorial".to_owned(), "App demo".to_owned()));
    db.ok(&["tag-video","42","--hook=Tutorial"]);
    db.ok(&["attach-movie", "42", old_movie.to_str().unwrap()]);
    let confirmed = card("42");
    assert_eq!(confirmed["hookType"], "Tutorial");
    assert!(confirmed["creativeFormat"].is_null());
    assert_eq!(confirmed["ctaText"], "Ask me");
}

#[test]
fn historical_single_character_opportunity_rules_remain_removable() {
    let db = Catalog::new();
    db.ok(&["library"]);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    conn.execute("INSERT INTO opportunity_keyword VALUES ('tea','mention','猫',0)", []).unwrap();
    db.ok(&["remove-opportunity-keyword", "tea", "--category", "mention", "--phrase", "猫"]);
    assert_eq!(db.json(&["library"])["opportunityKeywords"], json!([]));
}

#[test]
fn mac_app_request_rejects_invalid_arguments_before_opening_the_catalog() {
    let directory = tempfile::tempdir().unwrap();
    let db = directory.path().join("unused.sqlite3");
    let request = directory.path().join("args.json");
    for payload in [json!({"database": db}), json!(["--database", db, "version"])] {
        fs::write(&request, serde_json::to_vec(&payload).unwrap()).unwrap();
        let output = Command::new(env!("CARGO_BIN_EXE_sm-analysis"))
            .arg("creator-request")
            .arg(&request)
            .output()
            .unwrap();
        assert!(!output.status.success());
        assert!(!db.exists());
    }
}

#[test]
fn deleted_topics_stay_deleted_on_legacy_import_replay() {
    let db = Catalog::new();
    db.ok(&["set-topic-state", "Existing", "--state", "saved"]);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    // Reopen the previous schema, including an outstanding refresh revision.
    conn.execute_batch("DROP TABLE IF EXISTS legacy_topic_import_exclusion; PRAGMA user_version=35;").unwrap();
    let revision: String = conn.query_row("SELECT revision FROM topic_refresh_revision WHERE term='existing'", [], |r| r.get(0)).unwrap();
    assert_eq!(db.json(&["library"])["savedTopicRevisions"]["existing"], revision);
    db.ok(&["delete-topic", " École "]);
    let legacy = json!({"saved":["école","Tea","Other"],"archived":["Existing","Retry"]});
    db.submit_json("import-topic-states", &legacy);
    db.ok(&["delete-topic", "TEA"]);
    conn.execute_batch("CREATE TRIGGER reject_delete BEFORE DELETE ON topic_state WHEN OLD.term='retry'
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;").unwrap();
    assert!(!db.cmd(&["delete-topic","retry"]).status.success());
    db.submit_json("import-topic-states", &legacy);
    let library = db.json(&["library"]);
    assert_eq!(library["savedNiches"], json!(["existing","other"]));
    assert_eq!(library["archivedTopics"], json!(["retry"]));
    assert_eq!(library["savedTopicRevisions"]["existing"], revision);
    let rejected_markers: i64 = conn.query_row("SELECT count(*) FROM legacy_topic_import_exclusion", [], |r| r.get(0)).unwrap();
    assert_eq!(rejected_markers, 2, "a rejected deletion must also roll back its exclusion");
    db.ok(&["set-topic-state", "Tea", "--state", "saved"]);
    db.submit_json("import-topic-states", &legacy);
    assert_eq!(db.json(&["library"])["savedNiches"], json!(["existing","other","tea"]));
}

#[test]
fn batch_topic_revision_survives_upgrade_and_rejects_stale_rankings_and_imports() {
    let db = Catalog::new();
    let revision = |term: &str| db.json(&["library"])["batchTopicRevisions"][term].as_str().unwrap().to_owned();
    let observe = |term: &str, at: i64| {
        let post = if term == "research" { "11" } else { "12" };
        db.save(&check(at, json!([{"postId":post, "topic":term, "views":1}])));
    };
    db.ok(&["set-topic-state", "keep", "--state", "saved"]);
    db.ok(&["set-topic-state", "active", "--state", "saved"]);
    db.ok(&["set-topic-state", "active", "--state", "active"]);
    db.ok(&["delete-topic", "research"]);
    observe("research", 100);
    observe("unrelated", 101);
    let conn = rusqlite::Connection::open(db.0.path().join("creators.sqlite3")).unwrap();
    // Reopen an actual v36 deletion marker and pending explicit workspace revisions.
    conn.execute_batch("ALTER TABLE legacy_topic_import_exclusion DROP COLUMN revision; PRAGMA user_version=36;").unwrap();
    let unrelated = revision("unrelated");
    let path = db.0.path().join("input.json");
    let apply = |term: &str, rev: &str, is_ranked: bool, empty: bool| {
        if is_ranked {
            let entries = if empty { vec![] } else { vec![json!({"rank":1,"creator":"author","video":{"postId":"123","views":10}})] };
            fs::write(&path, json!({"term":term,"topicRevision":rev,"window":"tiktok",
                "scrapedAt":300,"source":"batch","entries":entries}).to_string()).unwrap();
            db.cmd(&["sync-window", path.to_str().unwrap()])
        } else {
            let checks = if empty { vec![] } else { vec![json!({"platform":"tiktok","creator":"author","singlePost":true,
                "checkedAt":400,"status":"complete","source":"batch","videos":[{"postId":"13","topic":term,"views":10}]})] };
            fs::write(&path, json!(checks).to_string()).unwrap();
            db.cmd(&["record-checks", path.to_str().unwrap(), "--refresh-topic", term, rev])
        }
    };
    for term in ["keep", "active", "research"] {
        let old = revision(term);
        assert!(apply(term, &old, false, true).status.success());
        db.ok(&["set-topic-state", term, "--state", "archived"]);
        for ranked in [false, true] {
            assert!(!apply(term, &old, ranked, false).status.success());
        }
        db.ok(&["delete-topic", term]);
        assert!(!apply(term, &old, true, false).status.success());
        if term == "research" { observe(term, 200); } else { db.ok(&["set-topic-state", term, "--state", "saved"]); }
        let fresh = revision(term);
        assert_ne!(old, fresh);
        for ranked in [false, true] {
            for empty in [false, true] {
                let rejected = apply(term, &old, ranked, empty);
                assert!(!rejected.status.success());
                assert!(String::from_utf8_lossy(&rejected.stderr).contains("changed since"));
            }
        }
        assert!(apply(term, &fresh, true, false).status.success());
        assert!(apply(term, &fresh, false, true).status.success());
        assert_eq!(revision("unrelated"), unrelated);
    }
    for (term, state) in [("keep", "saved"), ("active", "archived")] {
        db.ok(&["set-topic-state", term, "--state", state]);
        if state == "archived" {
            conn.execute("DELETE FROM topic_refresh_revision WHERE term=?1", [term]).unwrap();
        } else {
            conn.execute("UPDATE topic_refresh_revision SET revision='' WHERE term=?1", [term]).unwrap();
        }
        let library = db.json(&["library"]);
        let list = if state == "saved" { "savedNiches" } else { "archivedTopics" };
        assert!(library[list].as_array().unwrap().contains(&json!(term)));
        assert!(library["batchTopicRevisions"][term].is_null());
        assert!(library["savedTopicRevisions"][term].is_null());
        for rev in ["", "research:"] {
            assert!(!apply(term, rev, true, false).status.success());
        }
    }
    let active = revision("research");
    fs::write(&path, json!([{"platform":"tiktok","creator":"author","singlePost":true,"checkedAt":500,"status":"complete",
        "source":"batch","videos":[{"postId":"14","topic":"unrelated"}]}]).to_string()).unwrap();
    assert!(!db.cmd(&["record-checks", path.to_str().unwrap(), "--refresh-topic","research",&active]).status.success());
    assert!(db.json(&["library"])["videos"].as_array().unwrap().iter().all(|v| v["postId"] != "14"));
}
