# Functional review repairs

| Findings | Repair | Verification |
| --- | --- | --- |
| FP-01, FP-02 | Supply the bundle purpose string and make local capability a prerequisite for speech recognition. | Inspect the packaged plist and exercise the unsupported recognition path. |
| FP-03 | Stage the latest editor state when the delayed effect runs. | Change the aspect between editing and staging and compare the staged revision. |
| FP-04 | Preserve identical source and destination files and copy replacement footage before installing it. | Re-export from the existing asset and exercise a failed replacement. |
| FP-05, FP-06 | Gate pruning on complete evidence and isolate each accepted database entry. | Exercise a failed continuation, a full window, and a rejected entry replay. |
| FP-07 | Derive session metrics from the matching observation history. | Check anonymous, individual-account, and combined-account results, including history beyond the chart limit. |
| FP-08 | Order current window transitions by scrape time and preserve valid earlier history. | Compare reversed arrivals and try stale pruning against a newer window. |
| FP-09 | Migrate replacement keys to include account identity. | Open a v11 database and refresh two named accounts independently. |
| FP-10, FP-12 | Respect other topics and newer per-post evidence when applying a complete window. | Compare delivery orders and retain an unrelated observation after pruning. |
| FP-13 | Retain timestamped favorite evidence across a freeze and apply eligible observations on re-entry. | Compare rank, history and metrics after late re-entry. |
| FP-14, FP-19 | Migrate checks and niche data to normalized session keys while retaining display labels. | Replay simultaneous independent checks and replace accented account labels on fresh and upgraded stores. |
| FP-11, FP-20 | Resolve one session per request and use it for credentials, enrichment, and storage. | Switch accounts between requests and check the selected frozen set and storage account. |
| FP-15, FP-17 | Bound metric carry-forward by collection time and chart history by the selected series. | Replay sparse older observations and add 120 ranks from another account. |
| FP-16 | Carry rejected-entry details and saved counts into refresh outcomes. | Exercise partial acceptance and total rejection through refresh completion. |
| FP-18, FP-21 | Validate editor inputs after each suspension and propagate preview staging failures. | Change inputs while recognition or generation is pending and inject a failed stage. |

| FP-22 | Unify equivalent account labels in ranking state during upgrade and when applying a sync. | Upgrade colliding labels and refresh with case and canonical Unicode variants. |
| FP-23 | Persist per-window removal decisions and apply them during Swift partitioning. | Prune a post shared across accounts, reload, and verify scoped visibility and later re-entry. |
| FP-24 | Give window observations an identity that includes the topic and window, while accepting retries of legacy checks. | Submit overlapping topic scrapes in both orders, replay them, and reject changed data for one identity. |

## Whole-codebase repairs

| Finding | Repair and regression check |
| --- | --- |
| FP-25 | Compute the topic-owned rows first. Delete a post and its assets only after checking the remaining references. Exercise a shared post and a post exclusive to the deleted topic in the same operation. |
| FP-26 | Track ownership per lesson and remove empty directories after deleting owned files. Verify two distinct terms with the same slug and an unrelated file in the directory. |
| FP-27 | Detect a distinct existing destination before moving the source. Preserve both versions on conflict. Compare the bytes at both paths and the stored attachment after a conflict and retry. |
| FP-28 | Reconcile canonical memberships against retained complete-window evidence, including favorite and re-entry rules. Upgrade this fixture and compare its current membership set with a fresh v14 replay of the same events. |
| FP-29 | Include rank in the conflict check for the existing snapshot. Accept an identical replay and reject a different rank for the same observation, preserving the first accepted snapshot. Exercise exact and conflicting retries. |
| FP-30 | Include matching scoped memberships when selecting topic candidates and exposing navigation terms. Run the two-topic example in both orders and verify that both dashboards show the post. |
| FP-31 | Count distinct UTC observation days in the window. Keep any legacy span estimate explicitly labeled. Check duplicate same-day scrapes, gaps and a midnight boundary. |
| FP-32 | Give both classifiers the same evidence and precedence. Use explicit memberships when available. Test pruning a full 100-post long-form window against a legacy Short, then test the reverse with a long-form video. |
| FP-33 | Use a checked conversion and return nil for out-of-range or nonfinite counts. Run the decoder over ordinary compact counts, Int’s upper boundary and the saved out-of-range value. |
| FP-34 | Persist identity resolution as a metadata update. Record measured stats with the request’s actual session and time, and avoid copying measurements between sessions. Verify unchanged observation counts after a handle-only lookup and isolated observations after stat enrichment. |
| FP-35 | Match hashtag tokens exactly and keep phrase markers separate. Use the same positive and negative examples in both languages, including #ad, #adhd and #adventure. |
| FP-36 | Carry the selected PostKey into the command. Exercise both entry points with one numeric ID present on both platforms and verify only the selected card changes. |
| FP-37 | Write the success timestamp after required work completes successfully. Check cancellation before the first term, total failure and success against the scheduler. |
| FP-38 | Reuse the dashboard’s quantile calculation with an explicit policy for known zeros. Compare the UI and export for even, odd, empty and zero-valued samples. |
| FP-39 | Use the same normalized account key for grouping, matching, and assigned-name deduplication. Check the picker and its default with both spellings and a genuinely different account. |
| FP-40 | Aggregate by the catalog creator ID across platforms, preserving intentional account links. Test both unlinked same-name accounts and linked accounts with different handles. |
| FP-41 | Import the set in one transaction, or track completed items and resume idempotently. Interrupt after one write, relaunch, and verify both topic states as well as any pre-existing SQLite edits. |
| FP-42 | Update the clip and its dependent caption and timing state together. Transcribe A, attach B, and export immediately. Verify the compiled project contains no transcription from A. |
| FP-43 | Preserve the two visible windows in the aggregate, or define an explicit combined ranking before truncation. Exercise a full Shorts window and a rank-1 long-form post in the combined view. |
| FP-44 | Preserve cookie scope and select credentials for the exact destination URL. The public suggestion request can omit authentication. Verify header selection with synthetic domain- and path-scoped cookies and inspect outgoing requests with a stub transport. |
| FP-45 | Supply a compatible, domain-scoped jar for the download operation. Test a profile created by the built-in capture flow, an externally supplied Netscape jar, and anonymous download. |
| FP-46 | Validate the scrape envelope and distinguish extraction failure from a confirmed empty result before replacing a list. Seed creators and suggestions, deliver malformed and valid-empty responses, and check which rows survive. |
| FP-47 | Serialize reads or guard publication with a revision. Test both completion orders, including a newer failed read, and assert the last valid state shown. |
| FP-48 | Propagate the existing batch report through each caller. Accept an explicit legacy integer only when it parses. Verify partial acceptance, total rejection, malformed output and a valid legacy response at the UI boundary. |
| FP-49 | Pass the selected creator account into the form and allow a platform choice when there is no account context. Inspect submitted checks for new observations from YouTube, TikTok and the unfiltered gallery. |
| FP-50 | Serialize numbers using a fixed machine-readable locale or escape every formatted field. Parse English and French exports and compare their column counts and numeric values. |
| FP-51 | Keep a display name separate from a confirmed account handle. Preserve the unresolved identity until a handle or authoritative channel mapping is available. Check both oEmbed URL formats followed by a confirmed owner. |
| FP-52 | Store or index a canonical account-to-display-label mapping and look it up by key. Repeat the timing and inspect the query plan at both history sizes, retaining the Unicode alias regressions. |
| FP-53 | Filter points by the selected membership’s full identity, or label separate account series. Check the unfiltered gallery inspector and each account dashboard against the same two-account fixture. |

## FP-54 through FP-67

| Findings | Repair and verification |
| --- | --- |
| FP-54, FP-58 | Enforce the completed-window cutoff and normalized legacy topic identity. Exercise both arrival orders, identical replays, and an accented topic. |
| FP-55, FP-56, FP-57, FP-67 | Resolve movies by platform and post, skip discovery when possible, and preserve other owners during organization. Exercise shared attachments, ambiguous IDs, custom filenames, and an unreadable unrelated directory. |
| FP-59, FP-60, FP-61, FP-63 | Track which search supplied a ranking, validate request-scoped credentials, keep watch measurements in their request context and verify empty responses. Replay synthetic HTTP responses through the scrape and refresh paths. |
| FP-62, FP-65 | Select the best active membership for combined views and keep title-only updates from displacing measured metrics. Verify named and combined projections, history and timestamps. |
| FP-64, FP-66 | Return committed counts on export failure and derive topic and creator exports from memberships as well as legacy observations. Test an unavailable destination, replay the export, and inspect both topics' files. |

## FP-68 through FP-78

| Findings | Repair and verification |
| --- | --- |
| FP-68, FP-71 | Persist completed rank assignments and reject conflicting replays and duplicate positions. Reopen the database between an older completion, a newer completion, and a conflicting retry. |
| FP-69, FP-70 | Require eligible login credentials for named observations and use dedicated Shorts results for ranking. Repeat the independent cookie and supplemental-search fixtures. |
| FP-72, FP-73 | Parse root-relative media layouts and persist explicit deletions so retained lessons cannot undo them. Repeat discovery with colliding platform IDs and organize a shared lesson before and after deletion. |
| FP-74, FP-75 | Refresh the affected topics for shared observations and give colliding topics independent export locations. Compare niche and creator files across updates, export orders and existing folders. |
| FP-76 | Preserve the count returned by each committed operation across cancellation. Exercise cancellation before saving, between windows and during reload. |
| FP-77, FP-78 | Combine eligible per-account legacy observations and date feed signals from the evidence that introduced them. Check independent removals, a newly disclosed ad and a read momentum signal after a metadata change. |

## FP-79 through FP-89

| Findings | Repair and verification |
| --- | --- |
| FP-79, FP-80 | Validate delayed completion entries and reconcile favorite sightings with intervening completed windows. Compare arrival permutations and a corrected replay. |
| FP-81 | Suppress stale lesson imports when pruning the last observation. Exercise organization and a genuine later sighting. |
| FP-82, FP-83, FP-89 | Report committed batch counts separately from export failures and refresh summaries after deletion and ad changes. Compare files with explicit regeneration. |
| FP-84, FP-87 | Derive export eligibility and visible ranking counts from the selected session rules. Check a post surviving in only one account. |
| FP-85 | Disambiguate default creator IDs while preserving established and explicitly linked accounts. Check independent exports and edits. |
| FP-86 | Normalize topic identity across storage and export paths and reconcile existing alias rankings. Test both fresh writes and a version 16 upgrade. |
| FP-88 | Decode the ordered primary results and continuations before admitting a complete window. Exercise mixed renderers and an unrelated secondary shelf. |

## FP-90 through FP-98

| Findings | Repair and verification |
| --- | --- |
| FP-90–92 | Choose consistent completion, absence and measurement evidence across topic aliases. Reconcile legacy observations in their account and window. Compare upgrades and fresh catalogs, including same-time conflicts and retries. |
| FP-93–95, FP-97 | Persist pending exports before deleting topic evidence, publish both creators’ summaries after relinking, resolve the default media folder, and return ad-override publication errors separately from the commit. Disconnect and reconnect the destination and compare generated files. |
| FP-96 | Use canonical topic keys in peer groups. Check that alternate Unicode spellings alone cannot generate an outlier. |
| FP-98 | Recover Shorts identity from its navigation endpoint and propagate undecodable primary items into completeness. Pass both outcomes through a seeded CLI sync. |

## FP-99 through FP-110

| Findings | Repair and verification |
| --- | --- |
| FP-99, FP-100, FP-105 | Preserve surviving replay digests, archive measurements from discarded completions, and queue every topic of affected posts before migration changes their history. Compare upgraded and fresh catalogs and try both replay orders. |
| FP-101, FP-102, FP-109 | Persist root-specific file cleanup, reconcile owned exports when reselecting a root, and share adjacent-root resolution with discovery. Test offline deletion, a new owner and switching between two folders. |
| FP-103, FP-104, FP-110 | Queue owner changes in their transaction, separate committed mutations from publication failures, and check metric totals before serialization. Verify UI reloads and independent exports after failure. |
| FP-106–108 | Classify before deduplication, decode navigation-bearing video lockups and preserve the exact ranked prefix at gaps. Run the synthetic pages through the actual sync payload and replay the corrected response. |

## FP-111 through FP-122

| Findings | Repair and verification |
| --- | --- |
| FP-111, FP-115, FP-116, FP-118 | Check the original window entry across creator aliases, reconcile ownership against active observations, and preserve ambiguous partial history on upgrade. Compare fresh, direct and stepped migrations and retry owner correction and deletion. |
| FP-112–114, FP-117 | Record managed media ownership, use the same discovery rules before and after deletion, and republish current topics when selecting a destination. Repeat the disconnected, switched-root, external attachment and newly claimed movie cases. |
| FP-119–120 | Decode primary video evidence and keep unordered fallback links out of ranking sync. Submit corrected fixtures at the same timestamp. |
| FP-121–122 | Use wide totals for creator rankings and widen operands before computing engagement ratios. Check decoded maximum counts, sorting and display. |

## FP-123 through FP-135

| Findings | Repair and verification |
| --- | --- |
| FP-123–126, FP-135 | Track file identity from discovery through cleanup, persist observed discoveries, retry incomplete folder scans, and share eligibility and active ownership rules. Repeat the replacement, disconnected, unreadable and archived-file cases with disposable folders. |
| FP-127–130 | Reconcile sealed ranks with surviving digest and check evidence, return the validated observation on retry, and exclude archived references during pruning. Compare fresh, direct and stepped upgrades with both replay orders and subsequent removals. |
| FP-131–134 | Classify primary navigation and playlist cards, compare exact scorecard totals and share one export key for blank topics. Run production parser, projection and folder-publication fixtures at the reported boundaries. |

## FP-136 through FP-148

| Findings | Repair and verification |
| --- | --- |
| FP-136–138, FP-141 | Keep file identities when discoveries become inactive, check them during organization, preserve legacy path-only attachments and retire implicit claims across roots. Compare file contents after replacement, upgrades, folder switches and deletion. |
| FP-142, FP-148 | Save affected posts when discovery is incomplete and save sidecar identity before unlinking the movie. Retry after deleting a post and after a sidecar failure, including replacement of the sidecar. |
| FP-139–140 | Preserve a surviving recorded digest and compare single-post checks using the original session spelling. Exercise both replay orders and an unbound ambiguity. |
| FP-143–146 | Check card type and ID, accept verified non-video results before pagination and carry duration through ranking. Verify synthetic pages and their CLI sync results. |
| FP-147 | Select the latest nonblank topic for library and session projections. Compare omitted, space and tab inputs against scorecards and exports. |

## FP-149 through FP-159

| Findings | Repair and verification |
| --- | --- |
| FP-149, FP-154–156, FP-158 | Carry deferred identities into live discovery, reconcile disconnected and overlapping roots, apply discovery eligibility to surviving owners, and resolve sidecars independently. Repeat the review’s folder and file replacement sequences. |
| FP-150–151, FP-157 | Check thumbnail durations and conflicts at reel navigation endpoints. Track automatic format evidence separately from manual edits and test corrected ranks through the scorecard. |
| FP-152–153 | Make new session digests reproducible and try original spellings on replay. Check exact and equivalent retries, including measurements from earlier catalogs. |
| FP-159 | Match the combined account scorecard against included account projections. Check both account orders and individual counts. |

## FP-160 through FP-170

| Findings | Repair and verification |
| --- | --- |
| FP-160, FP-170 | Apply one deterministic format-evidence rule to ranked and ordinary observations. Exercise order permutations, conflicting evidence and manual edits. |
| FP-161–163, FP-168 | Normalize media ownership keys, service verified attachments from overlapping roots, and resolve restored posts by file reference. Retain reconciliation for a previously used adjacent folder. Repeat the review’s replacement, deletion, and folder-switch cases. |
| FP-164 | Preserve verified topic spelling independently of the editable observation. Retry after topic deletion, including a changed measurement. |
| FP-165–167 | Resolve navigation identity and duration across video, reel and lockup cards. Exercise complete and conflicting top-100 results through the CLI. |
| FP-169 | Use session-aware term membership for combined counts and exact gallery filters. Compare both account orders, individual scopes and unrelated terms. |

## FP-171 through FP-182

| Findings | Repair and verification |
| --- | --- |
| FP-171–172 | Verify cached movies before reuse and preserve the acquired location of observed attachments. Repeat cache replacement and directory-alias changes through organization and deletion. |
| FP-173, FP-176 | Require a consecutive rank prefix for pruning and retain the original ranking topic for replay. Exercise a corrected same-time ranking and a Unicode replay after deletion. |
| FP-174–175 | Reconcile sidecar-only work across overlapping folders and transfer verified ownership to restored attachments. Check eventual cleanup after both retry sequences. |
| FP-177–178 | Record explicit Shorts URL evidence and resolve historical pruning as of the scrape time. Compare both correction orders, manual overrides and exported cohorts. |
| FP-179–180, FP-182 | Normalize duration text and reconcile card and player evidence before finalizing a ranked window. Check the 100th reel for padded durations, watch-only evidence and duplicate card orders. |
| FP-181 | Use the same topic equality for gallery choices and membership. Check distinct German terms and equivalent Unicode spellings. |

## FP-183 through FP-195

| Findings | Repair and verification |
| --- | --- |
| FP-183–185, FP-191–192 | Reconcile duplicate and player evidence before assigning final ranks, parse the player assignment and reject mismatched enrichment. Check reversed cards, chained statements, conflicts and a favorite promoted to rank 50. |
| FP-186–188, FP-194 | Use historical handle evidence, reconstruct formats before normalizing legacy paths and validate complete inputs before writing. Compare both observation orders, check scopes, aliases and corrected retries. |
| FP-189, FP-193 | Persist staged download evidence across rollback and transfer file ownership to live references. Retry an interrupted publication and delete a movie reused by a different post. |
| FP-190, FP-195 | Use a neutral download URL for catalog posts and normalized topic keys for ads. Check classification after downloading an inferred Short and filtering distinct German topics. |

## FP-196 through FP-207

| Findings | Repair and verification |
| --- | --- |
| FP-196–198 | Check movie identity before disk import and preview. Journal organizer publication and verify source and destination on retry. Exercise the interrupted copy, original movie and replacement controls. |
| FP-199–200, FP-206 | Validate format against the ranking window and reconcile historical observations against completed rankings at the applicable time. Compare reversed deliveries, favorite drops, and exports. |
| FP-201–205 | Parse assignments across whitespace, bind views to the primary player, merge duplicate counts, and use enriched ranks to drive pagination. Check frozen favorites without recording fresh metrics. |
| FP-207 | Derive ad choices and filtering from the active memberships in each projected session. Compare the two topic orders and account scopes. |

## FP-208 through FP-216

| Findings | Repair and verification |
| --- | --- |
| FP-208, FP-211–212 | Preserve recoverable observations when a legacy YouTube classification causes pruning. Reconcile new evidence across affected topics and keep identical replay idempotent. Compare both delivery orders and the next rank after favoriting. |
| FP-209–210, FP-213–214 | Verify frozen reel duration, parse assignments in script context, scope player metadata and stabilize duplicate selection. Exercise the scraper and replay its generated CLI payloads. |
| FP-215–216 | Journal cleanup for abandoned organizer copies and record external attachment identities separately from cleanup claims. Compare original and replacement footage. |

## FP-231 through FP-235

| ID | Proposed fix | Verification |
| --- | --- | --- |
| FP-231 | Use checked whole-second conversion at the catalog boundary. Omit invalid publication dates and reject an invalid observation time before writing. | Feed an extreme relative date through both payload builders. Check ordinary fractional seconds, future dates and invalid clocks. |
| FP-232 | Decode a nonnegative integer from a whole JSON value. Apply the same decoder to player and action counts. | Compare numeric and text integers, Boolean values and fractions. Check the accessibility fallback. |
| FP-233 | Prefer a title from the primary player and share active HTML element traversal for document titles and metadata. | Place conflicting titles inside inert elements and compare the result to the clean page. Check both player and page fallbacks. |
| FP-234 | Tokenize complete script attributes before deciding whether inline JavaScript is eligible. | Place attribute-like text in a quoted value, then try real bare and valued src attributes. |
| FP-235 | Check root and nested player IDs before publishing legacy metadata. | Test mismatches in either position, a matching root alone and the legacy idless control. |

For FP-235, continue scanning player assignments until one matches the requested video. Preserve the existing outcome for a solitary legacy or foreign player. Compare both assignment orders within a script and across script elements.

## FP-236 through FP-241

| Finding | Repair | Regression check |
| --- | --- | --- |
| FP-236 | Enforce the CLI's maximum observation second before creating either payload. | Submit the maximum through both writers and reject its successor before the runner is invoked. |
| FP-237 | Enrich candidates with unresolved format in either window, including format evidence for frozen favorites. | Move the same Shorts title from card to player and compare ordered IDs and pruning flags. |
| FP-238 | Combine compatible fields from all players for the requested ID. Stop the ranked prefix when durations disagree about the Shorts limit. | Reverse split player assignments and verify measurements, ranked IDs and the outgoing completeness and prune flags. |
| FP-239 | Track foreign player identities across the page before using the document title. | Reverse an unidentified and a foreign player. Check both against a genuine title-only page. |
| FP-240 | Read the primary action counts belonging to the requested video across action blocks. | Reverse foreign and matching actions. Exercise foreign-only and unidentified legacy actions. |
| FP-241 | Decode standalone JSON separately and restrict HTML title extraction to document metadata. | Exercise markup in JSON strings, SVG and body titles, a real head, a legacy leading meta tag and a player title. |

## FP-242 through FP-249

| Finding | Change and regression check |
| --- | --- |
| FP-242 | Bind fallback titles to the watch document. Compare all 100 ranks after adding a foreign primary video. |
| FP-243 | Parse discovery metadata within each video card. Import adjoining cards in both orders and verify both creators. |
| FP-244 | Canonicalize equivalent watch titles before selection. Compare serialized captions from reversed player assignments. |
| FP-245 | Share the format conflict decision between discovery and ranking. Check retained views and persisted confidence. |
| FP-246 | Give the ranked writer stable observation inputs. Replay a sparse check before and after a newer measurement. |
| FP-247 | Encode observed empty tags separately from omitted tags. Check ad classification after a caption edit and after a sparse refresh. |
| FP-248 | Derive daily traffic from the last measured snapshot per video and day. Check repeated measurements, multiple days and publish-month mode. |
| FP-249 | Include measured zeros in peer cohorts. Exercise a zero, an absent count and a zero peer median. |

## FP-250 through FP-264

Exercise each reported input through the existing scraper and catalog harness. For FP-250–253, bind ranked and detail evidence to its result list, format and identity before authorizing a complete window. For FP-254–257, verify the writer transition, per-field observation times, sparse imports and persistent ownership against SQLite. For FP-258–264, compare reordered title links and adjacent cards, validate destinations and whole count tokens, and distinguish missing, invalid and zero counts.

## FP-265 through FP-274

Check rank provenance and creator agreement before writing a TikTok window. Verify historical digest compatibility in both retry orders. Use each metric’s observation time for cohorts and feed signals. Bind HTML and Markdown measurements to card metadata, combine complementary detail evidence, prefer observed reel captions and round-trip calendar dates. Exercise each reported counterexample through its production entry point.

## FP-275 through FP-288

| Finding | Repair and verification |
| --- | --- |
| FP-275 | Check status at the owning search envelopes. Reject a failed ranking and accept the successful retry. |
| FP-276 | Read active JSON scripts with parsed attributes. Add an inert scoped list to a populated window and replay the live list. |
| FP-277 | Reconcile card and matching player attribution. Import conflicting owners followed by a verified owner. |
| FP-278 | Retain the first rank and reconcile fields across duplicate rows. Reverse disputed and complementary rows through sync. |
| FP-279 | Combine same-card destination evidence. Reverse watch and Shorts links and replay. |
| FP-280 | Normalize caption and hashtag spellings before agreement. Replay reversed canonically equivalent details. |
| FP-281 | Carry observed empty hashtags through both TikTok refresh paths. Replace an ad caption and perform a counts-only refresh. |
| FP-282 | Apply count precedence per field. Check overlapping and complementary versioned metrics in ranking and detail. |
| FP-283 | Read active card attributes and text. Vary quoting and insert inert metadata. |
| FP-284 | Admit measured zero for video counts. Compare zero and missing rendered counts. |
| FP-285 | Parse metrics in Markdown metadata following the link. Check title counts, plain counts and missing metadata. |
| FP-286 | Preserve dated view measurements for the chart. Cross the 60-check boundary with likes-only observations. |
| FP-287 | Use independent latest counts for creator totals. Verify total and best views after a sparse refresh. |
| FP-288 | Compute creator rates over paired posts. Compare disjoint inputs with a genuinely measured high rate. |

## Repairs for the review of 8e769eb

| Finding | Repair and verification |
| --- | --- |
| FP-327 | Route an empty legacy marketing format to style and provide an explicit platform override. Exercise both clears through the CLI. |
| FP-328 | Route imported YouTube styles separately and repair affected schema 32 rows. Compare both arrival orders and existing catalogs. |
| FP-329 | Apply explicit tag edits to the recovery copy in the same transaction. Clear a reacquired post, deliver its historical correction and verify untouched fields also survive. |
| FP-330 | Check a saved topic’s eligibility inside the import transaction and invalidate older local refreshes across deletion. Gate the response across Delete. |
| FP-331 | Resolve the batch post from the live store after downloading. Verify analysis receives the attached movie on the first run. |
| FP-332 | Resolve the inspector selection within its dashboard session and dismiss missing posts. Verify Anonymous and authenticated observations after reload. |
| FP-333 | Merge acknowledgement against the submitted fields. Exercise clearing the brand again during the save. |
| FP-334 | Require a regular attachment before staging. Replace it with a directory and compare the published files after rejection. |
| FP-335 | Use the volume’s case semantics when discovering project folders. Test case-only renames with an ownership collision. |
| FP-336 | Keep rendered output associated with the export that produced it. Preserve ambiguous originals and exclude obsolete renders from the next standalone folder. Exercise detachment, replacement and repeated export. |
| FP-337 | Reject lesson retries when the post, analysis or owned target is missing. Delete a post between selection and retry and check batch totals. |
| FP-338 | Carry YouTube classification independently of creative style into brief references. Check the two creators cited in a mixed brief. |

## Repairs for the review of e31e10a

| Finding | Repair and verification |
| --- | --- |
| FP-339 | Derive visible snippets from the current library and filters when the drawer is open. Change the caption on the same post and check displayed text, search and ordering. |
| FP-340 | Save raw recognized words with the attached source. On legacy drafts recover recognizable speech entries only for the matching source. Round-trip real timings through preferences, extend the duration, and exercise synthetic, mismatched and detached legacy drafts. |
| FP-341 | Intersect recognized word intervals with the composition. Check words ending just before, at and after its boundary, including a word starting at the endpoint. An entirely excluded transcript should produce an empty rail and an absent transcript should still produce estimated timings. |
| FP-342 | Carry the reveal URL on the successful operation that produced it. Check the sequence from exported folder to ordinary success and rendered file. |
| FP-343 | Preserve acknowledged successes and partial writes while stopping future work. Cancel immediately after a fallback import or follower write and assert summary units, no subsequent step and no schedule advancement. |
| FP-344 | Carry the acknowledged count through a reload failure in each store path and consume it in the batch runner. Fail a library read after the simulated write and check cancellation and ordinary error outcomes. |
| FP-345 | Give each quiet refresh ownership of its late effects and cleanup. Suspend two real health-triggered scrapes, return the obsolete response first and verify CLI writes, the active indicator and refresh completion. |
| FP-346 | Serialize process launch with cancellation and recheck cancellation at publication. Run a controllable renderer and exercise cancellation before launch, during execution and while the export directory is locked. Inspect the resulting files. |
| FP-347 | Decode both CLI counts with the same bounded acknowledgement check used for legacy record-checks output. Exercise zero, the submitted count, invalid text, negative and excessive responses on each real client method. |
| FP-348 | Preserve a measured zero through HTTP parsing, save and library lookup. Refresh both platforms to zero, compare with absent data, and ensure zero overrides an older estimate without producing a ratio. |
| FP-349 | Select count text with subscriber semantics from YouTube channel cards. Validate known follower units in the library fallback for older rows. Compare a mixed card, video-only card, and a legacy subscriber label supplied under videoCountText. |

## Dashboard repairs for the review of b06a745

| Finding | Repair and verification |
| --- | --- |
| FP-350 | Select one strongest signal for badge and rank. Exercise stronger post, stronger creator and equal lifts. |
| FP-351 | Select reach highlights only from measured format medians. Exercise an empty format, a measured zero and a positive winner. |
| FP-352 | Build sorted rows once per body evaluation and pass that value to the header, highlights, table and CSV action. Verify the binding and export paths and compile the app. |
| FP-353 | Share the published-age calculation with niche sorting and retain valid zero fallback rates. Compare missing, zero, positive, future and observation-only inputs using a fixed date. |
| FP-354 | Rank known daily rates first, with total views breaking ties. Capture time once per ranking and use the same calculation for displayed ad velocity. Test ranking order across mixed evidence. |
| FP-355 | Order signed deltas explicitly with missing last. Count all measured deltas in the sort note. Check positive, zero, negative, missing and equal deltas. |
| FP-356 | Describe the detector minimum and absence of a qualifying breakout separately. Compare the copy with actual detector outcomes for three posts, four with a breakout and a larger uniform cohort. |
| FP-357 | Accept zero views over a positive audience. Check zero, positive and absent views with positive, absent and zero follower counts. |
| FP-358 | Use the supplied viewing instant as the inclusive upper bound of bounded recency. Render an unavailable age for a future publication. Test immediately before, at and after both lookback endpoints, with missing dates and All Time. |

## Research export repairs for the review of 7dfab1d

| ID | Repair and verification |
| --- | --- |
| FP-359 | Report write errors at the save boundary and preserve silent cancellation and successful filename feedback. Exercise the production write with a temporary file, cancellation and a directory destination. |
| FP-360 | Format channel medians as ungrouped POSIX decimals retaining the half view. Check fractional, whole, zero and absent medians in exported columns. |
| FP-361 | Represent an unmeasured ad share as absent. Carry that value into the CSV, scorecard table and ordering while preserving score calculation. Exercise empty, organic and sponsored cohorts. |
| FP-362 | Encode external Markdown text for its inline context and fold physical line breaks. Check the headings, table column boundaries, quote records and trigger text of both reports with punctuation and multiline input. |
| FP-363 | Derive the total ignored count from the raw and processed populations. Verify a mixture of all three rejection reasons and an accepted comment through analysis and export. |
| FP-364 | Apply term-owned keywords by the selected research topic or each video’s recorded terms in an all-topic analysis. Verify cross-topic exclusion, multi-topic inclusion, and built-in matching. |
| FP-365 | Share catalog term identity, picker choices and selection across the Hook Bank and discovered-copy entry points. Check a retained membership, normalized spelling and nearby distinct terms through research outputs. |
| FP-366 | Capture one clock and one video cohort for a dashboard export. Derive the ranking, outliers, hashtags and quote sources from it. Exercise the report at the inclusive recency endpoint and immediately after it. |
| FP-367 | Compute a single opportunity report per body evaluation and pass it to the tab count, detail controls and export actions. Inspect those consumers, verify filtered and full-topic report behavior, and compile the app. |

## Traffic chart repairs for the review of c02cb2e

| ID | Repair and verification |
| --- | --- |
| FP-368 | Supply one evaluation instant to the shared velocity calculation. Check a stale cached rate, a future publication and observation-only rates including zero. |
| FP-369 | Use nonnegative counts for all traffic projections and show split totals only for measured series. Exercise negative, missing, zero and positive counts through summaries, points and trends. |
| FP-370 | Rank measured posts only when matching formats and use post identity to break equal-view ties. Reverse a cutoff fixture and check its selected IDs and totals. |
| FP-371 | Merge the dated view total with snapshots before selecting the latest measurement per video and day. Exercise missing history, partial history, overlap and a downward correction. Retain the undated legacy fallback at the post check time. |
| FP-372 | Supply the display calendar and time zone, use its day and month intervals and require each interval to contain its observation. Test a midnight boundary, an older Japanese era and dates outside Foundation’s supported intervals. |
| FP-373 | Share one sample across the legend and selected chart and keep breakout detection in Distribution. Inspect evaluation sites, verify distribution classifications and compile the app. |
| FP-374 | Describe series and breakout marks using the chart’s labels and symbols. Verify the help text against the chart bindings. |

## Hook pattern repairs for the review of d3dc434

| ID | Repair and verification |
| --- | --- |
| FP-375 | Compute optional medians from nonnegative counts. Include zero on the chart and assign a top example only when measured. Compare mixed, zero, negative and missing counts with positive and zero baselines. |
| FP-376 | Order equal views by platform and post ID, and break equal bucket ranks by pattern. Reverse a sample larger than both limits and compare membership, examples and ordering. |
| FP-377 | Match the established keywords as words or phrases, including common inflections and contractions. Fall back to a nonblank deconstruction hint. Test common false positives, legitimate matches and precedence. |
| FP-378 | Identify model inputs with platform-qualified keys and accept only unambiguous valid assignments for submitted entries. Exercise unexpected IDs, duplicates, invalid labels and partial results. |
| FP-379 | Use the model only for classification and derive the performance sentence from the displayed bucket measurements. Test partial coverage, measured counts, ties and the denominator used for a comparison. |
| FP-380 | Give model work an owner tied to its exact classification input and a cancellable view lifetime. Report an unsuccessful attempt and allow retry. Exercise replacement, late completion and cancellation. |
| FP-381 | Build one ranked sample, group it once per render and use those groups for the chart, takeaway and examples. Inspect the view bindings and compile the app. |

## Rising Feed repairs for the review of 6ce852f

| ID | Repair and verification |
| --- | --- |
| FP-382 | Construct one source-specific feed snapshot for the badge, filters, KPI counts and rows. Make the source and evaluation time required inputs. Check mixed-source measurements and filter counts through the shared snapshot. |
| FP-383 | Store a monotonic read cutoff per source, using the existing global cutoff as a baseline for existing users. Test separate anonymous, aggregate and named sources, equivalent account spellings, restart and clock rollback. |
| FP-384 | Apply the existing seven-day recency predicate to the disclosure time. Test both inclusive endpoints, adjacent seconds and the read boundary. |
| FP-385 | Preserve the three ranking criteria and use platform-qualified post identity as the final tie breaker. Reverse a tied cohort larger than the visible limit. |
| FP-386 | Use the same valid paired observation for the rate and tooltip, retaining measured zero. Check disjoint and partially populated observations, including invalid negative counts. |
| FP-387 | Group by platform and normalized optional topic. Test a literal “uncategorized” topic, missing and whitespace-only topics and platform isolation. |
| FP-388 | Require a representable nonnegative elapsed day count and nonnegative measured endpoints for a scoped delta. Exercise extreme, reversed and ordinary inputs through scoped projection. |
| FP-389 | Check the evidence time for each measurement before cohort detection and for each momentum signal before admission. Verify partial observations on either side of the viewing time and the minimum peer count. |
| FP-390 | Re-evaluate the shared snapshot on a minute schedule while the workspace is displayed. Advance the evaluation clock through disclosure and expiry and verify the SwiftUI schedule and app build. |
| FP-391 | Describe the distinct prerequisites in the empty state and label positive deltas as view growth. Check the text against a one-observation ad, two-reading gain and four-post breakout. |

## Command palette repairs for the review of 2752b6b

| ID | Repair and verification |
| --- | --- |
| FP-392 | Use typed destination identity for rows, selection, scrolling and submission. Retain a selected action across reordering and fall back to the first available action on removal or query edits. Check empty input, replacement and keyboard wrapping. |
| FP-393 | Give exact title and handle matches precedence over substring and detail matches before applying the result limit. Check a late exact creator behind sixteen topic-detail matches. |
| FP-394 | Reserve the final result slot for discovery on a nonblank query. Check the limit, preserved query spelling and the blank-query case. |
| FP-395 | Include all linked handles in creator matching, supporting bare and @-prefixed searches. Verify a secondary account whose handle differs from the display name, plus an untracked control. |
| FP-396 | Build the searchable actions and their counts at the sheet input boundary. Reuse that value for query and selection changes. Count measurement calls across repeated queries and verify a rebuilt catalog sees updated counts. |
| FP-397 | Normalize hashtag text during shared term matching. Compare a mixed-case tag-only post and a distinct negative control through the count and dashboard predicate. |
| FP-398 | Describe absent linked accounts explicitly. Check the summary and ensure a platform search still returns creators with actual accounts on that platform. |

## Creator pipeline repairs for the review of dccbac1

| ID | Repair and verification |
| --- | --- |
| FP-399 | Match account handles with or without @. Derive stage-button counts from search matches before applying the selected stage, preserve pipeline-wide KPI totals, and distinguish an empty search from an empty pipeline. Test names, secondary handles, notes, stages and untracked creators. |
| FP-400 | Build the visible rows from a single grouping of videos by creator. Compute the ratio and count once per visible creator and sort by ratio, display name and creator ID. Reverse tied inputs and assert measured zero, absent ratios and row counts. |
| FP-401 | Use the most recent parseable niche estimate for each account. Treat conflicting estimates at the same latest instant as unknown until a later measurement resolves them. Preserve priority for a measured linked-account count. Check both input orders and an authoritative zero. |
| FP-402 | Group the creator's posts by platform and handle before computing each account's counts and medians. Test two accounts on one platform, a shared handle across platforms and missing measurements. |
| FP-403 | Bind stage to the loaded creator. Keep unsaved notes local to that creator and dispatch stage-only and notes-only writes independently. Verify field preservation and explicit clearing at SQLite and the editor's response to reloads. |
| FP-404 | At both contact entry points request an atomic note default, applied by SQLite only when the stored note is empty. Test an intervening edit and retry. |
| FP-405 | Require a nonblank message and a successful clipboard write before invoking the contact action. Keep a failed copy visible for retry. Exercise empty, rejected and successful copies using injected effects. |

## Outreach drafting repairs for the review of aa98e06

| ID | Repair and verification |
| --- | --- |
| FP-406 | Select one of the creator's measured posts in a single pass. Prefer most views and then ascending platform and post ID. Exercise permutations, missing views, a measured zero and a foreign post. |
| FP-407 | Use the selected post's account, title, ratio and first nonblank manual or analyzed hook. Compare two accounts with different view and ratio winners and check both hook sources. |
| FP-408 | Address the creator by display name when a usable handle is absent. Mention a title only when it exists and use a neutral invitation without a measured post. Inspect all three tones, a placeholder handle and an untitled post. |
| FP-409 | Encode only known model facts, keeping measured zero, and share the normalized product with the template. Inspect the serialized request without calling the model. |
| FP-410 | Retain an evidence snapshot for the editor. Update an untouched template immediately. Preserve edited or refined wording when settings change, and require the user to apply the new settings or keep the current ones before copying or refining. Exercise no-op, change, apply and revert sequences. |
| FP-411 | Validate both returned strings before updating the draft. Exercise blank subject, blank message and valid generated copy, preserving identity and evidence. |
| FP-412 | Bind refinement to the sheet's task lifetime and captured input. Invalidate it on copy and editor changes. Verify cancellation, superseded input and successful publication through a controlled generator. |

## Catalog metric display repairs for the review of 0a03d8c

| ID | Repair and verification |
| --- | --- |
| FP-413 | Select compact units by magnitude and return the missing-value glyph for nonfinite inputs. Test signed threshold pairs, small fractional rounding, integer limits and nonfinite values. |
| FP-414 | Build one chronological series per card evaluation, keeping the last valid view count at each timestamp as ordered by the source. Check repeated timestamps, missing fields and reversed distinct timestamps through the chart's input. |
| FP-415 | Admit nonnegative view samples before subtracting endpoints. Verify decreasing counts, measured zero and both integer extremes. |
| FP-416 | Count distinct measured instants, show the measurement's own date for a single point and describe an empty history explicitly. Verify a likes-only latest check, an empty history and a legacy payload with a measured current row. |
| FP-417 | Construct batch gains only from measured, nonnegative endpoints with a positive increase. Make relative gain optional at zero. Check real report text for zero and positive baselines and exercise invalid, unchanged and decreasing counts. |
| FP-418 | Sort equal gains by platform and post ID before taking the visible prefix. Compare the first five rows across reversed inputs, including posts with the same ID on different platforms. |

## Session projection repairs for the review of 0012971

| ID | Repair and verification |
| --- | --- |
| FP-419 | Keep the latest row's paired counts and timestamp in the legacy fallback. Clear unattributable history and dated totals. Compare anonymous and named projections, including measured zero. |
| FP-420 | Discover named series directly, prefer an explicit matching series, and filter ancillary history even for otherwise single-source videos. Check absent session indexes, aggregate and individual series, repeated projection and foreign rank/removal evidence. |
| FP-421 | Compute counts from displayable projections using the screen predicate and apply the same options to default selection. Test a post that matches different topics and ad status by source, and filter the explorer candidates by platform. |
| FP-422 | Resolve defaults against the available choices and reconcile a disappearing choice while keeping a valid manual selection. Exercise absent assigned profiles and a change of available sources. |
| FP-423 | Supply Own DB consumers with a library projected for the selected source, keeping a full library for source discovery and live catalog lookups. Verify rank, history, inspector counts, disappearance on reload, follower evidence and refresh candidates. |
| FP-424 | Invalidate analysis and local selection/filter state when the source or window changes. Test cancellation with a suspended generator followed by a fresh analysis. |
| FP-425 | Preserve stored ranks through the Own DB response and retain per-platform numbering for external search. Send non-contiguous ranks through both paths. |

## Rank history repairs for 0efba1a

| ID | Repair and verification |
| --- | --- |
| FP-426 | Resolve an explicitly requested term and window exactly. For older payloads select a matching observation series when its summary is absent. Exercise a foreign membership, two accounts, chronological order, a missing series and the general catalog inspector. |
| FP-427 | Show frozen status only for a dropped favorite and describe absence of retained measurements independently. Compare active and dropped memberships with and without points. |
| FP-428 | Keep snapshots with a supported observation time and tracked rank. Use structured series and timestamp identity, resolve repeated observations at one instant for the chart, and reuse the selected points. Exercise fractions, duplicates, both timestamp limits, extreme times, invalid ranks, and fallback days. |
| FP-429 | Retain only rank changes possible between two tracked positions. Check both directions, zero, absence, and integer extremes through decoded memberships. |

For FP-429, validate each optional summary position against 1 through 100 and keep the rest of a partial membership when a field falls outside that interval.

## Catalog result ranking repairs for 0207f75

| ID | Repair and verification |
| --- | --- |
| FP-430 | Keep the local rank optional through result construction, labels and model encoding. Reject missing or out-of-window positions before sync. Check a dropped favorite, an unranked legacy row, a measured rank and the sync effect boundary. |
| FP-431 | Render the external response's position. Use local movement and dropout badges only on local results. Test a saved external result with a different local membership. |
| FP-432 | Break ties by platform and post ID after existing sort keys, before truncation. Compare forward and reversed inputs across a 50-row cutoff and dashboard sorts. |
| FP-433 | Carry the selected partition's window on its returned values. Use it for rows, sorting, inspection and brief references. Check conflicting metadata and a combined YouTube partition. |
| FP-434 | Build brief candidates separately for each requested platform window using the dashboard's eligibility rules. Keep the menu counts and generation in agreement. Check a foreign platform, filtered and hidden results, and both YouTube formats. |
| FP-435 | Encode the platform with each model example, use the catalog ad classification in the instructions and describe the actual evidence in the fallback. Resolve equal creator counts deterministically. Verify the model input and fallback with a YouTube sample without invoking the model. |

For FP-435, retain the catalog's confirmed ad evidence beside the selected window through result construction and updates. Preserve the topic fallback for display. Verify that media-path evidence selects the sponsored sample, an explicit organic override still takes precedence, and a missing caption stays empty in the model input.

## Niche result update repairs for 79ff42e

| ID | Repair and verification |
| --- | --- |
| FP-436 | Compare the query, ordered result evidence, indexed count and content filter for the analysis shown. Ignore a response's incidental fetch timestamp. Exercise a suspended analysis, changed evidence on the same ID, a filter switch and an equivalent reload. |
| FP-437 | Use selected visible rows for controls, briefs and the import effect. Acknowledge only imported IDs. Check a hidden selection, result ordering and a new selection made during import. |
| FP-438 | On query change consider eligible ranking windows in the preferred source for each platform. Retain the current window when possible. Check Shorts-only, both-platform, and empty results. |
| FP-439 | Derive outliers once for a result-list evaluation and share them across filtering, sorting and row signals. Check cohort-wide evaluation count and membership with a restrictive filter. |
| FP-440 | Derive the title from the source and its effective favorites filter. Test both sources with the stored favorites toggle on and off. |

## Explorer operation repairs for 066bf12

| ID | Repair and verification |
| --- | --- |
| FP-441 | Check cancellation before invoking queued work and before applying fetched window evidence. Cancel on the same actor turn and assert zero dependency calls. |
| FP-442 | Represent tracking as busy and keep independent feedback separate from the active operation. Suspend the write, deliver a secondary error and verify another ordinary operation is rejected until completion. |
| FP-443 | Consume a related-query intent after the query reset and local window choice. Preserve immediate navigation for the current query. Check a matching, replaced and repeated intent. |
| FP-444 | Classify the acknowledged count and warnings together. Clear continuously selected submitted rows only when the whole batch is acknowledged. Check partial, zero, complete-with-warning and success cases. |
| FP-445 | Carry acknowledged metadata writes and warnings into the existing multi-step summary. Use a neutral summary prefix. Test a metadata-only success with failed windows, an empty result, a rejected write and a complete success. |
| FP-446 | Pass the observed caption to both persistence paths and keep the shortened title for display. Verify long multiline text and classification through reloaded records. |

For FP-445, preserve metadata acknowledgements across a failed reload. For FP-447, report the acknowledged video and follower counts with the failing stage, including owner-only writes. Exercise a committed measurement with an injected reload failure. Preserve the dashboard's existing use of localized errors.

For FP-448, keep connection edits in a sheet-owned draft. Publish settings after a successful key write, report clear and save failures in the sheet, and create the replacement credential with private permissions before publishing it. Test failure ordering with isolated preferences, plus replacement, permissions, repeated clear and a failed clear in a temporary directory.

## Firecrawl connection resolution at eaf7c82

| ID | Repair and verification |
| --- | --- |
| FP-449 | Compare the editor's initial settings with submitted values. Keep environment-controlled URLs read-only and preserve implicit backend defaults. Exercise a saved URL shadowed by the environment, an inferred backend, and a deliberately edited preference. |
| FP-450 | Compare credentials against the opening draft and reset the baseline after a successful Clear. Verify an untouched key causes zero writes, a rotation survives an unrelated save, explicit changes still write, and a failed write leaves preferences intact. |
| FP-451 | Parse the service base once per request using shared HTTP URL validation. Validate edited URLs before writes, retain the blank-field default and path prefixes, and report offline for non-HTTP responses. Check invalid and valid inputs at the editor, health and scrape boundaries using recording loaders. |
| FP-452 | Resolve the local service token consistently when constructing both local POSTs. Verify trimmed and absent tokens, distinct cloud authorization and independent target cookies with captured requests. |
| FP-453 | Connect changed effective URLs to the catalog store's existing replaceable health task. Verify a suspended replacement initially has unknown health and ultimately publishes the new server's result. |
| FP-454 | Classify action rejection before issuing a fallback and check cancellation before sending either request. Verify an unsupported-action response falls back once, ordinary service errors preserve their status and cancellation admits no second request. |

Run the catalog regressions, playlist probe, Rust integration suite, macOS app build and strict signature check.

## Alexandria search responses at a0c877d

| ID | Repair and verification |
| --- | --- |
| FP-455 | Reject explicit failures at the service, Alexandria item and nested provider levels. Keep terms errors actionable. Exercise HTTP and provider errors alongside plausible results and check the reported reason. |
| FP-456 | Require an actual results list. Skip unusable rows within a mixed list, retain the first valid post per ID, and reject wholly unusable nonempty lists. Exercise the three supported wrappers and explicit empty arrays. |
| FP-457 | Validate each ID alias before choosing it. Exclude JSON booleans and preserve digit strings and numeric IDs. Test a Boolean next to the real post 1, a malformed preferred field and leading zeroes. |
| FP-458 | Sample the observation clock once for the response and use it to validate publication evidence. Test seconds, milliseconds, ISO text, invalid numbers, future dates and fallback fields. |
| FP-459 | Only derive identity and authorship from a compatible TikTok permalink. Honor a usable alternative link or construct the canonical post link when the provider's link conflicts. Test explicit ID conflicts, URL-only identity and share URLs. |
| FP-460 | Use TikTok for Alexandria results and controls. Keep the local platform binding and selected catalog window available on return. Check the platform decision across both source modes and both local platforms, then build the app to check view wiring. |

Run the registered catalog regressions and build the macOS app.

For FP-461, resolve the total from the selected result wrapper, then its enclosing provider wrappers. Verify a direct count, conflicting inner and outer counts, an enclosing-only count and an absent count.

For FP-462, skip empty text aliases during post conversion and use the first usable creator across the post, author, profile and matching permalink. Preserve a nonblank caption verbatim. Test a multiline paid disclosure, empty preferred fields, and normal precedence when both representations are usable.

## Organic hashtag evidence and related searches at d55bf16

| ID | Repair and verification |
| --- | --- |
| FP-463 | Normalize each structured entry before testing whether a fallback is needed. Use a valid name or title from objects and retain valid strings in the same list. Exercise mixed, all-invalid and valid structured inputs through the search client. |
| FP-464 | Share one organic tag counter between the explorer and dashboard. Canonicalize case and leading hash markers before grouping. Exclude the exact tagged query and preserve compact multiword query matching. Use canonical tags in the explorer's row buttons, filters and synthesis sample. Compare both count paths, one-vote-per-post evidence, ordering and selection with legacy spellings. |
| FP-465 | Run structured ad markers through the same normalization used for the count. Verify ad-only topics are excluded and the established manual organic override takes precedence. |
| FP-466 | Check generated search phrases against organic evidence supplied to the model. Accept an exact organic tag or words drawn from one supplied organic post. Exclude the current query, generic and disclosure suggestions and repeated phrases. Keep the first five eligible phrases or the deterministic fallback. Verify mixed, sponsored-only, empty and hashtag-only evidence without invoking an on-device model. |
| FP-467 | Make selecting an organic aggregate set the content scope to Organic. Check the transition from All and Sponsored, deselection and a shared tag on a sponsored result. |
| FP-468 | Normalize structured Short markers for window selection. Compare legacy and current spellings, TikTok and explicit long-form controls. |

Run the Swift catalog tests and build the macOS app.

For FP-469, normalize valid tag fields within each local TikTok observation, retain the existing agreement check and merge accepted structured tags with caption tags. Test mixed entries, all-invalid siblings, explicit empty evidence and conflicting valid sets through the local parser.

For FP-470, reuse the CLI's existing hashtag normalization for stored disclosure and window marker comparisons, including archived tag evidence and export membership. Seed a temporary catalog with noncanonical spellings, then read the disclosure time, complete each YouTube window and inspect membership through the CLI. Preserve the encoding of new writes and retry digests.

Extend the FP-464 counting repair to the CLI export using distinct validated tags per post. Inspect the exported counts for a legacy post carrying two variants of a single tag.

## Niche analysis refresh at 2535f6e

| ID | Repair and verification |
| --- | --- |
| FP-471 | Use ordered post identities and analysis evidence for input equality. Reuse the model and fallback evidence where practical. Exercise a thumbnail-only catalog reload in the ready and pending states, and check that changed evidence invalidates both. |
| FP-472 | Populate synthesis counts and rate from the same EngagementMetrics value. Exercise catalog rows with sparse observations and direct search results. |
| FP-473 | Defer replacement of current insights until search success supplies the replacement response. Exercise a failed same-query refresh, changed evidence and an explicit query reset. |

Run the Swift catalog suite, build the macOS app and verify its signature.

For FP-474, use the display handle in analysis evidence. Exercise a casing-only catalog correction, verify that it invalidates ready insights and confirm that the corrected spelling reaches the model payload.

## Explorer creative briefs at f21fdb1

| ID | Repair and verification |
| --- | --- |
| FP-475 | Extract the prompt encoder from the model call. Inspect the serialized references for missing, zero and positive engagement counts. |
| FP-476 | For mixed briefs, reserve a place for a missing YouTube window when truncating the model sample. Test either window appearing late, input order, the eight-item limit and the full reference list in Markdown. |
| FP-477 | Give Explorer and dashboard references the same hook, style, CTA and comment lookup. Exercise saved deconstruction, manual precedence and absent catalog metadata while preserving the selected post's identity and window. |
| FP-478 | Infer format from the chosen reference windows for callers that omit it. Verify TikTok, Shorts, long-form, mixed YouTube, empty inputs and explicit format requests through brief generation. |
| FP-479 | Drive brief availability from the visible rows and use the same eligible rows in generation. Exercise a nonempty response filtered down to no references and the result after clearing the filter. |
| FP-480 | Treat the deconstructor's missing CTA marker as absent. Test the structured brief and model input, including a real CTA on another reference. |

Run the Swift catalog tests, build the macOS app and verify its code signature.

## Dashboard brief selection at 1d823ac

| ID | Repair and verification |
| --- | --- |
| FP-481 | Allocate at most three distinct posts to each YouTube window. Fill as many slots as possible, represent both windows when feasible, then retain long-form priority and the ranking within each window. Exercise the scarce-Short case, six eligible identities, one-window fallback and overlapping memberships against a bounded independent allocation model. Check the format and identities in the generated brief. |
| FP-482 | Generate the brief and its opportunity report from the ranked cohorts for the requested windows at the captured date. Count shared posts once and retain eligible comments from beyond the reference limit. Check all three menu choices from different tabs, including topic keywords and excluded posts. |

Run the Swift catalog suite, build the macOS app and verify its code signature.

## Comment opportunity ranking at e69c45e

| ID | Repair and verification |
| --- | --- |
| FP-483 | Break quote ties by identity and build entity samples and display spelling from ranked mentions. Reverse equal-scoring inputs across both cutoffs, include a late higher-liked quote and compare reports and brief evidence. |
| FP-484 | Supply extracted entities to mention classification and aggregate each mention from its classified row. Exercise plural and perfect-tense usage phrases, custom triggers, entity filtering and the generated brief. |
| FP-485 | Recognize handles at token boundaries and exclude terminal sentence periods from extracted names. Exercise email addresses, a bare at-sign, dotted names and punctuation variants through the report. |

Run the Swift catalog suite, build the app and verify its code signature.

## Video Creator evidence selection at 81f87aa

| ID | Repair and verification |
| --- | --- |
| FP-486 | Limit the ranked eligible matches per source after applying the drawer query. Test ineligible high-ranked rows and matching results beyond each source limit. |
| FP-487 | Order equal-view posts by catalog identity and equal-like quotes by post and comment identity. Reverse inputs at the cutoff and compare both visible selections and the generated draft. |
| FP-488 | Select distinct first sentences across the opener, numbered points and fallback copy. Exercise a comment with multiple classifications and a leading caption available after a hook opener. |
| FP-489 | Normalize hook annotations and status markers at the catalog boundary. Use the first usable hook line for the draft and preserve real CTA detail in the drawer. Test blank overrides, the fallback analyzer and OCR. |
| FP-490 | Use the trimmed selected niche when supplied. With All niches, use a common evidence topic when available and the generic label for mixed or missing evidence. Exercise mixed, single and explicitly selected topics. |

Run the Swift catalog suite, build the macOS app and verify its code signature.

## Video Creator script segmentation at ace48b6

| ID | Repair and verification |
| --- | --- |
| FP-491 | Keep a numbered marker attached to its sentence body when splitting a paragraph. Compare numbered and prefixed markers in paragraph and multiline scripts with ordinary sentence boundaries. |
| FP-492 | Consume the full point prefix, including the spaced ordinal dash. Protect decimals, times and numeric ranges while retaining supported compact markers. Test beat numbers, headlines and disabled numbering. |
| FP-493 | Match whole CTA cue words and recognize a final CTA after a single hook. Compare an explicit CTA with embedded cue strings, numbered instructions and a single-line opener. |
| FP-494 | Tokenize Unicode words for keyword selection and split headline words on whitespace. Exercise accented, non-Latin and tab-separated text through the storyboard. |
| FP-495 | Highlight the match in source text before escaping each piece for HTML. Inspect export and preview markup for an ampersand preceding a matching keyword and for literal special characters. |
| FP-496 | Split a heading at a colon followed by whitespace. Test times, URLs and a genuine heading separator, including one after an embedded colon. |

Run the Swift catalog suite, build the app and verify its code signature.

## Video Creator prompt directives at c7ee355

| ID | Repair and verification |
| --- | --- |
| FP-497 | Recognize complete effect and mode aliases. Exercise unrelated prose, supported inflections, blank input and the four preset directive values. |
| FP-498 | Bind an explicit negator to the feature phrase or coordinated list it governs. Preserve independent affirmative commands and negative precedence for repeated instructions. Check numbered beats, punch-ins and the compiled caption rail. |
| FP-499 | Parse the complete numeric seconds expression before clamping. Exercise decimal, hyphenated, short and long requests, including the composition duration and clipped speech. |
| FP-500 | Select the first explicit seconds expression regardless of spelling. Restrict implicit “first” duration to opening time or legacy shorthand. Check conflicting durations, embedded words and counted items. |

Run the Swift catalog tests, build the macOS app and verify its signature.

For FP-499, round once to the timeline's hundredth-of-a-second precision and display significant fractional digits in the badge. Verify that an integer keeps its existing label and that the inspector, board and export agree for a fractional request.

## Video Creator transcript timing at 6956a06

| ID | Repair and verification |
| --- | --- |
| FP-501 | Share word interval clipping and stable ordering between generation and compilation. Preserve source IDs and the distinction between absent speech evidence and an empty intersection. Exercise decoded intervals, default IDs, tied starts and source order. |
| FP-502 | Compare complete case-normalized keyword tokens with consecutive transcript tokens. Verify real beat timing for partial and exact matches, short keywords and two-word phrases. |
| FP-503 | Extend the preceding beat to the delayed, rounded start of its successor. Test the transition and the sum of the beat durations. |
| FP-504 | Select the latest onset at each seek and enforce the existing grace period and composition endpoint. Run the emitted player script against a caption rail in both HTML variants. |

Run the Swift catalog suite, build the macOS app and verify its signature.

For FP-504, run the caption visibility decision when the transcript has zero playable intervals and check that the rail is hidden on seek.

## Video Creator playback controls at fb3d21b

| ID | Repair and check |
| --- | --- |
| FP-505 | Make play idempotent and resolve toggle in the player. Simulate frame scheduling across repeated play, restart and resume. |
| FP-506 | Align the initial frame with the native playhead and use the exact endpoint for replay. Check a final fractional seek and replay after completion. |
| FP-507 | Route external and interactive seeks through one transition. Check paused seeks, active seeks, the tail after short footage and returning to playable media. |
| FP-508 | Identify each active document and navigation. Restore seek and mute before enabling transport, ignore stale reports, and reload a replacement web view. Verify through the controller. |
| FP-509 | Derive minutes and seconds from validated total tenths. Check the last tenth before a minute, carry, and invalid values. |

Run the Swift catalog suite, build the app and verify its signature.

For FP-507, synchronize the source to the terminal composition frame before reporting completion. For FP-508, pause the outgoing document and verify the replacement player's restored progress in WebKit.

## Video Creator model refinement at b295253

| ID | Repair and verification |
| --- | --- |
| FP-510 | Move response application into a pure function used by generate. Enforce the documented four-to-seven range in the schema and at admission. Compare fallback identity and beat timing at the limits. |
| FP-511 | Give the schema its four role choices. Reject invalid role and number combinations and respect the graphics flag when constructing point beats. Verify role order, point numbers and cues. |
| FP-512 | Validate headline and subtitle before aligning any beat. Keep the base for unusable beat copy and use its title when the proposed title is empty or over its six-word limit. Verify complete rollback with an invalid final beat. |
| FP-513 | Resolve the emphasis to a literal whole-word occurrence in the headline or derive it from that headline. Check compound words, independent occurrences, Unicode and two-word emphasis through the board and generated HTML. |
| FP-514 | Format a positive point number without narrowing it. Compare emitted labels and punch-in reasons for small and wide integers. |

Run the Swift catalog suite, build the macOS app and verify its signature.

FP-511 adjustment after local inference. Ignore an unused number on a recognized non-point role. Compare the output against the same plan carrying zero there, then exercise the CTA response through live generation again.

## Video Creator editor and draft lifecycle at 01988f1

| ID | Repair and verification |
| --- | --- |
| FP-515 | Derive the seed composition from its explicit content, the existing editor preferences and recognition owned by the same file. Exercise missing, different and matching paths. |
| FP-516 | Stage and save that composition synchronously, then refine the same board. Compare the reloaded draft and exported manifest before any refinement returns. |
| FP-517 | Address text edits by composition and beat identity. Exercise edits after replacing a board, removing or moving a beat, and changing the same field twice. |
| FP-518 | Use the existing cue naming rule for edited keywords. Compare the persisted cue with the actual beat and check unaffected cue properties and speech timings. |
| FP-519 | Render the subtitle field unconditionally. Inspect hosted rows for every beat kind and verify subtitle add, clear and re-entry through the editor and compiler. |
| FP-520 | Give the beat one padded point-number representation for the inspector and compiler. Check a single digit and a value above 32 bits across both surfaces. |
| FP-521 | Give the existing debounce an explicit flush. Flush before entering the code inspector and before cancellation on departure. Supersede queued work on an explicit commit. Verify the staged HTML against an immediate folder export and exercise duplicate and superseded work. |
| FP-522 | Resolve the row’s binding getters against the current board using the same identity rule as writes. Check immediate native focus loss after editing each field, before SwiftUI has rendered the row again. |

Run the Swift catalog suite, build the macOS app and verify its signature.

## Video Creator HTML compilation at b101d5e

| ID | Repair and verification |
| --- | --- |
| FP-523 | Use sorted keys for embedded JSON and share the encoded cues across both documents. Check the encoded records and compare staged export HTML with independently exported HTML. |
| FP-524 | Preserve markup text across the HTML and JSON parsing stages. Load preview and export in WebKit and inspect visible caption text. |
| FP-525 | Build URL references from the actual staged asset name while keeping the filename on disk. Compare resolved preview and export assets against fixture bytes. |
| FP-526 | Normalize and encode timed words only for a requested rail. Check enabled and disabled compilations of the same transcript. |
| FP-527 | Use one normalized source per output for styling and markup. Reuse the preview render when the export source matches. Check nil, empty, equal and distinct references. |
| FP-528 | Update caption markup when its active index changes, including transitions into silence. Test repeated and backward seeks in a real document. |
| FP-529 | Share source file validation between preview staging and folder export. Exercise failure, recovery and detachment with temporary files. |

Run the Swift catalog suite, build the app and verify its signature.

For FP-523, extend the sorted-key check to the published storyboard manifest, including its nested beat, word and cue records.

## MP4 rendering and project handoff at 7813d95

| ID | Repair and verification |
| --- | --- |
| FP-530 | Share cancellable directory-lock acquisition across render preparation and publication. Keep the existing synchronous export entry point for folder-only callers. Test cancellation before any export and while the lock is held, plus success and cancellation after preparation. |
| FP-531 | Pass explicit search paths to executable lookup, preserve caller PATH precedence, follow executable file symlinks and use numeric NVM ordering for fallback. Test with disposable installations. |
| FP-532 | Inspect staged media with AVFoundation before the exclusive rename. Update existing success and publication-race fixtures to use playable video, and verify rejection of invalid output and retry. |
| FP-533 | Keep only a bounded suffix per stream while consuming large subprocess output. Exercise stderr preference, stdout fallback and a default exit-status message. |
| FP-534 | Terminate the renderer’s active group on cancellation and consume queued bytes at process exit without waiting for inherited writers. Verify process completion, cleanup and the published artifact with controlled subprocesses. |

Run the Swift catalog suite and build and verify the signed macOS app.

## Research export formatting at 6a81c89

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-535 | Give saveText a nonescaping content producer. Capture selection values before showing the panel and invoke the producer only after a destination exists. | Count calls across cancel, accept and failed write. Check saved UTF-8 and existing error reporting. |
| FP-536 | Detect CSV syntax characters as scalars and double every literal quotation mark. | Check accented commas and quotes in scorecard terms and opportunity comments against their expected CSV representation. |
| FP-537 | Choose Markdown fences from literal backtick runs, including runs ending in a combining character. | Parse an exported hashtag and trigger and compare text and inline code styling. |

Run the Swift catalog suite, build the macOS app and verify its signature.

## Command palette at 8d11961

| Finding | Repair and verification |
| --- | --- |
| FP-538 | Combine persisted saved and archived terms with evidence-derived display names. Exercise saved, archived and deleted topics in a temporary SQLite catalog, including the zero-video palette result. |
| FP-539 | Use normalized topic identity as the secondary order when two display names collate equally. Reverse the catalog evidence at the sixteenth palette slot and compare IDs. |
| FP-540 | Derive the lists and membership sets in one immutable value at catalog replacement. Test repeated reads, replacement and an empty replacement, and compare classification work against the old loop. |
| FP-541 | Give the explorer the ordered active choices from the store. Check that an archived topic with evidence is excluded and an explicitly kept empty topic remains visible. |

Run the Swift catalog suite, build the macOS app and check its signature.

FP-542 extends the plan following the first SQLite regression run. Add a version 34 migration replacing the status-change trigger. Exercise upgrade from the version 33 trigger, unchanged revision on reopening and repeated save, a new revision after archive and re-save, and stale refresh rejection. Run the CLI integration suite alongside the Swift suite.

## Topic action navigation at 48097f2

| Finding | Repair and verification |
| --- | --- |
| FP-543 | Apply navigation and deletion cleanup through the store's successful reload callback. Invalidate pending navigation when the user navigates or starts a newer routing action. Test write failure, reload failure, delayed success and navigation away and back. |
| FP-544 | Match deleted topic references by normalized catalog key, including live explorer filters. Test Unicode aliases and independently addressable spellings. Use normal gallery navigation to clear prior creator and playlist constraints on return to All Videos. |
| FP-545 | Extend durable topic status to include active for existing topics. Preserve v34 state and revisions during migration and expose explicitly active choices through library decoding and scoped copies. Verify restore, reopen, archive, resave, clear of unknown input and deletion. |
| FP-546 | Separate the acknowledged-write and reload phases. Preserve deletion warnings alongside reload errors. Verify that a rejected write and a committed write with a failed refresh report different outcomes and run no successful-reload navigation. |

Run the Swift catalog and Rust integration suites, build the macOS app and verify its signature.

FP-547 extends the plan after inspection of the shared navigation function used in FP-543 and FP-544. Pass an optional initial topic into explorer navigation so the route and filter change together. Exercise a specific topic and the default sidebar entry for each explorer, and compile the Hook Bank, dashboard and palette callers.

## Gallery selection and filters at 8088116

| Finding | Repair and verification |
| --- | --- |
| FP-548 | Resolve the displayed term by catalog identity and the hashtag against that term's scoped rows. Use the resolved filters for rendering and update the picker state. Test a changed term, a shared hashtag and a replacement library with changed spelling. |
| FP-549 | Share playlist eligibility between checkbox, selection pruning, button count and batch input. Test the same post IDs across changes to downloaded status, permission and visibility. |
| FP-550 | Search the handle and hashtag with their display prefixes and all topic memberships. Check prefixed input, ordinary partials, a membership-only topic and an unrelated post. |
| FP-551 | Bind a single scoped and filtered gallery result to gallery consumers. Defer outlier index construction until filtering needs it. Verify outlier demand and result order, run the Swift suite and build the app. |

## Playlist download outcomes at 2e45604

| Finding | Repair and verification |
| --- | --- |
| FP-552 | Add a structured report option to the playlist download CLI. Return a committed outcome with an offline index warning on that path, retain the existing default exit behavior and report a successful save to the gallery even when publication has a warning. Test both modes with a failing index. |
| FP-553 | Track acknowledged downloads and attach the phase to failures. Test an ordinary item failure between successful rows, reload failure, cancellation before or during a command, and competing foreground admission while the batch is suspended. |
| FP-554 | Reuse the catalog playback decision in the offline index. Regenerate the index with different bytes at a recorded movie path, restore the original and regenerate again. |
| FP-555 | Derive the playlist's available count with the checkbox eligibility rule, using all playlist members for the header and visible members for selection. Test both counts before and after filtering. |

## Playlist import at e49a131

| Finding | Repair and verification |
| --- | --- |
| FP-556 | Return ID and optional offline index warning for report-mode import. Retain default string output and error status. Exercise a real index conflict and a rejected listing. |
| FP-557 | Track admission and acknowledged writes through reload. Preserve initial load state on failure, reconcile cancelled work, and navigate only after the playlist is present and the request is still active. Test failed read, successful read, rejected write and cancellation. |
| FP-558 | Parse actual nonnegative counts before choosing between modern and legacy evidence. Reject JSON Booleans as numeric fields. Exercise the normal listing parser with false settings, malformed counts and identifiers. |
| FP-559 | Read structured tags element by element, merge with caption tags and discard malformed names. Exercise mixed arrays, repeated tags, absence and explicit empty evidence in the playlist probe. |
| FP-560 | Compare same-second membership and metadata under the writer transaction before accepting a retry. Exercise competing equal-time listings and a strictly newer update using injected observation times. |

For FP-558, apply the same exact nonnegative integer parser to createTime and emit only positive seconds. Cover zero and a valid timestamp through the listing probe.

## Playlist subtitle preparation at a6e8509

| Finding | Repair and verification |
| --- | --- |
| FP-561 | Parse the two supported WebVTT timestamp forms, check component ranges and the final finite value, and require a strictly increasing interval. Test invalid and overflowing inputs with neighboring valid cues and encode the result using the command's encoder. |
| FP-562 | Parse blocks separated by one or more empty lines and accept horizontal whitespace around the arrow. Recognize the NOTE keyword boundary. Check LF, CRLF and CR documents with optional identifiers, repeated separators, settings and multiline text. |
| FP-563 | Check each track's language, format and offered address independently. Exercise a mixed array, a non-English language beginning with en, English variants, and untouched candidates after success. |
| FP-564 | Validate the WebVTT signature in the reader before a track can be staged. Prefer a track with timed content and retain the first signed empty track as fallback. Check actual sidecar bytes, cue metadata and absence of a sidecar when all responses are invalid. |
| FP-565 | Keep cancellation distinct from recoverable download errors. Cancel a task after its caption request starts and verify its outcome and filesystem effects. Exercise ordinary failure followed by success. |
| FP-566 | Apply playlist policies to a private copy of the supplied configuration. Verify the original cache, cookie and timeout settings and use the supplied transport for listing and preparation. |

Run the playlist probe, the repository checks and the bundled helper build.

For FP-564, extend the existing CLI publication test to provide a prepared caption file and nonempty track and cue arrays. Read the published lesson from disk to verify the consumer preserves all three.

## Playlist link identity at 2d3cbdd

| Finding | Repair and verification |
| --- | --- |
| FP-567 | Split the encoded path into its creator, keyword and slug before decoding each field once. Permit one trailing slash. Encode the display name as a single segment. Round-trip names with escaped separators, literal percent sequences, punctuation and Unicode through the helper, including a serialized listing. Reject missing or extra literal components. |
| FP-568 | Use a single ASCII handle check before lowercasing the link handle or comparing a returned author. Test uppercase letters, dots, underscores and the Kelvin sign at both entry points. |
| FP-569 | Use the presence of a port in the parsed URL syntax to reject explicit port numbers, including values outside the native integer range. Exercise all three accepted host variants and both port failures. |
| FP-570 | Load the prior handle with the check time in the existing writer transaction. Reject contradictory owner evidence on an empty refresh before storing observations or replacing membership. Exercise the real database with fixed times, same-owner and conflicting empty refreshes, and an initially empty playlist. |

Run the playlist probe, Rust suites, repository Swift tests and bundled app build. Record the helper link contract in the value-object registry.

FP-571 extends the round-trip cases. Split the slug at the last ASCII hyphen using Unicode scalars. Verify that a display name ending in U+0600 survives URL reconstruction and keeps its original ID.

## Playlist Save availability at c2993eb

| Finding | Repair and verification |
| --- | --- |
| FP-572 | Share one decision for the three restriction fields. Accept absence or explicit false/zero, withhold the offer for active or unreadable restrictions, and retain the creator setting and download-address checks. Test list and prepare on the same rows, including denial before caption work. |
| FP-573 | Normalize only the scheme for comparison and reject a syntactically present port before accepting a media URL. Test an uppercase HTTPS offer, a malformed primary with a valid fallback, and absence of both offers. Assert the emitted URL preserves the provider's query. |
| FP-574 | Extract post identity validation. Project observation metadata only for rows kept in the listing. Verify the listing's order and metadata, and reject a selected row with the wrong creator or playlist before reading captions. |
| FP-575 | Publish the current index on a denied download even when the database already records the denial. Include the Save denial when index publication fails. Break publication during a revocation, restore a stale valid index, retry, and check the catalog and offline outcomes. |
| FP-576 | Let list own its continuation and whole-list checks. Let prepare search the selected page while retaining status, row identity and offer validation. Compare the two entry points on malformed siblings, missing continuation and failed provider status. |

Run the playlist probe, the CLI tests and the production helper build.

## Playlist pagination and catalog import at 7c0e9b5

| Finding | Repair and verification |
| --- | --- |
| FP-577 | Validate all supplied status spellings and require at least one. Drive list and prepare through mixed and malformed statuses, a rejected continuation and successful single-field or agreeing envelopes. |
| FP-578 | Enqueue hashtag exports for imported observations in the membership transaction. Run the existing index and export publishers independently after commit, preserving the report and legacy CLI contracts. Seed a real topic and creator export, import newer measurements, induce publication failures, then retry and check both files and the pending queue. |
| FP-579 | Accept whole-document GET responses for playlist JSON and WebVTT. Exercise partial and pending page responses with otherwise usable bodies, a complete transformed response, and fallback from a partial caption to a complete track. |

Run the playlist probe and Rust regression against the original behavior, then verify the production helper and repository checks after repair.

FP-580 extends the page-boundary checks. Preserve discrete Boolean, integer and string encodings according to each field's contract. Reject floating-point controls that Foundation may already have rounded. Exercise underflow in status and continuation, a rounded page cursor, and successful integer and textual continuations. Keep the selected-post operation independent of unused continuation evidence.

## Playlist item numbers at 8b5b2d4

| Finding | Repair and verification |
| --- | --- |
| FP-581 | Share discrete ID conversion between list and prepare. Put a rounded ID before a genuine post with the same apparent ID and different media. Check list rejection, selection of the genuine post, rejection of a rounded playlist ID and preservation of large exact IDs. |
| FP-582 | Require trustworthy zero evidence in the creator setting and each supplied restriction. Test each independently with underflowed JSON and compare list availability with the URL returned by prepare. |
| FP-583 | Filter floating-point measurements before Int64 conversion. Test preferred and fallback counts, an absent fallback, an invalid publication time, and exact signed-integer boundaries. |

Use literal JSON responses with the production helper and local URL transport. Compare the fixtures with the baseline, then build the helper and run the playlist regression suite.

## Playlist hashtag observations at 2f04ede

| Finding | Repair and verification |
| --- | --- |
| FP-584 | Admit a caption as evidence only if it contains nonblank text. Check missing, blank, nonblank tag-free and explicit empty sources through list. Seed a catalog title and hashtag, then verify retention on a sparse import and replacement on a measured refresh. |
| FP-585 | Share a pure scalar-based structured hashtag validator between the playlist helper and catalog. Match Rust's trimming and prefix order. Verify mixed valid and malformed entries, combining marks adjacent to hashes, and preservation of zero-width space. Pass the resulting listing through the Rust importer. |
| FP-586 | Share caption tokenization with explicit Unicode scalar semantics. Preserve order and first-seen spelling for playlists and the classifier's canonical lowercase keys. Check actual listing, catalog classification and offline export for a joiner after a disclosure tag, a prepend before the hash and ordinary international hashtags. |

Build both Swift targets, run the public playlist probe and the repository tests, and record the observed outcomes.

## TikTok detail attribution and measurements at 8c02b32

| Finding | Repair and verification |
| --- | --- |
| FP-587 | Decode one selected identity across active JSON items. Permit direct, ID-less measurements on the requested final TikTok permalink and standalone JSON fragments in the unbound parser. Exercise unrelated and inert sources, redirection, conflicting identities in both orders, and compatible direct records. |
| FP-588 | Validate the Foundation number representation before deriving identifiers, counts or successful status. Use literal JSON to check a colliding rounded ID, a rounded metric with a fallback, an underflowed status, exact zero and a large integer. Check shared consumers. |
| FP-589 | Recognize a matching post's date, tags, flat counts and versioned counts independently of caption or video metadata. Exercise split rows in both orders, shorter requested IDs and foreign siblings. |
| FP-590 | Represent unobserved hashtags separately from an observed empty collection through decoding, discovery updates and both writers. Seed a structured disclosure. Verify empty, missing, malformed and conflicting evidence and check the saved result after reload. |
| FP-591 | Admit complete 200 and 203 detail responses with valid UTF-8. Exercise partial, pending and malformed responses with otherwise recognizable data. Verify rejected responses produce no catalog measurement. |

Use local transport and a temporary catalog for the entry-point checks. Run the repository checks after repair.

For FP-592, use the discovery operation's start instant and the saved-video refresh's captured check instant. Filter each candidate publication second to the catalog's supported interval through the observation second, inclusive, before checking agreement. Exercise past, equal, future-only, mixed and disputed valid times. Verify a future-only refresh produces zero saved checks and a mixed response still records its views.

## TikTok empty ranking evidence at 78e6191

| Finding | Repair and verification |
| --- | --- |
| FP-593 | Share the selected primary list between parsing and empty confirmation. Cover a scoped empty, a standalone notice, failed and malformed lists, conflicts and unrelated scripts. Exercise a partial empty write against a seeded catalog. |
| FP-594 | Compare candidate JSON recursively with discrete numbers, booleans and floating-point numbers distinguished. Check both script orders, matching lists, measured zero and a conflicting identity. |
| FP-595 | Carry confirmed emptiness of the original query to the ranked projection separately from discovery success. Verify related posts remain usable for both missing and explicitly empty original searches. |
| FP-596 | Validate synchronous scrape completion, supplied success and target HTTP status before parsing. Exercise explicit failure, malformed controls, incomplete responses and successful legacy and transformed responses through the ranking entry point. |

Run the catalog regressions and repository checks. Record observed outcomes in the audit.

For FP-597, apply the generic type check at the list's own container. Use a seeded 100-post window to check rejected nested recommendations and a genuine nested search replay. Verify the original members and pruning count.

## TikTok metadata replacement at 6d45d5e

| Finding | Repair and verification |
| --- | --- |
| FP-598 | Select the requested list from a successful response and decode its rows together. Exercise raw JSON, active and inert scripts, mixed aliases, failure, malformed rows, truncated scripts, standalone preformatted JSON and empty notices with conflicting destinations. Seed both metadata lists and verify retention or clearing through the real writer. |
| FP-599 | Project identity and metadata from one user entry. Check adjacent sparse and complete users in both orders, escaped text, integral zero and invalid follower counts. Verify persisted values. |
| FP-600 | Use the same full TikTok destination rules for Markdown and extracted links. Reject non-profile routes, foreign hosts and unrelated search paths. Bound following text at the next card and compare neighboring cards alone and together, including comma-grouped counts and whitespace-only separators. |
| FP-601 | Select suggestions in provider order, with eligibility before the 15 distinct results. Place early ineligible terms before eligible results, mix key spellings, and check the saved order and limit. |
| FP-602 | Propagate cancellation from the first request. Count requests for cancellation, successful empty, recoverable failure and successful fallback. |

Verify the repaired paths with local provider fixtures, temporary SQLite catalogs and the repository checks.

## YouTube suggestion replacement at 9bef03d

| Finding | Repair and verification |
| --- | --- |
| FP-603 | Read the complete public autocomplete response from raw JSON, rendered preformatted JSON or Markdown. Check its echoed query and agreement across available JSON representations. Test valid lists, explicit empty, conflicting responses and embedded examples through the scraper. |
| FP-604 | Propagate task and URL cancellation. Count public and fallback requests for cancellation, recoverable failure and a valid public response. |
| FP-605 | Follow primary search containers in display order and extract each refinement’s own text. Preserve saved suggestions on incomplete or unrelated results. Exercise adjacent renderers, escaped text, sidebar content and scoped empty evidence using a temporary SQLite catalog. |

## YouTube creator replacement at 9bf0586

| Finding | Repair and verification |
| --- | --- |
| FP-606 | Reuse the primary search traversal for channel and refinement renderers. Compare the ordered projections from active search assignments. Verify retained, replaced and cleared rows by refreshing a seeded SQLite catalog with sidebar content, malformed or null data, conflicting assignments and explicit empty primary results. |
| FP-607 | Validate complete YouTube profile URLs on the rendered fallback. Check foreign, nested and truncated paths, relative and mobile links, duplicates, order and the ten-creator limit. Check that page-wide links cannot augment structured results or override explicit desktop and mobile channel cards. Cover incomplete and conflicting rendered cards. |
| FP-608 | Resolve identity from the channel’s own endpoints and explicit handle labels. Require agreement, preserve complete title and description text and use the existing subscriber count rules. Exercise missing and conflicting identity and persist a valid card with split text and a measured zero. |

## Creator follower refresh at 7999795

| Finding | Repair and verification |
| --- | --- |
| FP-609 | Validate handles before either request, require a complete direct profile response and check supplied final profile URLs including the Firecrawl target metadata. Test wrong-account redirects, valid host aliases, unsupported routes, partial status and Content-Range. |
| FP-610 | Decode YouTube subscriber counts from the requested channel header or a complete standalone measurement. Check explicit owner information and agreement across sources. Verify retention and replacement against a seeded catalog. |
| FP-611 | Decode active TikTok profile payloads by user and exact numeric type. Use only profile-owned or standalone fallback counts. Test recommendations, wrong users, failed responses, malformed numbers, zero and string counts through both transports. |
| FP-612 | Separate cancellation from recoverable TikTok failure. Check request count and whether the prior measurement changes for Swift cancellation, URL cancellation and timeout. |
| FP-613 | Parse the decimal digits and unit scale without rounding. Exercise fractional people, exact compact values, overflow and the 64-bit boundary through the profile refresh. |

## Catalog follower lookup at d0229b4

| Finding | Repair and verification |
| --- | --- |
| FP-614 | Require the platform at count parsing boundaries, including YouTube channel selection and catalog indexing. Check both platforms against valid, mislabeled and bare counts, including older saved rows. |
| FP-615 | Index the latest valid estimates by account and research scope, keeping direct measurements shared. Carry the scope through dashboard ranking, display, export, brief selection and follower backfill. Verify session-specific ordering, missing values, all authenticated accounts and authoritative zero. |
| FP-616 | Serialize exact TikTok discovery counts as decimal digits with their unit. Scrape a large exact count and read it back from SQLite. |
| FP-617 | Read complete follower fields from the linked profile block. Check prose, standalone counts, agreement and contradictions while preserving the creator row. |

## Dashboard stats sync at 7ca944b

| Finding | Repair and verification |
| --- | --- |
| FP-618 | Build the dashboard batch once from ranked, scoped videos. Prefer incomplete eligible rows, count them within the 24-row cap, and preserve manual refresh of complete ranked rows. Exercise rank, frozen and duplicate posts, scope, cap, and empty input. |
| FP-619 | Resolve Own DB’s ordered visible keys to projected rows and apply the same eligibility and missing-data checks. Preserve its incomplete-only mode and 40-row cap. Test reversed display order, title placeholders, missing audience, frozen rows and count. |
| FP-620 | Check completed status, Content-Range, UTF-8 and final video identity on watch loads. Read back a seeded SQLite record after partial, misdirected, malformed and valid responses. |
| FP-621 | Read the owner from a complete YouTube profile route. Verify a nested route cannot replace a placeholder and a valid profile does. |
| FP-622 | Verify the final oEmbed route and its single nested video URL, and require a complete response and valid author profile. Test partial and wrong-video responses and a valid resolution through the real lookup. |
| FP-623 | Reject invalid UTF-8 from direct follower measurements on both platforms and verify a valid TikTok fallback can recover. |

## Dashboard comment scraping at f406552

| Finding | Repair and verification |
| --- | --- |
| FP-624 | Validate the constructed request and supplied Firecrawl locations before accepting a page. Exercise a wrong video, conflicting URLs, invalid location and valid aliases on both platforms through batch fetch and save. |
| FP-625 | Carry YouTube currentVideoEndpoint identity through its initial-data payload. Compare matching, absent and contradictory watch and reel endpoints with the same sibling comments. |
| FP-626 | Parse a complete JSON document before scanning HTML. Restrict embedded payloads to inline data scripts and the supported top-level fragment. Exercise markup inside a quote, visible examples, inert scripts and genuine inline data. |
| FP-627 | Decode each TikTok comment independently, and compose YouTube text only when every run is readable. Test malformed siblings, incomplete runs and simpleText fallback. |
| FP-628 | Trim source IDs, treat blanks as absent, and decode TikTok integer IDs without rounding. Save and replay anonymous and identified comments and check their exact catalog IDs and texts. |
| FP-629 | Share exact nonnegative count decoding with both platforms. Exercise measured zero, string counts, booleans, fractions, negative numbers and overflow through a seeded write. |
| FP-630 | Decode rendered numeric and supported named references in one pass and retain breaks. Compare rendered and structured copies, literal escaped markup and Unicode in extracted quotes. |
| FP-631 | Use an unambiguous author/text representation for new anonymous keys and match the exact stored tuple before reusing a legacy key. Test both insertion orders, a pre-existing legacy row and retries against SQLite. |
| FP-632 | Count a post as saved only on positive acknowledgement and display an explicit zero-write outcome when processable comments were returned. Exercise mixed, all-zero and empty batches. |
| FP-633 | Capture each rendered ranking once and submit it to the action. Use a fixed clock to place one post on the recency boundary and verify the requested keys and order. |

## Saved comment signal classification at 06dd1c3

| Finding | Repair and verification |
| --- | --- |
| FP-634 | Check the boundaries of built-in phrases while keeping their precedence, punctuation and common inflections. Verify neutral near-matches, a later valid occurrence in the same quote, and request and frustration evidence in briefs. |
| FP-635 | Normalize apostrophes and whitespace for comparison and reuse that input across trigger categories. Test typographic equivalents, custom precedence, the reported trigger and the original quote. |
| FP-636 | Track recognized name ranges during extraction, normalize interword spacing and skip a suffix match already covered by a handle or usage name. Verify a separate occurrence still counts and inspect rollups and brief mentions. |
| FP-637 | Validate complete handle and product tokens, including both words of a usage name, before publishing an ASCII identity. Test overlong and non-ASCII tokens alongside valid dotted names and boundary lengths. |

## Hook Bank opportunity filters and export at aee04df

| Finding | Repair and verification |
| --- | --- |
| FP-638 | Resolve the entity against the current topic. Keep a still-valid selection visible below the usual leaderboard cutoff and clear a missing entity. Exercise topic replacement, empty rollups and rank 17. |
| FP-639 | Append the comment author to CSV and distinguish commenter from source account in Markdown. Export known, missing and punctuated authors while preserving column order and escaping. |
| FP-640 | Include the displayed creator handle in the shared search paths. Check bare and prefixed searches for a creator whose handle appears only in the attribution. |
| FP-641 | Resolve the selected topic using normalized catalog identity before applying it to the picker, rows and exports. Test renamed casing, removal and distinct normalized terms. |
| FP-642 | Give copy and export feedback independent receipt identities and expire only the current receipt. Include the post in raw-comment copy identity. Simulate repeated actions and cross-post ID reuse. |
| FP-643 | Use the pasteboard acknowledgement to choose the row feedback. Exercise success, failed repeat and retry. |
| FP-644 | Count categories after entity and search filtering and before category selection. Test switching categories and check that CSV still contains the full topic. |

## Hook Bank hook and customer-quote rows at 9e5fafe

| Finding | Repair and verification |
| --- | --- |
| FP-645 | Derive unique, stable hook-type choices from topic-scoped rows. Resolve the stored selection against those choices before filtering. Pass padded, blank and duplicate tags through the picker model and replace the selected type during refresh. |
| FP-646 | Use the video's resolved type, CTA, brand and marketing format for row eligibility and search. Display the indexed angle under its column header. Test analyzed fallbacks, manual overrides, angle search, format-only tagging and an ordinary YouTube Short. |
| FP-647 | Reuse the Discovered Copy rules for usable summary, OCR and optional CTA. Verify the Hook Bank seed with blank and diagnostic summaries, blank OCR slots and suppressed CTAs, alongside the existing collector tests. Keep a tag-only row browsable with Teaser disabled when it has no copy. |
| FP-648 | Carry the resolved source topic into hook and quote badges and seeds. Exercise the seed-to-draft handoff with retained membership, current topic and original media path. |
| FP-649 | Use Video.byViewsThenKey for hooks and share a ranked quote representation with Discovered Copy. Key each quote by its post and comment. Reverse input order at the 100-row cutoff, check repeated comment IDs across posts and search for an item outside the initial hundred. |
| FP-650 | Reflect whether the current empty result is scoped by a topic, type or search. Test both tabs with active and inactive filters, including whitespace-only search. |

Run the catalog test suite, build the macOS app and verify its signature after the six repairs.

## Ad Explorer creative tag editing at af549d5

| Finding | Repair and verification |
| --- | --- |
| FP-651 | Build each picker from its suggestions plus the saved custom choice. Exercise custom and suggested choices, including switching away and back before saving. |
| FP-652 | Normalize field values when calculating the edit delta. Use that delta for writes and acknowledgements. Verify a brand-only edit with an untouched padded CTA and a newer durable CTA, then verify an explicit clear. |
| FP-653 | Use the same nonempty delta for save availability and dispatch. Exercise an untouched draft, an edit undone before saving, whitespace equivalence and a real clear. |
| FP-654 | Pass tag options in the CLI's attached-value form and place the post ID after the option terminator. Exercise both platforms, a dash-prefixed ID, flag-like values, clearing and deconstruction JSON in a temporary catalog. |

Run the Swift catalog suite, build the macOS app and verify the signature.

Extend FP-652 through refresh. Normalize for comparison while retaining the user's visible text for substantive outstanding edits. Test a whitespace-only edit beside a substantive edit as a newer catalog value arrives.

## Catalog command argument round trips at af549d5

| Finding | Repair and verification |
| --- | --- |
| FP-655 | Put options before the end-of-options marker for favorites, classification, attachment and owner resolution. Share the attachment arguments between the two buttons. Test one dash-prefixed YouTube post through each action, reload it and check its favorite, classification, attachment and owner. |
| FP-656 | Delimit topic names for state changes and deletion. Drive the store through save, archive and delete and assert the literal term's membership and neighboring data. |
| FP-657 | Attach phrase values to the option and delimit topic names for both keyword operations. Add and remove a dash-prefixed phrase under an option-like topic and retain a control phrase. |
| FP-658 | Attach download option values and delimit the submitted URL. Test the real command with a local, previously acquired movie and prove the cookie path reaches the cookie reader without network access. |
| FP-659 | Centralize shared tracking arguments, delimit account handles for all affected actions and verify track, toggle, link and mark-checked through the bundled CLI and a catalog reload. |
| FP-660 | Put the report flag before the delimited playlist link. Submit “--help” from the store and assert URL rejection with no success acknowledgement, navigation or new playlist. |

Run the complete Swift catalog tests and compile and verify the signed macOS app. Native menu and button wiring will be inspected in source.

## Ad Explorer browsing at 0ced2fe

| Finding | Repair and verification |
| --- | --- |
| FP-661 | Resolve brand and format choices and selected spellings from the same case-insensitive keys used for admission. Exercise equivalent variants, replacement, disappearance and an untagged control. |
| FP-662 | Preserve each primary sort and the existing velocity and outlier secondary order. Break remaining ties deterministically. Compare all sort orders and the default five brief sources across permutations and verify primary metric ordering. |
| FP-663 | Gather checked posts only from eligible visible rows, use the same result for counting and dispatch, and prune stored choices as eligibility changes. Keep a saved card inspectable. Exercise a movie attachment and a visibility change. |
| FP-664 | Build one immutable browsing result per body evaluation with one clock reading and one topic cohort analysis. Give the header, grid, inspector, brief and selection observers that result. Count detector calls with a test cohort and verify downstream ranking and badges. |
| FP-665 | Derive the empty-state reason from platform, source, topic cohort and filters, and expose a relevant action for clearing filters or choosing a source. Exercise each branch, including a detected outlier hidden by another filter. |
| FP-666 | Match data sources on the projected ad and requested topic, retain an incoming topic in the picker even with no results, and resolve a platform-tab handoff from ads in all destination sources. Exercise anonymous and authenticated data and a destination lacking the topic. |
| FP-667 | Derive the session binding from the displayed platform and the current saved selections. Exercise a YouTube-first read with distinct platform profiles, then update and clear one independently. |
| FP-668 | Display the editable TikTok fallback file independently of profile resolution and omit the control on YouTube. Verify empty/missing/readable files and the platform boundary. |

Run the Swift catalog suite, compile the macOS app and verify its signature. Check native control wiring in source and distinguish it from automated interaction.

## Ad Explorer download commands at 6861dc3

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-669 | Prepare ordered row commands and their effective topics and credentials synchronously. Execute the captured values. | Change the supplied settings between the first and second transfer and compare both submissions and the number of credential resolutions. |
| FP-670 | Resolve a pasted URL using its submitted topic and destination platform. | Check edited and cleared topics at the credential and command boundaries. |
| FP-671 | Close the pasted-URL form only on coordinator admission. | Hold a pending download, attempt a second submission, then retry after completion and count effects. |
| FP-672 | Carry the requested platform into sign-in recovery. Keep the pasted draft during account management. | Submit TikTok from YouTube and retry using the retained input. Inspect the manager's platform and binding. |
| FP-673 | Guard execution and presentation callbacks against task cancellation. | Cancel before the task starts and during a suspended transfer. Start a replacement and check callbacks and status. |
| FP-674 | Return a saved-path receipt with separately identified refresh warnings. | Use a runner that saves then fails on reload, and a runner that fails on transfer. Check single and mixed batch outcomes. |
| FP-675 | Validate supported post routes before looking up a profile. | Check supported and rejected URLs, including ordinary non-post pages, and count credential lookups and transfers. |
| FP-676 | Reuse validated session resolution for explicit profiles on the requested platform. | Exercise an expired readable profile, a valid named selection and no profile, with synthetic files and isolated preferences. |
| FP-677 | Add an opt-in JSON download receipt and perform export publication after the attachment acknowledgement boundary. | Force export failure after registering an existing local movie and check the receipt, reloaded attachment and pending export. Keep the legacy CLI path output and error behavior. |
| FP-678 | Pass a named download credential's label to the initial observation on both platforms. | Read back a first download for each platform and verify named projection, anonymous and unlabeled controls, and a repeated download. |

| Additional finding | Repair | Verification |
| --- | --- | --- |
| FP-679 | Compare the post identity in the constructed download URL with the selected row's key. | Mix a legitimate post and a catalog ID with a query delimiter. Check exactly which command, credential resolution and selection callback run. |

FP-679 verification refinement: seed the shorter YouTube ID “clip” using the real CLI and use the reloaded Video in the mixed batch. Retain the query-delimiter case as a decoder-level check. The command remains gated on the parsed key matching the selected key.

## Gallery movie downloads at ffed270

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-680 | Use the existing structured download receipt for gallery and dashboard. Preserve the selected content/ad bucket and report confirmed saves and later warnings to both consumers. | Exercise a successful transfer, failed export, failed catalog reload and a transfer rejection. Check the inspector message and whether the batch can safely continue. |
| FP-681 | Check the neutral catalog URL against its post key before any credential or file picker effects. | Submit an admitted short YouTube ID, a valid inferred Short and a TikTok video through the production gallery command builder. |
| FP-682 | Resolve the download session using the gallery’s creator/topic then active precedence. Preserve a named credential or its sign-in failure. Limit the fallback picker to anonymous TikTok. | Use isolated profiles for creator, topic and active choices on both platforms, an expired profile and anonymous YouTube. Check the actual credential and picker invocations. |
| FP-683 | Represent picker cancellation explicitly and settle the inspector and batch accordingly. | Dismiss the picker and assert idle/stop with zero transfers. Check a rejected transfer still appears as an error. |
| FP-684 | Include row identity, confirmed attachments and reasons in the batch outcome. Require current scoped movie evidence to begin analysis. | Inject an export warning, a missing refreshed attachment and a rejected transfer. Check effects, counts and final summary. |
| FP-685 | Pass the credential file path unchanged. | Use files differing by a trailing space and verify the selected path is the one serialized to the CLI. |

## Gallery creative analysis at 17fd93b

| Finding | Proposed change | Verification |
| --- | --- | --- |
| FP-686 | Sample and admit actual frame times only inside the first three seconds. Stop at twelve distinct lines. | Use the real movie fixture and controlled frame results at the upper bound. Assert order, bounded recognition and exclusion of later frames. |
| FP-687 | Match fallback categories and CTAs against complete words or evidenced phrases, with neutral categories for unknowns. | Compare misleading substrings, empty evidence, distinct source fields, genuine categories and literal CTA phrases. |
| FP-688 | Carry timed opening speech separately from the formatted transcript excerpt used for general analysis. | Compare evidence and hook summaries for early speech, late-only speech and a silent clip. |
| FP-689 | Distinguish an acknowledged write with refresh or lesson warnings from a rejected write in the store, inspector and batch. | Fail each phase against disposable storage, inspect the catalog independently and check status and counts. |
| FP-690 | Consult the current analysis after waiting and after download. Reconcile only a stale managed lesson. | Supply a saved post at both handoffs and assert zero regeneration or redundant publication. Retain publication retry coverage. |
| FP-691 | Check cancellation before each new analysis effect and release pending speech waits on cancellation. | Cancel before and during evidence gathering and while a recognition provider withholds its final callback. Assert no later effect. |
| FP-692 | Submit the displayed ranking, describe processing and lesson synchronization together, and bound selection without repeated effectful filtering. | Run a mixed queue of pending lessons and new analyses, including a zero limit. Check the ordered work and bound. |
| FP-693 | Default only missing legacy identity fields. | For each field, test a mismatched value, null, an invalid type, omission and a matching value against actual lesson bytes. |
| FP-694 | Validate that an attached asset has a video track before requesting OCR, speech or inference. | Exercise a corrupt input, an audio-only input and the repository's silent video. |
| FP-695 | Preserve the raw path of an admitted local attachment. | Attach a filename ending in a space next to a distinct file, reload and compare its URL and bytes. |
| FP-696 | Add an optional attachment precondition for analysis writes inside the CLI transaction. Check the reloaded attachment before sidecar delivery. | Change the attachment before and after commit, test successful current and discovered paths, and inspect saved data and sidecar effects. |

## Movie replacement during creative analysis at 620b77e

| Finding | Proposed repair | Verification |
| --- | --- | --- |
| FP-697 | Carry the catalog movie revision with the selected video. Check it before and after inference and in the tag transaction, alongside the path. | Replace the movie with a same-size file while analysis is suspended, explicitly reattach it, then submit the stale result. Assert rejection and preserved tags. Analyze or tag the replacement from a fresh snapshot. |
| FP-698 | Store the verified revision with the catalog analysis, compare it on reload and check the live file before lesson publication. Keep the portable lesson format and legacy path-only analysis readable. | Replace before reload and after obtaining a snapshot. Reconcile and retry, compare lesson bytes, and verify that the new revision can publish. Check legacy data and a playable symbolic link. |
| FP-699 | Use the current-movie projection for the Ad Explorer, Hook Bank, outreach and shared creative evidence readers. | Read a stale saved analysis with a separate post annotation and check the hook row, opening copy and current analysis. Verify an unchanged movie still offers its original text. |

## Creative evidence and outreach drafting at 7519507

| Finding | Proposed repair | Verification |
| --- | --- | --- |
| FP-700 | After the contact command acknowledges the update, dismiss the completed copy action and surface any refresh warning on the catalog. Keep an actual write error on the sheet. | Force reload failure after a real contact update, read the stage and note independently, and check that rejection never reaches the refresh. |
| FP-701 | Write generated fields only to the movie analysis. Use current analysis as a display/search fallback, keep manual input independent, and preserve YouTube's platform format. Track ambiguous copies from historical movie-bound analyses across reanalysis and explicit edits without modifying the raw annotations by inference. | Use the batch save against SQLite, replace footage, and check manual labels, inferred labels, the pitch and the ad projection. Exercise a historical duplicate through replacement, reanalysis and explicit confirmation. |
| FP-702 | Share the observed-caption predicate across the catalog and outreach. | Check the pitch and prompt with blank, exact placeholder and genuine similar titles while retaining a measured view count. |
| FP-703 | Exclude the generic Other category from personalization at the evidence boundary. | Test all pitch tones and their model inputs with unclassified and concrete hooks. |
| FP-704 | Let the sheet's timer retire the matching refinement while keeping late responses fenced by request identity. | Withhold completion, expire the request, start a new one and deliver the old response and timer. Check the draft, ability to retry and publication count. |

## Creator follow-up and contact workflow at cf85b80

| Finding | Proposed repair | Verification |
| --- | --- | --- |
| FP-705 | Give the existing tracking transaction a creator-ID target. Submit that ID directly from the CRM header. | Reassign the selected account, edit its former owner and check both profiles, pipeline membership and unknown-ID rejection. |
| FP-706 | Preserve existing tracking preferences on a manual check while retaining the first-check default for a new account. | Mark stopped, ads-only and new accounts checked. Verify both flags and the completed check on each. |
| FP-707 | Send Content or Ads independently, and send both only for the explicit combined choices. Apply supplied fields atomically and compute tracked from the resulting values. | Exercise both orders of independent edits from a stale snapshot, reapply an edit and check both/off via account and creator targets. |
| FP-708 | Reuse a post-commit reload boundary for tracking and foreground catalog commands. Decode publication warnings independently of refresh. | Reject a write before reload, fail a real write's reload, and supply a malformed publication receipt after a real link. Check persisted state, callback and warnings. |
| FP-709 | Disable observed-account tracking for placeholder handles at the menu and guard the same rule in the store. | Submit every placeholder, including an empty handle. Assert zero commands and check a real account and a similarly named handle. |
| FP-710 | Keep Track and Link forms open on write rejection. On success dismiss the submitting sheet and present any post-commit issues through the catalog. | Use an invalid handle then correct it, checking submission state, retained text, dismissal count and saved account in SQLite. |

## Manual observation entry at 3189141

| Finding | Proposed repair | Verification |
| --- | --- | --- |
| FP-711 | Reconcile an acknowledged single check using the catalog's existing post-commit reload boundary. The form dismisses on acknowledgement. Run filter reconciliation only after reload. | Fail the read after a real save, inspect the persisted count independently, then reject an invalid post and count the reads and callbacks. |
| FP-712 | Compare editable metadata with the sheet's opening values in a deterministic draft. Emit only new evidence, with an empty tag list reserved for an explicit removal. | Save intervening corrections in SQLite, submit only a count from the old draft, then submit actual edits. Check title, topic, publication date, tags and measured zero. |
| FP-713 | Make structured tags round-trip through the editable text, escaping literal commas and backslashes while retaining ordinary comma and whitespace separators. | Append a tag to a persisted list containing commas, backslashes and combining marks. Check the persisted names and normal separator behavior. |
| FP-714 | Add an opt-in publication receipt to record-check. Decode its warning independently of the reload and keep the legacy CLI behavior. | Block an export target with a file, save through the app store and inspect its warning and reloaded observation. Recover publication without adding an observation. Check the legacy command and a rejected input. |
| FP-715 | Expose the observation source on the form, default to Anonymous, and encode the selected mode and optional label through SessionContext. | Record distinct counts in anonymous, named and unlabeled logged-in sessions. Verify the account projections and that a hidden label cannot leak into an anonymous check. |
| FP-716 | Treat whitespace-only title and topic edits as absent during command construction. | Submit a blank title over an existing title, then a nonblank title. Read the library after each save. |

## Custom opportunity keyword editing at b0a0855

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-717 | Snapshot the phrase and category at submit, disable competing edits while saving, and clear on success. | Reject an add, correct it, and withhold acknowledgement while a duplicate is attempted. |
| FP-718 | Route successful add and remove through the existing post-commit refresh boundary. | Fail the reload after a real insert and delete, check committed state independently and count calls for an invalid write. |
| FP-719 | Give the topic editor its own draft and operation feedback with SwiftUI identity keyed by topic. | Suspend an old request and complete it after starting a new topic draft. Check the write target and both drafts. |
| FP-720 | Use a structured row ID with the stored term, category and exact phrase bytes. | Insert canonically equivalent but byte-distinct phrases, verify separate identities, then remove each independently. |
| FP-721 | Validate the trimmed input before case conversion in Rust using extended grapheme clusters. Keep deletion permissive. | Drive a table of one- and two-character inputs through both the editor and CLI, and delete a historically accepted short rule. |
| FP-722 | Render the topic editor independently of ranked videos and comment availability. | Manage and list rules on a real catalog with no videos. Check that the dashboard mounts the editor outside the video and comment guards. |

FP-720 verification amendment. Foundation Process normalizes argument strings on macOS. Add a JSON-file edit command carrying the complete stored key and action, sharing validation and SQL with the original commands. Exercise both byte spellings through the real app runner and read back each removal. Keep the original commands available to shell callers.

## Outreach note editing at 6791ee7

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-723 | Carry app outreach edits through a temporary JSON file and route the existing shell command and app command to the same atomic writer. Preserve foreground admission, post-write refresh and contact-specific warnings. | Save accents in both forms, embedded NUL and option-like text. Compare the reloaded UTF-8 bytes for notes and generated contact notes. Check direct CLI compatibility. |
| FP-724 | Use Rust's Unicode whitespace predicate when evaluating the existing note inside the conditional SQL update. | Seed legacy blank and nonblank rows directly in SQLite. Mark contacted and retry through the CLI and verify the first subject and any existing meaningful text. |
| FP-725 | Compare the draft and persisted spelling by UTF-8, including the observed SwiftUI change key. | Replace each accent spelling with the other and verify a reload of the old spelling leaves the editor dirty until the exact write arrives. |
| FP-726 | Use the writer's Unicode scalar trim rule when reconciling and keep a submitted edit until a matching projection arrives. | Submit a zero-width-space suffix, reject the write, refresh a different value, retry and verify acknowledgement against the saved text. |
| FP-727 | Derive the pending write from the normalized draft and current displayed note. Use the same decision for Return and Save CRM. | Correct a loaded note independently, submit padding around the old value and verify no command ran and the correction survives. Exercise a real edit and explicit clear. |

## Catalog process arguments and manual observation transport at e831e97

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-728 | Pass arbitrary app argument strings to the existing catalog parser using JSON. Keep direct shell commands and their validation. | Write composed/decomposed text, an interior NUL, option-like text and a large field through the real app runner. Reject a malformed argument and inspect the saved state. |
| FP-729 | Compare manual metadata by UTF-8 and use the catalog whitespace rule to identify absent text. | Replace both Unicode spellings through the form payload, then save counts from an untouched older draft and check independent readback. |
| FP-730 | Compare tag fields and their acknowledgements by UTF-8, including the change SwiftUI observes. | Exercise field changes, stale and exact acknowledgements and an intervening local edit. |
| FP-731 | Apply Unicode White_Space consistently in tag initialization, choices, editing and command construction. | Save and reopen edge characters on all four fields, omit another field, then explicitly clear one. |
| FP-732 | Compare the proposed date at catalog precision before adding evidence. | Submit a stale fractional edit over a correction, then a genuine change and an invalid date. |
| FP-733 | Use the persisted whitespace rule when constructing and matching observation sessions and account choices. | Record separate counts for two almost-identical labels and check each scope, the unnamed account and Anonymous. |
| FP-734 | Match the database's topic trim on state commands, catalog lists and video membership. | Create neighboring topics, archive and delete one, and check the surviving row and relevant observations. |

## Saved topic management at 8310b6d

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-735 | Share a deterministic profile selection decision between account labels and credential resolution. Load credentials at execution and skip known expired profiles. | Compare display and execution selections for topic and creator assignments, with a counting credential reader for selected, expired and anonymous cases. |
| FP-736 | Decode the ASCII platform prefix in the same units it was written, retaining the entire Unicode suffix in both assignment maps. | Round-trip leading marks, embedded separators and ordinary keys on both platforms through stored assignment and selection. |
| FP-737 | Record explicit deletion in the same SQLite transaction and exclude those keys only during legacy import. | Replay stale preferences before and after deletion, including a delete before first import, unrelated keys, a rolled-back delete, reopening and explicit re-creation. Verify upgrade from schema 35. |
| FP-738 | Share a confirmation bound to a captured topic for the dashboard and the archive. Pass the captured term to the delete command. | Confirm a captured request after the view selection and presentation binding change. Check cancellation and read back both topics. |
| FP-739 | Distinguish a missing assignment map from an invalid one at the mutation boundary. Present the failure and preserve original bytes. | Attempt set and clear on malformed data and wrong-type preferences for both maps. Recover and edit a valid map while preserving neighboring entries. |
| FP-740 | Use one scope-aware query for saved suggestions and resolve the opening platform from evidence in that scope. | Store separate topics that Foundation folds together. Test both platforms, session isolation, a reversed topic and a tie that retains the user's selection. |
| FP-741 | Use profile metadata to choose historical catalog scopes, leaving current sign-in checks at execution. | Remove a synthetic credential file, reopen the assigned topic scope, check its historical data and the separate sign-in outcome. |

## Research profile management at 0dd60d2

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-742 | Decode existing profile preferences strictly before mutations. Surface errors and reset the form only after a committed add. | Attempt creation with malformed JSON and a wrong-type value, then retry against a valid list. |
| FP-743 | Read current profiles for each command. Address keyword edits, sign-in and deletion by identity. Compare the captured credential revision before publishing a replacement. | Interleave changes from two manager snapshots and a health update. Check the persisted list and old credential after rejected sign-in. |
| FP-744 | Prepare both assignment maps, current default decision and profile data before applying deletion. Publish once and return committed manager state. | Reject malformed maps without side effects, then delete with matching and nonmatching defaults and inspect all preference keys. |
| FP-745 | Apply the existing SessionDataScope account key when admitting same-platform profile names. | Try case, whitespace and accent equivalents, a distinct name and the same name on a different platform. |
| FP-746 | Validate imported credentials against the exact selected path and reuse it for execution. | Choose between adjacent file names differing by a trailing space, then resolve and inspect which fixture is used. |
| FP-747 | Share search eligibility between import, captured jars, manager and execution. Encode only representable cookie expirations, keeping epoch zero distinct from an undated cookie. | Test manual and automatic eligibility, missing, expired, boundary, unrelated and valid cookies, and retention of the working profile after failure. |
| FP-748 | Serialize WebKit reads per sheet, close capture at commit or dismissal, and preserve manual retry after rejection. Wire actual representable teardown. | Deliver overlapping triggers, failures, retries, duplicate replies and a delayed reply after close through the production capture handler. |
| FP-749 | Share private atomic file publication with the existing key writer. Only acknowledge after publication succeeds. | Inspect final mode and replacement bytes, induce publication failure and check cleanup. |
| FP-750 | Preserve UUID destinations and use a stable digest namespace for legacy IDs. Keep existing stored paths readable. | Write distinct legacy IDs including unsafe separators and punctuation-only IDs. Check paths, round trips and original UUID compatibility. |

Follow-up found during verification. For FP-751, check platform and profile identity at the three preference writers. Test stale and wrong-platform selections, the current default and both assignments, and clearing. For FP-743, persist an optional sign-in revision for fresh captures, retain compatibility with existing profiles, and deliver stale health and sign-in callbacks after two same-time captures. For FP-749, establish the private file mode on the open descriptor before writing any bytes.

## Research credential selection and health at f7ea86b

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-752 | Label successful detail measurements with the context used at dispatch. Supply the store clock at session selection and request admission. | Expire a synthetic login during a controlled request, check its SQLite series, then try a newly expired request. |
| FP-753 | Keep the immutable jar for a selected named download and pass it in a private temporary file for the CLI invocation. | Replace the original before execution, inspect the runner's file and mode, and verify removal on success and failure. |
| FP-754 | Apply a login-wall observation only to a still-current authenticated session, comparing credential bytes and profile revision. Make expiration terminal for an existing sign-in and respect cancellation. | Deliver an old wall after file replacement, a matching wall, a late success, cancellation and a wall after re-sign-in. |
| FP-755 | Classify visible login evidence on the authenticated search before admitting fallback rankings. Keep public results from independently establishing sign-in health. | Exercise the real scrape entry with an empty ranking and dormant login code, a wall followed by available public results, and authenticated results. |
| FP-756 | Show assignment names and known profile metadata with no credential file probe in the assignment rows. | Check routing labels for absent, unreadable and preference-only files and a known expired profile. Compile the menu. |
| FP-757 | Require a nonempty platform login scoped to the canonical movie URL when the CLI would use an account label. | Exercise the CLI with search-only and movie-eligible jars on both platforms. Check rejected writes, successful cached movies and existing anonymous behavior. |
| FP-758 | Validate independently delimited cookie names and values before formatting or forwarding them. | Use malformed and valid rows in the Swift resolver and Rust cookie reader, with additional equals signs preserved in valid values. |
| FP-759 | Require an applicable login when the direct TikTok follower request receives a selected credential. | Record outgoing requests for a search-only jar with a general preference, an eligible jar and anonymous selection. |

For FP-754, retain a digest for a newly expired imported credential and check the currently selected file on the next resolution. Test file rotation both before and after the failure is acknowledged, plus legacy and app-managed expiration. For FP-755, propagate a login wall without results as a sign-in error through the unranked batch and array-returning scraper as well as the ranked consumer.
For FP-755, exercise a reported redirect to public search, a login redirect, and a real ranking with a login navigation link. Use the supplied response location and submitted query when establishing the source of the returned page.

## Batch refresh scheduling and completion at 2eaf894

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-760 | Start initial loading and provider checks from one workspace entry point. Await any in-flight foreground work before deciding on a due refresh. Recheck cancellation, readiness and preferences at admission. | Release the health and library fixtures in each order. Check one quiet run, no early requests, and no schedule write on a failed load or disabled schedule. |
| FP-761 | Keep the cumulative ranked receipts and ordered warnings through cancellation, returning the saved count through the same step outcome used by the other operations. | Stop before a write, between YouTube windows and on a cancelled reload. Compare log, totals, window calls, warnings and persisted schedule effects. |
| FP-762 | Build platform groups from distinct, lookup-eligible handles. Use those groups for admission and execution. Compare the saved count with the submitted count. | Run full, partial, empty and ineligible-only fixtures. Verify submitted handles, saved totals, success flags and timestamp effects. |
| FP-763 | Decode preference numbers without Boolean or lossy conversion. Preserve exact numeric choices, finite timestamps and existing elapsed intervals. | Use isolated defaults and fixed dates to cover all four schedules, just before/at/after each deadline, invalid fields, numeric compatibility, epoch and invalid writes. |
| FP-764 | Route manual and background success through one observable last-refresh date with the store's defaults and clock. Pass it to the sheet. | Observe the property during a quiet run, perform a manual success, and reopen the store to verify both dates. Build the actual sheet wiring. |
| FP-765 | Capture every kept term. Report missing revisions, skip those requests and only persist success if the full set completed. | Exercise absent, partial and complete revision maps, recording request topics, errors and persisted dates. |

| Follow-up | Repair | Verification |
| --- | --- | --- |
| FP-766 | Retain collection success separately from eligibility to prune. Distinguish a verified final YouTube page from an interrupted continuation or uncertain prefix, and include collection failure in the batch result. | Use the real YouTube pagination fixture for an exhausted short window, an interrupted page and an unrecognized reply. Compare saved prefix, pruning, activity log and whether the runner advanced the schedule. Retain TikTok collection failure through the same handoff. |

FP-762 also uses account counts in the summary: one creator can have several refreshed accounts on the same or different platforms.

For FP-766, carry posts and collection success through the import-only batch adapter as well. Exercise a partial TikTok collection with a usable saved post, a complete collection and an unverified empty result.

## Batch refresh admission and overlapping runs at 46f05e6

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-767 | Keep foreground state and the current quiet activity with their respective owners. Derive the visible load state with foreground activity taking priority. | Hold HTTP while a foreground command starts and finishes. Reverse the completion order and exercise the existing quiet replacement regression. |
| FP-768 | Export revisions for all refreshable topics in the library snapshot. Reuse the state revision for saved and active topics. For topics known only from research, distinguish successive deletions using the existing hashed deletion record. Bind the submitted revision to the ranked and unranked writer, including confirmed empty results. | Test archive, deletion and recreation during a suspended run against disposable SQLite catalogs. Include saved, active and evidence-only topics, independent topics, fresh retry, an empty result and upgrade compatibility. |
| FP-769 | Inspect the resolved profile before dispatching batch topic and assigned follower requests. Retain the sign-in reason and any independent saves. Use the catalog clock for store-owned resolution. | Exercise both providers with an unavailable profile and real Anonymous selection, check request and write counts and schedule effects, and confirm eligible followers still update alongside a rejected account. |

FP-770 uses the same separation as FP-767. Publish library revisions independently, retain the foreground handle until its owner settles, and reject a second command while that owner is in flight.

FP-771 passes the submitted service address into the store's follower operation. Change the preference between submission and a TikTok fallback request and inspect the actual HTTP destination.

FP-772 keeps the supported integer intervals and numeric legacy decimal strings. Verify exact decimal/scientific representations and fractions that round to each positive interval, then rerun the scheduler tests.

FP-771 also covers automatic follower backfill after a saved topic observation. Pass the same submitted service address through ranked sync and unranked import, and verify their fallback requests.

For FP-768, reconstruct explicit status independently of revision presence. Verify a saved and archived topic with evidence and a missing or empty revision. Neither may acquire a research-only revision or accept a guarded write.

## Batch refresh execution and durable outcomes at 90fd274

| ID | Repair | Verification |
| --- | --- | --- |
| FP-773 | Capture a store-supplied instant when each provider search starts, carry it in the unranked collection and use it for both relative publication times and database checks. Preserve the ranked observation time. | Change the clock during network work, inspect stored history after late import and replay, and cover the manual and scheduled entry points and invalid time. |
| FP-774 | Validate the final YouTube search route, submitted query and filter in direct responses and every supplied Firecrawl location. Reuse the reader's complete-response rule for direct search and continuation. | Submit wrong queries and filters, malformed or conflicting locations and partial replies. Verify fallback, equivalent URLs, and retention of the verified prefix when continuation fails. |
| FP-775 | Require a verified primary empty result or standalone empty notice before acknowledging an empty YouTube search. | Exercise the batch consumer with a genuine primary notice, standalone notice, unrelated notice and malformed search. Inspect write and schedule effects. |
| FP-776 | Share the unranked import outcome handling. Report both collection and writer failures in order, carry committed counts and cancellation, and skip unverified empty imports. | Exercise independent failures, their combination, cancellation, and complete collections. Check runner logs, counts, and quiet-refresh diagnostics. |
| FP-777 | Compare both snapshots in the latest observation's specific session. Use the existing catalog projection and view-count validation. | Check a first observation in another account, a returning account with an earlier baseline, same-account gain, and deterministic ties. |

For FP-774, share YouTube identity validation with channel and refinement reads, and apply the existing TikTok location decision to discover requests. Test a redirected discover page with a distinct post ID alongside an accepted primary post.

For FP-774, exercise a search containing both literal plus signs and a space, including a provider that reports the space as a plus. Check the submitted query string on the transport.

## Niche scorecard decisions at 7abf7a2

| ID | Repair | Verification |
| --- | --- | --- |
| FP-778 | Use nonnegative measured views for the format maximum and median. | Decode absent, negative, zero and positive totals. Check the displayed slice's maximum and median in each format and in All. |
| FP-779 | Pass the source and format from both scorecard links through the workspace visit. Open the matching dashboard tab and keep the requested source selectable even when the topic has zero matching rows. | Check every format, an empty topic, every source kind, an unrelated preference, changing visits and ordinary sidebar defaults. Build the app to verify the entry-point wiring. |
| FP-780 | Use normalized topic identity as the last comparison for all three highlights. Keep existing evidence thresholds and the commercial share/count ordering. | Permute tied rows with different scores, exercise a strict winner, zero reach, missing evidence and a different format. |
| FP-781 | Append source kind and escaped account label to the CSV. Capture the source alongside the selected format when exporting. | Check all source kinds including reserved-looking labels and CSV punctuation, two account-specific measurements, and the existing column contract. |

Run the catalog suite and repository checks, build the macOS app and inspect its signature.

FP-779 and FP-781 share the row's measurement source. Project the input videos once inside the scorecard builder and include that source on each immutable row. Both consumers can then read it directly, including deferred CSV writes. The dashboard picker must retain an explicitly requested zero-count source throughout that visit.

For FP-778 verify dashboard report summary and per-post values as well. Reuse the nonnegative view projection already applied by the traffic and hook cards. For FP-779 render the dashboard with an explicit source and Shorts handoff and inspect the selected source and format on screen.

## Scorecard opportunity scoring and outlier evidence at dfd3970

| Finding | Repair and verification |
| --- | --- |
| FP-782 | Apply the existing placeholder rule before attributing creator identity. Keep all posts in post statistics. Suppress the top-creator share when any positive measured views lack an owner. Verify unresolved-only and mixed cohorts, unknown owners with zero views, owner resolution, scorecard highlights and exports, and the creator ranking consumed by both research screens. |
| FP-783 | Put the documented concentration bands in the analytics decision. Compare exact counts at 35% and 65% before formatting. Test below, at and above both boundaries, including a one-view change at large totals. |
| FP-784 | Admit nonnegative counts independently before creator sums and maxima. Require both valid measurements for the paired rate. Carry an absent total to the views cell and sort it after measured zero. Compare invalid legacy counts, genuine zero, independently usable metrics and a valid rate among partially invalid observations. |
| FP-785 | Select a tied post signal by stable post identity, and select a stable observed spelling for the account. Verify reversed inputs and a strictly stronger post in either position. |
| FP-786 | Keep count cohorts integral when testing Tukey's strict upper fence and the inclusive nine-fifths lift. Keep the floating rate calculation and presentation values. Verify adjacent counts at both boundaries, fractional quartiles, permutations, and widened creator totals. Compare against a simple leave-one-out oracle for small cohorts. |

Run the catalog suite and repository checks. Build the macOS app to cover the SwiftUI consumers and inspect its signature.

## Creator ranking and breakout presentation at f853fe5

| Finding | Repair | Verification |
| --- | --- | --- |
| FP-787 | Retain lookup by account across the full creator cohort and take ten rows for the visible leaderboard. | Include eleven known owners, a case-variant search hit outside the top ten, a different platform, and a truly absent handle. Exercise the resulting video filter. |
| FP-788 | Bind both the displayed tab and its rows to the same effective selection. Keep the stored preference for later availability changes. | Check both preferences with neither, either, and both sources available and switch the preference while both have results. |
| FP-789 | Move the dashboard creator ranking to its selection value. Select the cohort once with an explicit instant, then derive post and creator signals from it. | Exercise the inclusive recency cutoff and one second later. Check the creator total, post signal, peer count and ranking. |
| FP-790 | Keep latest independent counts and paired rate evidence separate when projecting Explorer posts into both detectors. | Compare Explorer and dashboard results for split observations across all four counts and a paired rate. Exercise an absent pair and an ordinary single-observation result. |
| FP-791 | Include saved metadata sessions in Explorer source choices and preferred-source resolution. | Check named and anonymous metadata-only sources, unrelated terms/platforms, scoped readback, assigned precedence and unchanged video counts. |

Run the repository checks and build the macOS app, including strict signature verification for the UI changes.

FP-791 also covers the dashboard's source picker and default. Share the visible-suggestion predicate with source discovery, and exercise a dashboard whose only evidence is a saved suggestion.

## Dashboard evidence and report export at 376a554

| Finding | Repair and verification |
| --- | --- |
| FP-792 | Pass typed source, recency, favorites, ordering and as-of time to the Markdown formatter. Compare anonymous, all accounts, and named or Markdown-sensitive account labels with distinct choices and instants. Preserve deferred formatting and existing report sections. |
| FP-793 | Derive the displayed cohort, signals and ranked rows once at the render instant and reuse them for panels and actions. Pass that instant to age, velocity and brief selection. Check just before, at and after the 30-day cutoff, including the note, creator evidence and ranked rows. |
| FP-794 | Count known handles once across the cohort, deduplicating case variants. Verify a tracked account, unresolved owners and a second known account against both the tracked and total counts. |
| FP-795 | Admit only nonnegative evidence at metric construction and when reading independently dated totals. Exercise invalid, absent, measured zero and positive counts, partial pairs, source precedence, ordering, aggregate rates, stats eligibility and the exported row. |
| FP-796 | Share current-report entity resolution, filtered matches and category counts with Hook Bank. Test a missing entity after a cohort switch, a selected entity outside the displayed limit and filtered tab counts. |
| FP-797 | Restrict follower-fetch targets to supported handles without a known count in the selected source. Test malformed, placeholder, known-zero, valid and duplicate handles. |
| FP-798 | Use optional-date ordering in Newest. Verify epoch, pre-epoch, missing, equal dates, tie order and reversed inputs at the ranking entry point. |

Run the catalog and Rust suites, the playlist probe, and build and verify the signed macOS app.

## Rising evidence and downstream decisions at 9c9dde6

| Finding | Repair and evidence to collect |
| --- | --- |
| FP-799 | Render the complete filtered result in a lazy stack. Compare hosted scroll content across the old limit and check full order and filter counts. |
| FP-800 | Carry the source for a feed inspection visit. Project fresh gallery data before resolving the term, selected ID, history and outlier evidence. Show a way back to all sources. Test mixed observations, reload and leaving the visit. |
| FP-801 | Share the dashboard entry selection with the scorecard. Open the feed's platform and source, keeping both YouTube formats because the feed groups by platform. Reject whitespace topics. Exercise ordinary, named and aggregate visits and render a competing-source case. |
| FP-802 | Validate momentum once from the count pair and its dates. For an omitted current total accept only a delta that reconstructs a valid count. Test contradictory wire summaries, missing fields, zero, declines, overflow, same-time and reversed checks, scoped projection, sorting and positive feed admission. |
| FP-803 | Keep paired likes and views through the detector. Compare rational rates and weighted quartiles exactly, including wide creator totals. Convert only for display. Verify inclusive lift and strict fence with adjacent counts, permutations, mixed denominators, generated small cases and public consumers. Retain one sort per metric. |
| FP-804 | Gate stored growth velocity on its own view timestamp, falling back to the observation date for older payloads. Check admission before and at the measurement and stability across a later likes check. |

Update the value registry and [audit](../audits/functional-programming/review.md#rising-evidence-and-downstream-decisions-at-9c9dde6). Run make check, Rust unit tests, the app build and signature and packaged tool comparisons.

Completed on the working tree over 9c9dde6. All six findings and the packaging checks passed. The linked audit records results and verification limits.

## Catalog decisions at 35eefe0

The [review](../audits/functional-programming/review.md#catalog-decisions-at-35eefe0) records the eight counterexamples before implementation.

| Finding | Repair and verification |
| --- | --- |
| FP-805 | Feed both charts from the same measured snapshots plus the dated current total or legacy observation. Verify timestamp collisions, missing and scoped histories, and daily reduction. |
| FP-806 | Sum in Int128 before conversion. Compare summary, split, daily and monthly totals under reorderings and beyond native integer range. |
| FP-807 | Share topic results and selected platform partitions within one dashboard render. Verify counts, ranking and brief inputs across sources, trace or instrument evaluation, and keep deferred export separate. |
| FP-808 | Derive the empty explanation and action from platform availability, ranking and active filters. Check favorites, recency, empty formats, suggestions, absent data and populated results. Render representative states. |
| FP-809 | Carry validated views and followers through sorting and the fivefold decision. Test equivalent fractions, neighboring values, wide products, absent evidence, both rankings, pipeline and outreach. Register the value. |
| FP-810 | Resolve each chart series from scoped memberships for this term before sampling. Prefer active evidence, fall back to inferred format on ambiguity or absence, and verify one contribution in either input order across scopes and formats. |
| FP-811 | Put missing publication dates last in Explorer. Verify before, at and after epoch, missing dates and secondary ordering. |
| FP-812 | Use exact paired like rates for the two thresholds and both sorts. Keep display rounding. Verify adjacent fractions, zero, missing, ads, stable ties and existing median summaries. |

Run the native catalog suite, playlist probe, Rust integration and unit tests and app build. Check the signature, bundled helpers, final diff and records.

Completed on the working tree over 35eefe0. All eight repairs, regression cases and build checks passed. The linked audit records original behavior, the hosted evaluation counts, the independent fraction comparisons and verification limits.

## Catalog analysis and export at df65970

The [review](../audits/functional-programming/review.md#catalog-analysis-and-export-at-df65970) records the original evidence. Apply these repairs together so downstream decisions share the same values.

| Finding | Repair and verification |
| --- | --- |
| FP-813 | Extract the topic format rule on projected Video. Group once in the scorecard. Check competing terms, sessions, active and dropped evidence, ambiguous formats, breakout cohorts, navigation and exported counts. |
| FP-814 | Represent a measured view median in integer half units. Use it for channel, topic and table ordering and serialize exact decimal text. Check odd, even, equivalent, zero, missing and largest counts, both input orders and CSV. |
| FP-815 | Use the same median for hook ties and compare the two rational thresholds exactly. Check either side, equality, absent measurements and zero. |
| FP-816 | Retain the candidate and central peer evidence for count and paired-rate lift. Reuse bounded wide products. Check exact and adjacent comparisons against independent fractions, ties and consumer ordering for dashboard, creators and both Explorers. |
| FP-817 | Keep quantile offsets in range and evaluate each required endpoint once. Exercise virtual large spans, clamping, nonfinite fractions, exact indices, interpolation and callback counts. |
| FP-818 | Reuse descending measurements in the full hook slice and ordered groups. Compare against independent full and prefix examples through assignment changes and inspect remaining sorts. |

Update the value registry. Run the catalog suite, playlist and Rust checks, build and verify the app and bundled helpers, then review the diff and record results and limits.

Completed on the working tree over df65970. All six findings are verified. The linked review records seven new regression cases, independent arithmetic and evaluation checks, the final native run, package verification and evidence limits.

## Search observation repairs at 1cee12d

The [review](../audits/functional-programming/review.md#functional-review-at-1cee12d) records the counterexamples and the existing observation contract. Retain the existing Swift 6 parser and effect boundaries.

| Finding | Repair and proof |
| --- | --- |
| FP-819 | Share checked decimal scaling between views and followers. Test half ties on each side, grouped input, very long fractions, exact followers, zero and Int.max including rounding overflow. |
| FP-820 | Restrict Markdown views to labeled views and standalone counts. Check unrelated metrics and bold plain and compact rows. |
| FP-821 | Dispatch TikTok rendered fields by role and keep caption text out of dates. Check nested markup, wrong units, missing data and explicit dates. |
| FP-822 | Prefer Shorts secondary text and separate verified title prefixes from accessible count metadata. Exercise both readers with a numeric title and actual, absent and zero counts. |
| FP-823 | Bound relative time tokens and reject nonfinite results. Test invalid substrings, elapsed boundaries, both readers and existing payload bounds. |
| FP-824 | Group structured discoveries in first appearance order. Reuse the ranked merge and prevent a fallback from readmitting a disputed ID. Check both orders, contiguous ranks, separate IDs and a database replay. |
| FP-825 | Carry the agreed owner independently of confirmed format. Test both permutations, disagreement and unavailable or conflicting player evidence. |
| FP-826 | Resolve single-card metadata across anchors before emitting a result. Check reversal, split fields, conflict and unknowns. |
| FP-827 | Isolate link text and profile identity in HTML and Markdown. Test conflicting, repeated and distinct profile links, count-like names and real trailing metadata. |
| FP-828 | Try parsed YouTube count fields in order. Preserve explicit zero, test simple text, runs, invalid primary and absent alternatives. |

Run regression fixtures against the original readers and repaired code. Check the catalog suite, playlist and Rust suites, build and verify the signed app and packaged helpers, inspect the diff and record results and limits.

FP-822 and FP-828 follow-up. Preserve a numeric sign after the title separator. Admit the complete zero label in dedicated fields and distinguish unavailable prose. Check signed counts and fallback to a measured alternate, then repeat the affected native checks.

Completed on the working tree over 1cee12d. FP-819 through FP-828 are verified. The linked review records the ten original failures, SQLite replay, independent decimal comparisons, boundary follow-up, passing native checks and the limits of fixture evidence.

## YouTube search review at 9b603f4

The [audit](../audits/functional-programming/review.md#3-december-2026--functional-review-from-9b603f4) records the counterexamples and verification for all twelve completed repairs.

| Finding | Change and verification |
| --- | --- |
| FP-829 | Require one watch ID in both link readers. Reverse duplicate keys and check document titles, discovery and ranking against a valid control. |
| FP-830 | Group each fallback source by ID before committing its first position. Reverse HTML, Markdown and link evidence, including owner conflict, and replay equivalent observations in SQLite. |
| FP-831 | Preserve rejected card IDs separately from usable cards. Test contradictory duration, tap and watch identities with a duplicate, weaker links and an unrelated discovery. |
| FP-832 | Inspect individual overlay and badge objects and both text forms. Check mixed arrays, the three-minute cutoff and rejected reels. |
| FP-833 | Preserve malformed primary positions as barriers. Check both sides of rank 100, unranked recovery and incumbent retention through real sync. |
| FP-834 | Resolve a primary continuation only when all supplied successors agree. Count requests for conflicting, missing, repeated and shelf tokens. |
| FP-835 | Reject explicit search errors before reading initial or continuation rows. Verify independent direct recovery, no fallback from the rejected document and retained earlier ranks. |
| FP-836 | Require every text fragment, try usable alternatives for titles and dates, and keep zero. Test split counts, disclosures, durations and fixed-time publication. |
| FP-837 | Separate standalone accessible counts from captions. Check player title recovery, true captions and disclosure preservation through both write observations. |
| FP-838 | Collect profile destinations from owner runs. Accept one normalized handle and reject disputes. Reverse the runs and check both paths. |
| FP-839 | Check cancellation around transport and enrichment. Cancel deterministically before direct work and during responses. Assert cancellation, request counts and ordinary fallback. |
| FP-840 | Select agreeing primary search evidence across assignments. Exercise irrelevant configuration, duplicate evidence, disagreement, malformed neighbors and an independent clean response. |

Run each counterexample against the baseline and repaired reader. Run make check, Rust unit tests, make app, bundle verification and diff checks. Record actual evidence, any deviations and remaining limits in the audit.

Verification also covered repeated anchors (FP-830), empty object gaps (FP-833), malformed continuation renderers (FP-834), nested primary errors (FP-835) and configuration-only discovery (FP-840). The first repaired run exposed a nested error that still reached batch writes. After correcting that path, the complete suite, app build, signature, packaged helper comparisons and diff checks passed. FP-829 through FP-840 are verified on the working tree over 9b603f4.

## Watch evidence from cd6000e

Use the [functional review](../audits/functional-programming/review.md#3-december-2026--functional-review-from-cd6000e) for baseline examples. Keep player facts independent of document fallbacks and pass the observation time already owned by each caller.

| ID | Repair and verification |
| --- | --- |
| FP-841 | Retain owner-only conflicts. Reverse two owners, compare with a measured control and resolve a later real owner through SQLite. |
| FP-842 | Check watch, reel and web destinations together. Accept explicitly matched actions independently. Admit legacy actions only on a compatible document. Check mixed, absent, malformed and foreign identities. |
| FP-843 | Aggregate all primary action rows and assignments before selecting the exact or accessible tier. Reverse and regroup agreeing, sparse and conflicting rows. |
| FP-844 | Parse complete accessible counts with validated grouping. Exercise punctuation, overflow, zero and repeated labels. |
| FP-845 | Keep normalized alternatives at the strongest document title tier. Reverse both kinds, check agreement and observe the ranking barrier. |
| FP-846 | Remove one terminal platform suffix from the HTML title. Test embedded, repeated and absent suffixes. |
| FP-847 | Validate the whole date and Gregorian components in UTC with explicit offsets for timestamps. Exercise leap years, invalid times, trailing junk, fractions and equivalent offsets. |
| FP-848 | Prefer usable publication evidence across players and consult upload evidence only as fallback. Reverse separate assignments and compare combined and disputed inputs. |
| FP-849 | Filter dates at the captured catalog second before reducing them. Verify search fallback, boundary agreement and zero writes for a future-only dashboard result. |
| FP-850 | Include matched microformat durations in the existing format decision. Check both windows, conflict, invalid durations and SQLite retention at the tracked limit. |
| FP-851 | Apply ChannelDestination to player profiles including root-relative paths. Test agreement, conflict, foreign routes and fallback request counts. |
| FP-852 | Check leading metadata before using an unidentified standalone body. Test both wrappers, matching and unrelated documents and independent player evidence. |

Run regressions on cd6000e and the repair, then make check, Rust unit tests, make app, strict bundle verification and Git whitespace checks. Record the results in the audit.

FP-841 through FP-852 are verified on cd6000e plus the working changes. All twelve counterexamples failed on the original reader and passed after repair. The full suite, app build, signature and diff checks passed. The audit records the corrected observation-count assertion, source identities and coverage limits.

## Comment collection at 7d6bba9

The [review](../audits/functional-programming/review.md#3-december-2026--functional-review-from-7d6bba9) records the original behavior. Preserve the established first processable wording and source order.

| ID | Repair and verification |
| --- | --- |
| FP-853 | Share YouTube endpoint reconciliation with the watch reader. Test conflicting web routes, malformed values, absent identity and matching aliases. |
| FP-854 | Check active canonical and Open Graph URLs with platform route rules. Exercise both providers, ignored markup, relative aliases, mixed declarations and fresh SQLite reads. |
| FP-855 | Keep ordered selections and accumulate agreeing metadata across identical copies, including anonymous quotes. Test both orders, disagreements, later evidence past 30, unrelated wording and a saved measurement. |
| FP-856 | Reuse TikTok envelope status validation for each inherited branch. Test both spellings, malformed values, failed replies, rendered echoes and a successful sibling. |
| FP-857 | Carry primary detail IDs into sibling comment decisions. Exercise both detail shapes, hydration, nested replies, contradictory IDs and independent matching branches. |
| FP-858 | Read nonblank author alternatives and complete runs. Verify anonymous separation and retention of saved attribution after a blank refresh. |
| FP-859 | When HTML is blank, try a whole JSON Markdown body. Test both platforms, plain prose and HTML precedence. |
| FP-860 | Track nested rendered quotes independently in opening order. Test nested tags, malformed closure, breaks and mixed structured data. |
| FP-861 | Defer unbound admission until the page's primary identities are known. Reverse assignments, preserve direct matches and check recommendation isolation. |

Run the new cases against the original reader and after repair. Run make check, the separate Rust unit tests, make app, strict signature verification and Git whitespace checks. Record actual outcomes in the review.

FP-853 through FP-861 are verified. All nine regression groups reproduced their original defects and passed after repair. The full checks, app build, signature and whitespace checks passed. The linked review records the tested source identities, individual results and limits.

## Voice of Customer at 442c7fd

The [review](../audits/functional-programming/review.md#3-december-2026--functional-review-from-442c7fd) records the original cases.

| ID | Repair and verification |
| --- | --- |
| FP-862 | Pass the exact submitted sample to a pure response check. Reject invented, altered, cross-comment and out-of-sample quotations. Check Unicode excerpts and fallback when nothing survives. |
| FP-863 | Keep the first nonblank occurrence in each displayed list before applying limits. Check duplicates, blanks, overflow and later distinct wording on both routes. |
| FP-864 | Share the mining workflow. Use refreshed ordered texts after a save with the selected topic. Compare first and repeated model input on a real catalog, including a skipped row. |
| FP-865 | Break equal likes and scrape times by comment ID before truncation. Reverse insertions at fixed times, checking the full retained order and primary sort precedence. |
| FP-866 | Bind the analysis and success message to their actual inputs at display time. Test replacement, reordering, changed topic, unrelated updates and late completion alongside the existing post switch test. |
| FP-867 | Preserve the acknowledged count independently of refresh. Propagate warnings to batch and individual callers, skip inference without refreshed evidence and check committed rows in a fresh read. |
| FP-868 | Share word matching, preserve common pricing and request forms and stop at the distinct limits. Test false positives, punctuation, positives and model failure. |
| FP-869 | Defer scraper setup in both inspectors. Check zero requests and writes with saved input, one request with no input, and no write or inference on empty extraction. |

Run the native checks, Rust unit tests, app build, signature and whitespace checks. Record verification and limits in the audit.

FP-862 through FP-869 are verified on 442c7fd plus the working changes. Seven Swift groups and one Rust integration regression cover the eight findings. The full suite, separate Rust unit tests, app build, signature and whitespace checks passed. The review records the failed baseline ordering case, individual checks, tested sources and limits.

## Creative analysis and briefs at 254f193

The [audit](../audits/functional-programming/review.md#creative-analysis-and-briefs-at-254f193) records the original cases. Implement the following in Swift 6 and register the regressions in CatalogTests.

| ID | Repair and verification |
| --- | --- |
| FP-870 | Return one enhancement outcome independently of provider shutdown. Cancel remaining work, reject cancelled publication and test expiry while withholding the reply, early success, errors and parent cancellation. |
| FP-871 | Trim required fields and bound distinct options to the existing generation guidance. Check format minima, blanks, repeated entries, fallback pain points and retained identity. |
| FP-872 | Use the actual clipboard result. Exercise success and refusal with the displayed Markdown. |
| FP-873 | Scope transient feedback to each operation and capture one export snapshot. Exercise repeat actions, changed content, delayed expiry, picker cancellation and write failure. |
| FP-874 | Stop after four eligible comments. Use first matches on demand. Count consumed inputs and check ordering, including a rejected prefix and excess tail. |
| FP-875 | Accept quoted CTA evidence from one source or use local detection. Test invented and split claims, original Unicode bytes, fallback, manual precedence and downstream brief text. |
| FP-876 | Derive the limited timing statement directly from timed opening evidence. Check both sides of three seconds and untimed mentions. |
| FP-877 | Check required analysis fields before saving. Test incomplete responses and fallback alongside valid opening and metadata cases. |
| FP-878 | Supply the result window and remove the blanket short-form premise. Check the actual model request across platform and window variants. |
| FP-879 | Reuse the ordered prompt sample in the sheet and Markdown. Match counts and individual selected references to the submitted payload, retaining the full list. |

Run the native app and check targets, inspect signature and diff, and record results and limits here and in the audit.

FP-878 also needs the batch runner to preserve the selected listing when resolving the latest attachment. Verify the submitted window and fresh movie metadata together, both with an existing attachment and after download.

All ten repairs, FP-870 through FP-879, are verified on 254f193 plus the working changes. The expanded window test passed with both an existing attachment and a download. The app build, strict signature verification, playlist probe, 135 Rust integration tests, nine Rust unit tests, 575 Swift groups and whitespace checks passed. The audit records the individual outcomes and limits.

## Hook pattern analysis at b6477f9

The [audit](../audits/functional-programming/review.md#hook-pattern-analysis-at-b6477f9) records the original cases. Implement and verify the following before closing the pass.

| ID | Repair and verification |
| --- | --- |
| FP-880 | Share the continuous deadline with brief enhancement. Hold a model reply past expiry and cancellation, check retry ownership and verify both callers. |
| FP-881 | Use observed captions and resolved hooks before bounding the prompt. Compare serialized values under topic changes, synthetic labels and padding. |
| FP-882 | Show the number of model assignments among displayed posts. Check partial and full coverage, including failed refresh. |
| FP-883 | Share copy acknowledgement, exact text matching and operation expiry. Exercise refusal, edited text and repeated writes. |
| FP-884 | Offer access beyond the initial opportunity limits. Check both boundaries, ordering and narrow filters. |
| FP-885 | Match individual hook fields and include the displayed quote topic. Exercise false cross-field hits and real OCR, topic and creator searches. |
| FP-886 | Base empty guidance on scoped raw and processed counts and topic selection. Test absent, excluded, ignored and unmatched evidence. |
| FP-887 | Admit only supported entries in the ranked prefix. Check empty requests make no call and excluded posts keep local classification. |
| FP-888 | Index opportunity sources once for both actions. Verify first occurrence, missing media and platform separation. |

Run the native app build, signature verification, playlist and catalog suites, and check the final diff and report links.

FP-880 through FP-888 are verified on b6477f9 plus the working changes. The native app build, strict signature, playlist probe, 135 Rust integration tests, nine Rust unit tests and 582 Swift groups passed. The audit records the decision checks and limits of the injected effects.

## Creator outreach at 305e26c

The [review](../audits/functional-programming/review.md#creator-outreach-at-305e26c) records the initial evidence. Repair and verify each item in Swift 6.

| ID | Change and check |
| --- | --- |
| FP-889 | Compare exact edited bytes and normalized settings. Exercise composed and decomposed replacements through cancellation, prompt and copy. |
| FP-890 | Let the editor own confirmation and condition expiry on the captured operation. Check repeated copy, replacement, refusal and stale expiry. |
| FP-891 | Separate a name from a catalog handle label. Exercise linked accounts, placeholder labels, real names and neutral fallback through JSON and all greetings. |
| FP-892 | Reject placeholder posts before ranking. Test all reserved owners, a lower measured real post, absent evidence and an untitled attributed video. |
| FP-893 | Validate generated subjects before publication and allow complete template inspection. Check 59 and 60 characters, combining marks, newlines and retained edits. |
| FP-894 | Use the shared ten-second continuous deadline. Hold work across expiry and cancellation, retry and reject obsolete results. |
| FP-895 | Return distinct copy, contact and partial outcomes. Assert effect order, feedback, dismissal and real post-commit refresh failure. |
| FP-896 | Derive the model indicator from exact current wording. Exercise manual edits, restoration and pending settings. |
| FP-897 | Pass a single evidence value from both launch actions through editing and contact. Replace the library and check the retained recipient, facts and ID. |
| FP-898 | Use measured references without viewing claims. Check each tone with sparse and complete evidence. |

Build the app, check its signature, run the playlist, Rust and Swift suites, inspect the diff and verify the record links. Record actual results and limits in both records.

FP-889 through FP-898 are **Verified** on 305e26c plus working changes. The final check passed all 589 Swift groups, 135 Rust integration tests and the playlist probe. Nine separate Rust unit tests passed. The native build, strict deep signature, helper comparisons, record links and whitespace checks passed. The audit records the delayed-timer boundary, the selected account and CRM identity rule, and the limits of verification with injected model and pasteboard effects. No scoped repair remains open.

## Video Creator at c9a3cd2

The [review](../audits/functional-programming/review.md#video-creator-at-c9a3cd2) records the original cases. Use Swift 6 and the existing editor, draft schema and test runner.

| ID | Repair and verification |
| --- | --- |
| FP-899 | Compare editable beat bytes. Round trip both spellings through every field, the keyword cue, defaults and compiled output. |
| FP-900 | Invalidate draft-dependent work synchronously on edits, preserving independent render work. Hold recognition and generation across changes, undo and unchanged completion. |
| FP-901 | Give permission and recognition cancellable single-result waits. Exercise cancellation around registration, silent providers, late callbacks and ordinary completion. |
| FP-902 | Schedule saves at the bindings for prompt, script and niche. Check each field independently through defaults. |
| FP-903 | Separate preview failure from operation activity. Check failed staging, cancellation, artifact retention and successful restaging. |
| FP-904 | Guard auto-draft before changing the script. Check work counts while busy and after settlement. Keep explicit seed replacement. |
| FP-905 | Check copy admission and the write result. Exercise busy, absent HTML, refusal and successful copy with exact text. |
| FP-906 | Use the composition interval for script selection and reported word count. Keep lookahead for reuse. Exercise the endpoint, partial overlaps, order, silence and a supplied script. |
| FP-907 | Separate permission, availability, provider errors and silence. Verify distinct messages and no generation on failure. |
| FP-908 | Give panel completions a single current owner. Test replacement, dismissal, departure, duplicate and fresh delivery. |
| FP-909 | Select the first twenty eligible movies once using catalog tie breaks. Check input reversal, missing measurements and the limit. |

Run the native catalog, playlist and Rust tests, build and check the app signature, inspect the diff and verify links. Record results and limits here and in the review.

FP-899 through FP-909 are **Verified** on c9a3cd2 plus working changes. The playlist probe, 135 Rust integration tests and nine Rust unit tests passed. The initial Swift test build exposed a callback isolation error. Inheriting caller isolation resolved it and all 598 Swift groups passed. The final app build, strict signature check, packaged helper comparisons, new links and whitespace checks passed. The review records the exact source versions and limits of testing with substitute speech, panel and clipboard callbacks. No scoped repair remains open.

## Video Creator output at 8b0320a

The [review](../audits/functional-programming/review.md#video-creator-output-at-8b0320a) records the original cases. Use the existing Swift 6 editor, WebKit bridge, embedded player, directory lock and native test runner.

| ID | Repair and distinguishing verification |
| --- | --- |
| FP-910 | Run folder publication through the coordinator and the same cancellable background lock as render. Exercise contention, cancellation, competing admission, failure and a real successful receipt. |
| FP-911 | Retire failed document identities, stop transport and expose an explicit preview retry. Exercise missing player, process loss, late reports and successful reload in WebKit. |
| FP-912 | Compare deterministic encodings of the submitted and decoded manifests. Check spelling changes in both directions before launch and equivalent reformatted JSON. |
| FP-913 | Select subtitle ink by surface. Check computed card, CTA and hook colors across styles with and without video. |
| FP-914 | Honor the final media sample as a lower bound when playback ends. Exercise delayed first frame, later seeks, tail progress and replay in both documents. |
| FP-915 | Stop and report current media failures, including errors before bridge startup. Invalidate superseded play requests. Check failed, obsolete and normal requests, frame ownership and host delivery. |
| FP-916 | Give staged files one lifetime owner per load and release unused directories. Verify overlapping same-board documents, links, independent retirement and failed staging cleanup. |
| FP-917 | Hold the exported directory identity from inside the writer lock. Validate it and the manifest before launching and committing. Test a replacement with identical metadata and an in-place change during rendering. |

Run the native suites, build and verify the signed app, check both helper copies, links and whitespace. Record results, source identity and limits in the review.

**FP-918** was confirmed by the follow-up WebKit playback probe. Materialize a regular file in each preview. Serialize preparation off the main actor per editor, reusing the previous staged file for unchanged footage and copying again when source metadata changes. Only the current request may publish a preview or failure. Keep draft saving independent. Check playback of the repository MP4 through the real bridge, reuse and replacement, failed copy cleanup, stale completion and departure. Re-run affected Swift and app checks.

FP-910 through FP-918 are **Verified** on 8b0320a plus working changes. All 605 Swift groups, 135 Rust integration tests, nine Rust unit tests and the playlist probe passed. The signed app, packaged helper comparisons, record links and whitespace checks passed. The review records the initial build and test failures, the playback probe that changed the staging design, the tested source versions and the limits of the controlled renderer checks. No scoped repair remains open.
