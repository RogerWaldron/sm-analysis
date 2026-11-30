-- Check digests use the original path spellings. Recover their formats before these updates.
-- Pin legacy aliases only when the current location already has a catalog claim.
UPDATE observation AS o SET movie=catalog_media_path(movie) WHERE movie!=catalog_media_path(movie)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(o.platform,o.post,catalog_media_path(o.movie)));
UPDATE observation AS o SET thumbnail=catalog_media_path(thumbnail) WHERE thumbnail!=catalog_media_path(thumbnail)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(o.platform,o.post,catalog_media_path(o.thumbnail)));
UPDATE video AS v SET attached_movie=catalog_media_path(attached_movie) WHERE attached_movie!=catalog_media_path(attached_movie)
AND EXISTS (SELECT 1 FROM managed_media_file m WHERE (m.platform,m.post,m.path)=(v.platform,v.post,catalog_media_path(v.attached_movie)));

-- A staged movie can outlive the transaction that attaches it to a post.
CREATE TABLE IF NOT EXISTS pending_movie_publication (
    platform TEXT NOT NULL, post TEXT NOT NULL, path TEXT NOT NULL, identity TEXT NOT NULL,
    PRIMARY KEY(platform,post,path)
) WITHOUT ROWID;

PRAGMA user_version=26;
