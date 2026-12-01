-- Recover format evidence overwritten by an earlier deconstruction. Preserve
-- unrelated manual classifications, including explicit Short/Long overrides.
UPDATE video AS v
SET creative_style = creative_format,
    (creative_format, format_observed_at, format_confirmed) = (
        SELECT format, checked, confirmed FROM format_observation f
        WHERE f.platform = v.platform AND f.post = v.post
        ORDER BY confirmed DESC, checked DESC, (format = 'YouTube Long-Form') DESC LIMIT 1
    )
WHERE platform = 'youtube' AND creative_format IS NOT NULL
  AND creative_format NOT IN ('YouTube Short', 'YouTube Long-Form')
  AND ((instr(lower(creative_format), 'short') = 0 AND instr(lower(creative_format), 'long') = 0)
       OR creative_format = CASE WHEN json_valid(deconstruction_json) THEN deconstruction_json->>'creativeFormat' END)
  AND EXISTS (SELECT 1 FROM format_observation f WHERE f.platform = v.platform AND f.post = v.post);

UPDATE video SET creative_style = creative_format, creative_format = NULL,
    format_observed_at = NULL, format_confirmed = 0
WHERE platform = 'youtube' AND creative_style IS NULL
  AND creative_format NOT IN ('YouTube Short', 'YouTube Long-Form')
  AND ((instr(lower(creative_format), 'short') = 0 AND instr(lower(creative_format), 'long') = 0)
       OR creative_format = CASE WHEN json_valid(deconstruction_json) THEN deconstruction_json->>'creativeFormat' END);

UPDATE pruned_video SET creative_style = manual_format, manual_format = NULL
WHERE manual_format NOT IN ('YouTube Short', 'YouTube Long-Form')
  AND ((instr(lower(manual_format), 'short') = 0 AND instr(lower(manual_format), 'long') = 0)
       OR manual_format = CASE WHEN json_valid(deconstruction_json) THEN deconstruction_json->>'creativeFormat' END);

PRAGMA user_version = 32;
