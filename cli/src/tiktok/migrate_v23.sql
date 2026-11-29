ALTER TABLE video ADD COLUMN format_observed_at INTEGER;
ALTER TABLE video ADD COLUMN format_confirmed INTEGER NOT NULL DEFAULT 0;

-- Earlier versions did not record manual format edits. Recognize a ranking
-- default only when the first observed time has one ranked format, the saved
-- format still matches it, and the video has no accompanying manual tags.
WITH first_seen AS (
    SELECT post,MIN(checked) AS checked FROM observed_video
    WHERE platform='youtube' GROUP BY post
), initial_format AS (
    SELECT r.post,CASE MIN(r.window) WHEN 'youtube_shorts' THEN 'YouTube Short'
        WHEN 'youtube_long' THEN 'YouTube Long-Form' END AS format,
        r.scraped_at
    FROM rank_snapshot r JOIN first_seen f ON f.post=r.post AND f.checked=r.scraped_at
    WHERE r.platform='youtube'
    GROUP BY r.post,r.scraped_at HAVING COUNT(DISTINCT r.window)=1
)
UPDATE video AS v SET format_observed_at=(
    SELECT MAX(r.scraped_at) FROM rank_snapshot r WHERE r.platform=v.platform AND r.post=v.post
    AND r.window=CASE v.creative_format WHEN 'YouTube Short' THEN 'youtube_shorts' ELSE 'youtube_long' END
) FROM initial_format f
WHERE v.platform='youtube' AND v.post=f.post AND v.creative_format=f.format
    AND v.brand IS NULL AND v.hook_type IS NULL AND v.cta_text IS NULL AND v.deconstruction_json IS NULL;
