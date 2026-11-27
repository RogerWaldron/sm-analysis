CREATE TABLE playlist (
    id TEXT PRIMARY KEY,
    handle TEXT NOT NULL REFERENCES channel(handle),
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    checked INTEGER NOT NULL
);
CREATE TABLE playlist_entry (
    playlist TEXT NOT NULL REFERENCES playlist(id),
    position INTEGER NOT NULL,
    post TEXT NOT NULL REFERENCES video(post),
    cursor TEXT NOT NULL,
    save_available INTEGER NOT NULL CHECK(save_available IN (0,1)),
    PRIMARY KEY(playlist,position),
    UNIQUE(playlist,post)
);
PRAGMA user_version = 2;
