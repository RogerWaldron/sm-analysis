# Value object registry

This registry records validated values examined in the functional programming audit. A covered entry has passing construction and reconstruction checks through its consumer. The TikTok listing response and database playlist row carry fields derived from the playlist link.

| ID | Value | Status |
| --- | --- | --- |
| VO-PLAYLIST-001 | [PlaylistLink](../../mac/Playlist/TikTokPlaylist.swift#L14) | Covered |
| VO-YT-001 | [ChannelDestination](../../mac/Catalog/YouTubeScraper.swift#L1074) | Covered |
| VO-CATALOG-001 | [SessionDataScope](../../mac/Catalog/ResearchSession.swift#L8) | Covered |
| VO-CATALOG-002 | [AutoRefreshSchedule](../../mac/Catalog/BatchRefreshView.swift#L34) | Covered |
| VO-CATALOG-003 | [CreatorConcentration](../../mac/Catalog/AnalyticsCore.swift#L127) | Covered |
| VO-CATALOG-004 | [EngagementMetrics](../../mac/Catalog/DomainTypes.swift#L307) | Covered |
| VO-CATALOG-005 | [ViewMomentum](../../mac/Catalog/DomainTypes.swift#L383) | Covered |
| VO-CATALOG-006 | [BreakoutRate](../../mac/Catalog/BreakoutRate.swift) | Covered |
| VO-CATALOG-007 | [ViewsPerFollower](../../mac/Catalog/DomainTypes.swift#L284) | Covered |
| VO-CATALOG-008 | [ViewMedian](../../mac/Catalog/ViewMedian.swift) | Covered |
| VO-CATALOG-009 | [BreakoutLift](../../mac/Catalog/BreakoutLift.swift) | Covered |

## VO-PLAYLIST-001 · PlaylistLink

The helper constructs a link from pasted text for listing and from the stored URL for download preparation. It accepts an HTTPS TikTok creator playlist route on the bare, mobile or www host. The link carries a lowercase ASCII handle, a nonempty display name and one to twenty ASCII ID digits. The handle admits letters, digits, underscores and dots. The ID retains leading zeros. The CLI uses the ID as its TikTok playlist key.

Equivalent links produce the same canonical URL and decoded fields. The helper drops surrounding whitespace, sharing parameters, fragments and a trailing slash, and emits the www host. Escaped delimiters inside the display name remain data. For example, A%2FB and A%252FB represent different names. Encoded separators between route components, numeric port overrides, credentials and non-ASCII handle letters fail validation. No consumer hashes or orders link values.

The regression probe covers normalization, malformed input, URL reconstruction, the Referer and the serialized listing. Database coverage includes owner continuity when the listing is empty. On first import the pasted link supplies the only owner information for an empty playlist. [Probe](../../tests/PlaylistProbe.swift#L126) · [Catalog test](../../cli/src/tiktok/playlist.rs#L1762) · [Audit findings](../audits/functional-programming/review.md#playlist-link-identity-at-2d3cbdd)

## VO-YT-001 · ChannelDestination

YouTube creator search reads a profile handle or an opaque channel ID from a complete channel URL. A root-relative route and its bare, www or mobile YouTube HTTP(S) URL yield the same destination. An optional trailing slash, query or fragment does not change its identity. Explicit ports must match the scheme default. Profile handles follow the catalog’s ASCII alphabet and compare in lowercase. Channel IDs retain their case and never supply a handle by themselves.

[Video search](../../mac/Catalog/YouTubeScraper.swift#L1601) also checks profile destinations across the owner label. A single distinct handle supplies the owner. Missing handles allow later enrichment. Conflicting handles exclude the card from discovery and stop the verified ranking at that position. [Owner agreement tests](../../tests/unit/SearchObservationTests.swift#L399)

[Watch enrichment](../../mac/Catalog/YouTubeScraper.swift#L646) resolves root-relative and absolute player profiles with the same rule. Disagreement across players or with a named card leaves the creator unresolved and suppresses oEmbed lookup, even when no counts are present. [Owner dispute tests](../../tests/unit/WatchEvidenceTests.swift#L39) · [Profile route tests](../../tests/unit/WatchEvidenceTests.swift#L225)

The scraper constructs this value from the channel card’s navigation fields and rendered profile links. It passes only an agreed handle to the catalog writer. Credentials, foreign hosts, channel tabs and encoded path separators yield no destination. The type is private to the scraper and has no serialized or stored representation. [Creator audit](../audits/functional-programming/review.md#youtube-creator-replacement-at-9bf0586)

The rendered-link regression checks equivalent profile forms, invalid routes, deduplication and order. The catalog regression checks that opaque IDs agree within the same card and the decoded handle survives the SQLite write. [Destination regression](../../tests/CatalogObservationTests.swift#L1523) · [Catalog regression](../../tests/CatalogObservationTests.swift#L1548)

## VO-CATALOG-001 · SessionDataScope

Anonymous, all logged-in accounts and one named account are distinct catalog scopes. An observation stores its session mode and optional label. The reader reconstructs the scope from those fields. A named scope compares and hashes the case-folded NFC label after trimming Unicode White_Space. An absent or blank authenticated label selects “Logged in”. A zero-width space is part of the label, including at its edges. Anonymous observations belong only to the anonymous scope. All Accounts combines authenticated series. The display spelling can differ between equal account keys.

The manual observation regression records four series on a single post and checks the picker and the count returned by each scope. Existing case-fold coverage includes Straße and STRASSE. [Regression](../../tests/unit/ManualObservationTests.swift#L229) · [Case folding](../../tests/CatalogTests.swift#L1099) · [Audit](../audits/functional-programming/review.md#catalog-process-arguments-and-manual-observation-transport-at-e831e97)

Opening a topic chooses the historical account scope from the assigned profile metadata. Its observations remain available after the credential file disappears. An operation that needs new authenticated data checks the current credential independently. [Historical scope regression](../../tests/unit/SavedTopicManagementTests.swift#L135)

The account manager uses this same key to reject a new profile whose name would merge its observations with another profile on the same platform. Another platform can use the same label. Existing duplicate profiles and their historical observations are preserved. [Profile management regression](../../tests/unit/ResearchProfileManagementTests.swift) · [Audit](../audits/functional-programming/review.md#research-profile-management-at-0dd60d2)

Dashboard stat sync records the session of the request that produced the measurement. A cookie expiring before the response arrives does not move the returned count to Anonymous. A later request can produce a separate anonymous count for the same post. [Request-to-SQLite regression](../../tests/unit/ResearchCredentialUseTests.swift#L5)

Automatic and manual batch collection check the selected profile before dispatch. If it needs sign-in, the batch records the failed account step. A separately selected Anonymous topic can still collect data. [Batch session regression](../../tests/unit/BatchRefreshAdmissionTests.swift#L118)

A scorecard row retains the source used to project its measurements. Opening the dashboard carries that source into the visit. The CSV appends the source kind and the account label in separate columns, so an account called “Anonymous” remains distinguishable from logged-out data. [Dashboard and export regressions](../../tests/unit/ScorecardDecisionTests.swift)

Saved creator and suggestion rows retain their observation scope even when that source has zero videos. Explorer offers sources for matching creator or visible suggestion rows on the selected platform. The dashboard includes visible suggestions for the topic across both platforms. The picker count continues to count videos. [Source discovery regression](../../tests/unit/CreatorRankingTests.swift#L102)

Opening a Rising Feed video projects the latest gallery library into the source of the feed visit. The gallery omits global outlier evidence until the user returns to all sources. A topic link carries the same source and platform into its dashboard visit. [Navigation checks](../../tests/unit/RisingEvidenceTests.swift)

## VO-CATALOG-002 · AutoRefreshSchedule

The batch scheduler offers Off, Daily, Every 3d and Weekly. The stored integer is the number of elapsed 24-hour intervals between successful refreshes. Equality is by the selected case. The next run is due at the deadline, regardless of locale or time zone. Off, an invalid interval or a nonfinite evaluation time prevents scheduled work. With an enabled schedule, a missing last-success date makes the next run due.

The settings buttons store the enum's raw integer. The preference reader also accepts exactly equivalent decimal strings, including scientific notation. Booleans, unsupported numbers and fractions that round to a supported number resolve to Off. The regression exercises all offered intervals and the instants immediately before, at and after each deadline. [Preference reader](../../mac/Catalog/BatchRefreshView.swift#L80) · [Regression](../../tests/unit/BatchRefreshCompletionTests.swift#L156)

## VO-CATALOG-003 · CreatorConcentration

The scorecard derives the leading creator's handle, measured views and total measured views from posts in the selected topic, source and format. Posts linked to one catalog creator ID contribute to the same total. Each input with positive views must have a known owner. An unresolved owner with positive views, or a slice with no positive views, yields no concentration. Zero and missing counts add no views to the denominator.

The value is constructed only from the scoped posts. Reordering them preserves its value. Equality includes the displayed handle and both exact counts. Ordering by share compares the ratios, so equal shares can describe different measurements. The two concentration boundaries use exact integer comparisons. Both 35% and 65% are Moderate. The scorecard renders a rounded percentage and the CSV writes a blank when the measurement is unavailable. The value is derived on each read and has no stored representation. [Ownership and equality checks](../../tests/unit/CreatorEvidenceTests.swift#L4) · [Boundary and ranking checks](../../tests/unit/CreatorEvidenceTests.swift#L46)

## VO-CATALOG-004 · EngagementMetrics

Catalog analytics represents each of views, likes, comments and shares as an optional nonnegative integer. A measured zero participates in totals and rates. A negative legacy count becomes missing for that field. Equality and hashing use the four resulting counts. Rates require positive views and the relevant engagement evidence from the same observation. The standard and weighted rates use the available engagement components and return no rate when all are missing.

The catalog decoder and account projection construct this value from an observation. The independently dated totals provide the displayed counts. An invalid dated total can fall back to a valid count in the observation. Rates continue to use the observation pair. This read-time normalization leaves the wire format and stored history intact. The regression checks invalid and zero measurements, equality, fallback and the resulting report. [Regression](../../tests/unit/DashboardCohortTests.swift#L68)

Search readers scale compact decimal counts before rounding to the nearest whole engagement, with half ties rounded up. Follower estimates use the same scale but require a whole result. Counts outside the native integer range after rounding are unavailable. The readers retain explicit zero and keep a missing measurement absent. [Search evidence checks](../../tests/unit/SearchObservationTests.swift#L23)

## VO-CATALOG-005 · ViewMomentum

The decoder and session projection derive a signed change from two nonnegative counts in observation order. The latest view measurement dates the change. A known previous time may equal that instant because separate checks can share a timestamp. A later previous time invalidates the pair. Zero previous views give a change without a percentage. Equality includes the measurement dates, previous count and derived change.

If an older payload omits the current total, its delta can establish a change only when adding it to the previous count yields a representable nonnegative count. This does not populate the missing total. Stored percentages have no authority over the pair. The dashboard ranks signed changes and the Rising Feed admits only positive changes measured by its evaluation instant. [Reconstruction and consumer checks](../../tests/unit/RisingEvidenceTests.swift)

## VO-CATALOG-006 · BreakoutRate

The detector constructs this ratio from nonnegative likes and positive views measured together. For a creator it sums each side over the same eligible posts. Equality and order compare cross products, so 5/100 and 10/200 compare equal. The detector tests inclusive median lift and the strict upper fence with exact weighted sums before converting accepted values for presentation. The ratio has no stored representation. [Boundary, generated and consumer checks](../../tests/unit/CreatorEvidenceTests.swift)

The same paired ratio now orders like rates in the two Explorers. An organic hit requires at least 30 likes per thousand views. The low engagement check requires strictly fewer than five per thousand and retains its existing view count and ad conditions. Missing pairs sort after measured zero. [Threshold and ordering checks](../../tests/unit/CatalogDecisionTests.swift#L202)

## VO-CATALOG-007 · ViewsPerFollower

The library combines nonnegative post views with a positive audience count for the same platform and handle. A missing count, placeholder owner or zero denominator supplies no ratio. Measured zero views give a real ratio of zero. The dashboard uses the selected source for estimates. Tracked account counts still take precedence.

Equality and ordering compare fractions, so 10 views per two followers ties five views per one follower. The original follower count remains available for the label. Both cross products and the inclusive fivefold threshold fit in Int128 for every pair of nonnegative native counts. Dashboard, Explorer and pipeline ordering retain their own tie rules. Badges and the deterministic outreach draft use the exact threshold. Display and the optional model prompt receive rounded numeric values. The ratio is rebuilt from catalog evidence on each read and has no stored representation. [Ranking and outreach checks](../../tests/unit/CatalogDecisionTests.swift#L156)

## VO-CATALOG-008 · ViewMedian

The median of measured whole views is a multiple of half a view. The two middle counts sum to at most twice Int.max. For odd samples the same count contributes twice. Missing and negative counts are excluded, measured zero participates and an empty sample has no median. The hook sample already has valid counts in descending order, so its constructor can read the middle pair directly.

Equality and ordering use the sum. A zero baseline has no multiplier. Hook comparisons use integer products, and scorecard CSV preserves whole and half units as decimal text. Charts, compact labels and continuous scoring receive a Double. Each calculation derives the value from the selected posts. [Scorecard and hook regressions](../../tests/unit/CatalogAnalysisTests.swift)

## VO-CATALOG-009 · BreakoutLift

A lift compares a candidate count or paired rate with the mean of the two middle peer measurements. The candidate and both peers must be nonnegative, the peers ordered and the upper peer positive. The detector repeats the middle measurement for odd peer counts. It applies its existing qualification rules before emitting a signal.

Two lifts are equal when the ratios agree, including across different metrics. Exact cross products preserve ordering when displayed multipliers coincide. A true tie still uses the consumer's secondary ordering. This value is derived in memory. Labels and the Rising Feed composite score use its numeric approximation. [Lift comparisons and consumers](../../tests/unit/CatalogAnalysisTests.swift) · [Qualification checks](../../tests/unit/CreatorEvidenceTests.swift)
