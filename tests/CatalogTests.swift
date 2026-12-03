import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) throws {
    if !condition {
        throw TestFailure(description: "\(file):\(line): \(message)")
    }
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String = "",
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if actual != expected {
        let prefix = message.isEmpty ? "" : "\(message): "
        throw TestFailure(description: "\(file):\(line): \(prefix)expected \(expected), got \(actual)")
    }
}

func makeHTTPResponse(url: URL, status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
}

func decodeVideo(
    platform: String,
    postId: String,
    handle: String,
    title: String = "Sample Video",
    views: Int? = nil,
    likes: Int? = nil,
    publishedAt: Double? = nil
) throws -> Video {
    var obj: [String: Any] = [
        "platform": platform,
        "postId": postId,
        "creatorId": "creator-\(handle.lowercased())",
        "handle": handle,
        "title": title,
        "checkedAt": 1_700_000_000.0,
        "hashtags": ["asl"],
        "downloaded": false,
    ]
    if let views { obj["views"] = views }
    if let likes { obj["likes"] = likes }
    if let publishedAt { obj["publishedAt"] = publishedAt }
    let data = try JSONSerialization.data(withJSONObject: obj)
    return try JSONDecoder().decode(Video.self, from: data)
}

func decodeCreator(
    id: String,
    displayName: String,
    accounts: [(platform: String, handle: String, followers: Int?)],
    tracksContent: Bool = true,
    tracksAds: Bool = false
) throws -> Creator {
    let accountObjs: [[String: Any]] = accounts.map { acc in
        var dict: [String: Any] = ["platform": acc.platform, "handle": acc.handle]
        if let followers = acc.followers { dict["followerCount"] = followers }
        return dict
    }
    let obj: [String: Any] = [
        "id": id,
        "displayName": displayName,
        "trackContent": tracksContent,
        "trackAds": tracksAds,
        "accounts": accountObjs,
    ]
    let data = try JSONSerialization.data(withJSONObject: obj)
    return try JSONDecoder().decode(Creator.self, from: data)
}

actor AsyncGate {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Error>] = []

    func signalStartedAndWait() async throws {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter.resume() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                } else {
                    releaseWaiters.append(cont)
                }
            }
        } onCancel: {
            Task { await self.cancelAll() }
        }
    }

    func holdFirstCall() async throws {
        if !started { try await signalStartedAndWait() }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if started {
                cont.resume()
            } else {
                startWaiters.append(cont)
            }
        }
    }

    func releaseAll() {
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func cancelAll() {
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume(throwing: CancellationError()) }
    }
}

actor RecordingBox<T: Sendable> {
    var values: [T] = []
    func append(_ value: T) { values.append(value) }
    func snapshot() -> [T] { values }
}

@main
struct CatalogTests {
    static func main() async {
        let suites: [(String, @Sendable () async throws -> Void)] = [
            ("Dashboard feedback follows submitted work", testDashboardFeedbackControls),
            ("Dashboard tracking receipts reject stale delivery", testDashboardTrackingReceipts),
            ("Dashboard actions retain independent results", testDashboardIndependentFeedback),
            ("Dashboard departure preserves tracking and isolates reload warnings", testDashboardFeedbackDeparture),
            ("Dashboard favorite controls preserve submitted scope", testDashboardFavoriteScope),
            ("Dashboard analysis survives empty filters", testDashboardAnalysisFilters),
            ("Dashboard final save survives Stop", testDashboardFinalSave),
            ("Dashboard freezes eligible analysis targets and retires delivery", testDashboardAnalysisLifetime),
            ("Dashboard batch controls exclude competing work", testDashboardBatchControls),
            ("Dashboard analysis admission, stop and restart", testDashboardAnalysisAdmission),
            ("Dashboard comment receipts and stale delivery", testDashboardCommentAdmission),
            ("Dashboard departure preserves submitted saves", testDashboardBatchDeparture),
            ("Favorite survives failed reload", testFavoriteRecovery),
            ("Favorite rejection, lost reply and conflicting snapshot", testFavoriteOutcomes),
            ("Concurrent favorites and stale reads", testFavoriteOrdering),
            ("Cancelled favorite waiter and missing snapshot row", testFavoriteCancelledWaiter),
            ("VoC quotation evidence", testVoCQuotes),
            ("Distinct VoC rows", testVoCDistinctLines),
            ("VoC fallback boundaries", testVoCFallback),
            ("VoC saved sample replay", testVoCSavedSample),
            ("VoC current evidence", testVoCCurrentEvidence),
            ("Comment commit before failed refresh", testCommentRefreshFailure),
            ("VoC effect demand", testVoCDemand),
            ("Comment endpoint agreement", testCommentEndpointAgreement),
            ("Comment document locations", testCommentDocumentLocations),
            ("Duplicate comment evidence", testDuplicateCommentEvidence),
            ("Comment envelope status", testCommentEnvelopeStatus),
            ("Comment detail ownership", testCommentDetailOwnership),
            ("Comment author evidence", testCommentAuthorEvidence),
            ("Comment JSON fallback", testCommentJSONFallback),
            ("Nested rendered comments", testNestedRenderedComments),
            ("Comment document agreement", testCommentDocumentAgreement),
            ("Owner conflicts without measurements", testOwnerOnlyDispute),
            ("Watch action identity", testWatchActionIdentity),
            ("Primary action agreement", testPrimaryActionAgreement),
            ("Accessible like counts", testAccessibleLikes),
            ("Document title agreement", testDocumentTitles),
            ("Terminal title suffix", testTitleSuffix),
            ("Strict player publication dates", testPlayerDates),
            ("Publication and upload precedence", testPlayerDatePrecedence),
            ("Player observation cutoff", testPlayerCutoff),
            ("Microformat duration and ranking retention", testMicroformatRanking),
            ("Relative player profiles", testPlayerProfiles),
            ("Standalone document identity", testStandaloneIdentity),
            ("Unique watch destinations", testUniqueWatch),
            ("Fallback discovery replay", testFallbackReplay),
            ("Rejected discovery identities", testRejectedDiscovery),
            ("Mixed duration overlays", testMixedDurations),
            ("Malformed primary rank and SQLite retention", testMalformedRank),
            ("Agreed primary pagination", testAgreedPagination),
            ("Failed search responses", testFailedSearch),
            ("Complete renderer text", testCompleteRendererText),
            ("Standalone Shorts counts preserve disclosures", testStandaloneShortCount),
            ("Owner destination agreement", testOwnerDestinations),
            ("Search cancellation boundaries", testSearchCancellation),
            ("Primary assignment agreement", testPrimaryAgreement),
            ("Decimal search counts and exact follower estimates", testDecimalSearchCounts),
            ("TikTok Markdown metric units", testMarkdownMetricUnits),
            ("TikTok rendered field ownership", testRenderedMetricUnits),
            ("Shorts accessibility measurements", testShortsAccessibleMeasurements),
            ("Relative publication tokens", testRelativeSearchTokens),
            ("Duplicate discovery evidence and replay", testDiscoveryDuplicateEvidence),
            ("Independent Short owner and format", testIndependentShortOwner),
            ("Rendered link measurement agreement", testRenderedLinkMeasurements),
            ("Linked channel identity and metadata", testLinkedChannelEvidence),
            ("YouTube view count alternatives", testYouTubeViewAlternatives),
            ("Rising Feed scrolls beyond sixty signals", testRisingScrollExtent),
            ("Rising inspection retains the current source across reloads", testRisingGalleryVisit),
            ("Rising topics open the same platform and source", testRisingTopicVisit),
            ("Stored and scoped view changes use the same evidence", testConsistentViewChanges),
            ("Rising velocity follows the view measurement", testRisingVelocityMeasurementTime),
            ("Like rate lift and fence compare exact ratios", testExactRateBreakouts),
            ("Post and creator breakouts include the exact rate threshold", testRateBreakoutConsumers),
            ("Platform search matches creators beyond the first ten", testExplorerCreatorLookupBeyondLeaderboard),
            ("Creator tabs and rows use the same available selection", testCreatorTabAvailability),
            ("Creator counts and breakout peers share the recency cutoff", testDashboardCreatorRecencySnapshot),
            ("Explorer count signals and rates use their own measurements", testExplorerBreakoutMeasurementSources),
            ("Saved creator and suggestion sources remain selectable without videos", testMetadataOnlyNicheSources),
            ("Unattributed views stay in the scorecard without inventing a creator", testUnattributedScorecardViews),
            ("Concentration bands use exact shares and documented boundaries", testScorecardConcentrationBoundaries),
            ("Creator totals and paired signals exclude invalid measurements", testCreatorMeasuredCounts),
            ("Creator breakout badges survive reorderings", testCreatorBreakoutOrder),
            ("Count breakouts use exact lift and Tukey boundaries", testExactCountBreakouts),
            ("Scorecard maximum requires measured views", testScorecardMeasuredMaximum),
            ("Scorecard links carry the row source and format", testScorecardDashboardVisit),
            ("Dashboard opens the account and format shown on the scorecard", testScorecardDashboardPresentation),
            ("Scorecard highlights are independent of row order", testScorecardHighlightOrder),
            ("Scorecard uses scoped recorded formats", testScorecardRecordedFormats),
            ("Exact median ordering and export", testExactMedianReach),
            ("Hook comparisons retain half views", testExactHookComparisons),
            ("Hook baselines include the full slice", testOrderedHookSample),
            ("Breakout ordering across catalog consumers", testExactBreakoutOrdering),
            ("Count and paired-rate lift comparisons", testMixedBreakoutLift),
            ("Quantile index bounds and demand", testQuantileDemand),
            ("Scorecard CSV identifies the source of each measurement", testScorecardExportSource),
            ("Batch imports preserve observation time across delay and replay", testBatchObservationInstants),
            ("Batch readers validate the YouTube response identity", testYouTubeBatchResponseIdentity),
            ("Only verified empty searches acknowledge a batch", testBatchEmptySearchEvidence),
            ("Batch import keeps collection and write warnings", testBatchCombinedWarnings),
            ("Batch momentum compares one research account", testBatchGainsUseOneAccount),
            ("Foreground and quiet activity survive either completion order", testOverlappingBatchActivity),
            ("Initial reload retains foreground command ownership", testForegroundAdmissionDuringInitialReload),
            ("Batch writers reject a replaced topic", testBatchRevisionAtWrite),
            ("Batch dispatch requires its assigned research profile", testBatchSessionAdmission),
            ("Batch follower fallback uses the submitted service and eligible accounts", testBatchFollowerRouting),
            ("Startup admits a due batch after both prerequisites", testBatchStartupReadiness),
            ("Follower batches require each eligible account", testBatchFollowerCompletion),
            ("Batch schedule preferences and elapsed boundaries", testBatchSchedulePreferences),
            ("Manual and quiet success publish one refresh date", testBatchRefreshPublication),
            ("Quiet refresh requires each kept topic revision", testBatchTopicRevisions),
            ("Unranked batches preserve collection outcomes", testUnrankedBatchCollection),
            ("Stat session stays bound to the dispatched request", testStatSessionAtDispatch),
            ("Named downloads use private credential snapshots", testDownloadCredentialSnapshot),
            ("Late health replies respect the selected credential", testCredentialHealthHandoff),
            ("TikTok search distinguishes login walls from empty rankings", testTikTokLoginWallEvidence),
            ("Assignment labels describe routing metadata", testAssignmentLabelsUseMetadata),
            ("Cookie fields retain their individual meaning", testCookieFieldAdmission),
            ("TikTok follower lookup requires the selected login", testFollowerRequestLoginAdmission),
            ("Unreadable profiles retain the account draft", testUnreadableProfileListRetainsDraft),
            ("Profile commands preserve intervening changes", testProfileCommandsUseCurrentRecord),
            ("Profile deletion prepares assignments and default", testProfileDeletionPreparesAllChanges),
            ("Account menus reject removed and wrong-platform profiles", testMenuRejectsUnavailableProfile),
            ("New account names preserve observation identity", testProfileNamesRespectCatalogScope),
            ("Cookie import keeps the selected path", testProfileImportPreservesExactPath),
            ("Sign-in and import require a usable search login", testCaptureAndImportRequireSearchLogin),
            ("WebKit capture admits one live read", testLoginReadLifetime),
            ("WebKit hands a validated login to the current profile", testWebKitCookieCaptureHandoff),
            ("Cookie publication preserves private mode and failures", testPrivateCookiePublication),
            ("Legacy profile IDs have distinct cookie files", testLegacyProfileCookieFileIdentity),
            ("Assignment display and execution share a profile choice", testAssignmentPresentationAndCredentialDemand),
            ("Assignment keys retain leading combining marks", testAssignmentKeyRoundTrips),
            ("Confirmed deletion keeps the presented topic", testCapturedTopicDeletion),
            ("Invalid assignment maps survive edits", testRejectedAssignmentPreservesPreferences),
            ("Dashboard suggestions belong to the selected topic and session", testDashboardSuggestionOwnership),
            ("Historical account data survives sign-out", testHistoricalScopeAfterSignOut),
            ("Catalog arguments preserve exact UTF-8 and large inputs", testCatalogArgumentRoundTrip),
            ("Manual metadata preserves spelling corrections", testManualObservationTextSpelling),
            ("Ad tag acknowledgements compare exact text", testAdTagExactAcknowledgement),
            ("Ad tag drafts use persisted whitespace rules", testAdTagUnicodeWhitespace),
            ("Manual posting dates compare at stored precision", testManualObservationDatePrecision),
            ("Manual account labels match the stored scopes", testDistinctManualAccountLabels),
            ("Manual topics retain independent state and membership", testDistinctManualTopics),
            ("Outreach notes and contact subjects preserve UTF-8", testOutreachTextRoundTrip),
            ("CRM edits acknowledge the exact saved spelling", testOutreachDraftExactSpelling),
            ("Rejected CRM notes retain a zero-width-space suffix", testOutreachDraftRejectedSuffix),
            ("Padding-only CRM edits preserve intervening writes", testOutreachPaddingPreservesConcurrentNote),
            ("Keyword editor retains rejected drafts", testTriggerDraftRetry),
            ("Keyword writes distinguish save from refresh", testTriggerWriteOutcomes),
            ("Keyword feedback belongs to its topic", testTriggerTopicCompletion),
            ("Keyword rows preserve stored identity", testTriggerRowIdentity),
            ("Opportunity phrase length counts characters", testTriggerPhraseAdmission),
            ("Empty dashboards expose their topic rules", testEmptyTopicTriggerEditor),
            ("Manual observation survives a failed refresh", testManualObservationRefreshFailure),
            ("Manual counts preserve intervening metadata", testManualObservationMetadataChanges),
            ("Manual hashtag edits round-trip structured names", testManualObservationHashtagRoundTrip),
            ("Manual observation preserves publication warnings", testManualObservationPublication),
            ("Manual counts use the observed session", testManualObservationSessions),
            ("Blank manual titles preserve measured captions", testManualObservationBlankTitle),
            ("Creator tracking survives account reassignment", testCreatorTrackingAfterAccountRelink),
            ("Manual account checks preserve tracking", testManualCheckPreservesTracking),
            ("Independent tracking choices compose", testIndependentCreatorTrackingChoices),
            ("CRM writes distinguish refresh and publication warnings", testCRMPostCommitWarnings),
            ("Unresolved owners cannot start tracking", testUnresolvedTrackingAdmission),
            ("Account forms retain rejected submissions", testCreatorAccountFormRecovery),
            ("Contact commit survives failed refresh", testContactCommitAfterCopy),
            ("Generated movie labels and independent post annotations", testBatchAnalysisAnnotations),
            ("Outreach uses observed titles", testOutreachObservedTitles),
            ("Outreach uses specific hook evidence", testOutreachSpecificHooks),
            ("Refinement expires before a late model reply", testOutreachDeadline),
            ("Outreach enforces the completion cutoff with a delayed timer", testPitchCompletionCutoff),
            ("Outreach edits preserve exact wording and product spelling", testPitchSpelling),
            ("Copy feedback belongs to one operation and message", testPitchCopyFeedback),
            ("Linked outreach retains the selected recipient and contact target", testPitchSnapshot),
            ("Shared placeholder posts cannot supply outreach evidence", testPitchUnknownOwners),
            ("Pitch subjects, edits and model attribution", testPitchRefinement),
            ("Outreach references facts without claiming a viewing", testPitchReferences),
            ("Movie revisions guard inference and tag writes", testCreativeMovieRevisionGuards),
            ("Same-path replacement and lesson recovery", testCreativeMovieRevisionPublication),
            ("Linked movie revisions and legacy saved analysis", testCreativeMovieRevisionCompatibility),
            ("Opening frame times and bounded OCR", testCreativeOpeningFrames),
            ("Fallback categories and literal CTA evidence", testCreativeFallbackEvidence),
            ("Timed speech in creative summaries", testCreativeTimedSpeech),
            ("Creative analysis media prerequisites", testCreativeMediaPrerequisites),
            ("Creative evidence cancellation boundaries", testCreativeCancellationBoundaries),
            ("Lesson ownership fields and legacy omissions", testCreativeLessonOwnershipFields),
            ("Current creative analysis after a wait", testCreativeBatchCurrentEvidence),
            ("Cancelled batch analysis cannot tag the movie", testCreativeBatchCancellationBeforeSave),
            ("Mixed lesson and analysis batch ordering", testCreativeBatchRankingAndLimit),
            ("Creative analysis save receipts", testCreativeSaveReceipts),
            ("Analysis attachment path and relink preconditions", testCreativeAttachmentPreconditions),
            ("Hook Bank entity selection follows the topic leaderboard", testHookBankEntitySelection),
            ("Topic exports retain customer quote attribution", testHookBankQuoteAttribution),
            ("Creator searches accept displayed handles", testHookBankCreatorSearch),
            ("Hook Bank topic choices survive refresh", testHookBankTopicChoices),
            ("Repeated copy and export confirmations", testHookBankFeedbackExpiry),
            ("Hook Bank copy follows the pasteboard result", testHookBankCopyReceipt),
            ("Hook Bank category counts follow active filters", testHookBankCategoryCounts),
            ("Hook types resolve against the scoped picker", testHookBankTypeSelection),
            ("Hook rows admit and search resolved creative tags", testHookBankRowEvidence),
            ("Hook Teasers contain usable copy", testHookBankTeaserCopy),
            ("Hook and quote Teasers retain the research topic", testHookBankTeaserTopic),
            ("Hook and quote rank survives input permutations", testHookBankRowRanking),
            ("Hook Bank distinguishes missing and filtered evidence", testHookBankEmptyResults),
            ("Research export save, cancellation and failure", testResearchSaveOutcomes),
            ("Exact scorecard medians and measured ad shares", testResearchScorecardCSV),
            ("CSV preserves delimiters with combining marks", testResearchCSVCombiningMarks),
            ("Markdown preserves code spans with combining marks", testResearchMarkdownCombiningMarks),
            ("Research Markdown preserves rows and literal text", testResearchMarkdownStructure),
            ("Research comment accounting", testIgnoredResearchComments),
            ("Topic membership and custom opportunity rules", testResearchTopicSignals),
            ("Inspector and traffic share dated view measurements", testSharedViewMeasurements),
            ("Traffic totals are independent of input order", testTrafficExactTotals),
            ("Dashboard windows and briefs share the scoped topic", testDashboardTopicSnapshot),
            ("Dashboard explains empty windows and retains suggestions", testDashboardEmptyReasons),
            ("Traffic respects recorded topic formats", testTrafficRecordedFormat),
            ("Follower comparisons retain exact evidence", testExactFollowerReach),
            ("Explorer ranks known publication dates first", testExplorerPublicationOrder),
            ("Like rate thresholds and list order use paired counts", testExactLikeDecisions),
            ("Dashboard report identifies the evidence selection", testDashboardReportContext),
            ("Dashboard sections share their recency boundary", testDashboardCohortBoundary),
            ("Dashboard creator coverage excludes unresolved owners", testDashboardKnownCreators),
            ("Dashboard metrics preserve independently valid measurements", testDashboardMeasurementAdmission),
            ("Dashboard opportunity filters follow available entities", testDashboardOpportunitySelection),
            ("Dashboard follower targets admit only fetchable handles", testDashboardFollowerTargets),
            ("Dashboard newest order distinguishes absent dates from the epoch", testDashboardDatedOrdering),
            ("Dashboard export uses one recency cutoff", testDashboardExportCohort),
            ("Publication ages and lookback endpoints", testDashboardRecency),
            ("Daily rate and signed momentum rankings", testDashboardRanks),
            ("Follower ratios with zero and missing measurements", testZeroRatios),
            ("Scorecard reach requires a measured format", testScorecardReachHighlight),
            ("Creator badges agree with ranking lift", testCreatorLift),
            ("Discovered copy follows catalog replacements", testDiscoveredCopyReplacement),
            ("Discovered copy filters before source limits", testDiscoveredCopyCutoffs),
            ("Discovered copy ties retain their order", testDiscoveredCopyTieOrder),
            ("Auto-Draft picks distinct script points", testDistinctDraftPoints),
            ("Draft hooks preserve usable annotation evidence", testDraftHookEvidence),
            ("Auto-Draft labels the selected niche", testDraftTopicAttribution),
            ("Paragraph and multiline lists preserve point markers", testParagraphPointMarkers),
            ("Point delimiters preserve script text", testPointDelimiterText),
            ("Closing CTA cues match complete words", testClosingCTACues),
            ("Storyboard keywords retain Unicode source words", testSourceKeywordWords),
            ("Preview and export highlight the source headline", testSourceKeywordHTML),
            ("Headline separators preserve embedded colons", testHeadlineColonContext),
            ("Editing directives match words and preserve the presets", testEditDirectiveWords),
            ("Excluded edit effects stay out of the composition", testEditDirectiveNegation),
            ("Numeric seconds agree across the composition", testEditNumericSeconds),
            ("Duration phrases follow prompt order and context", testEditDurationContext),
            ("Recorded word intervals are clipped and ordered", testRecordedWordTimeline),
            ("Speech anchors match complete keyword phrases", testSpokenKeywordAnchors),
            ("Anchored beats share a transition", testAnchoredBeatPartition),
            ("Caption playback follows speech through seeks", testCaptionPlaybackTiming),
            ("Player owns a single animation frame", testSinglePlaybackLoop),
            ("Playback starts and replays at exact boundaries", testPlaybackEndpoints),
            ("Both seek controls synchronize shorter footage", testPlayerMediaSeeks),
            ("Ended footage hands its final time to the composition", testEndedMediaClock),
            ("Only current media failures stop playback", testPlayerFailureOwnership),
            ("Subtitle colors follow their card surfaces", testSubtitleSurfaces),
            ("Preview failures retire transport until retry", testPreviewFailureRecovery),
            ("Overlapping previews retain independent documents and media", testPreviewFileOwnership),
            ("Preview preparation reuses current footage and rejects stale work", testPreviewPreparation),
            ("Rendering requires the submitted directory and exact copy", testRenderSnapshotIdentity),
            ("Preview readiness belongs to the loaded document", testStagePlaybackOwnership),
            ("Video timecodes carry across minutes", testVideoTimecodeCarry),
            ("Model beat counts fit the storyboard timeline", testRefinementBeatCounts),
            ("Model roles and numbered graphics agree", testRefinementRoles),
            ("Incomplete model copy retains the script board", testRefinementCopy),
            ("Model emphasis matches whole headline words", testRefinementEmphasis),
            ("Point labels preserve model integers in export", testRefinementPointLabels),
            ("Teaser handoff owns its topic, footage and speech", testSeedContentOwnership),
            ("Incoming teaser survives reopening and immediate export", testSeedDraftPublication),
            ("Beat edits target their originating composition and row", testBeatEditIdentity),
            ("Edited keyword cues survive saving and export", testEditedKeywordCues),
            ("Every beat row can add, clear and re-enter a subtitle", testBeatSubtitleField),
            ("Timeline point badges match rendered point numbers", testTimelinePointBadges),
            ("Inspecting or leaving consumes the latest pending edit", testPendingBeatPublication),
            ("Beat fields retain edits across immediate focus loss", testBeatFieldFocusLoss),
            ("Published storyboard and HTML use stable JSON", testStableStoryboardPublication),
            ("Literal markup in captions survives WebKit parsing", testLiteralHTMLCaptions),
            ("Published video URLs resolve to the selected bytes", testPublishedAssetURLs),
            ("Disabled captions omit the unused word timeline", testCaptionDataDemand),
            ("Equivalent movie references produce the same document", testEquivalentMediaReferences),
            ("Caption nodes survive frames within a word", testCaptionDOMTransitions),
            ("Preview and export agree on attached file availability", testAttachmentAdmission),
            ("Speech draft restoration across durations", testSpeechDraftRestoration),
            ("Spoken intervals stay inside the composition", testClipSpeechIntervals),
            ("Finder actions belong to their success", testCreatorSuccessArtifact),
            ("Cancellation retains batch acknowledgements", testCommittedBatchCancellation),
            ("Reload failures retain committed counts", testCommittedReloadFailure),
            ("Replacement quiet refresh owns its effects", testQuietRefreshReplacement),
            ("Render preparation respects cancellation and export contention", testRenderPreparation),
            ("Renderer discovery follows executable search order", testRendererLookup),
            ("Render publication requires playable video", testRenderArtifactAdmission),
            ("Renderer failures retain bounded final diagnostics", testRenderDiagnostics),
            ("Renderer workers and inherited writers respect operation lifetime", testRenderWorkerLifetime),
            ("Render cancellation before launch and publication", testRenderCancellationBoundaries),
            ("Bounded follower and comment acknowledgements", testBoundedSaveCounts),
            ("Observed zero followers survive refresh", testFollowerZeroRefresh),
            ("Channel discovery preserves subscriber units", testChannelCountUnits),
            ("Quiet refresh loses eligibility on topic deletion", testDeletedRefresh),
            ("Dashboard inspection and downloads use current scoped data", testDashboardPostResolution),
            ("Creative tag pickers preserve custom choices", testAdTagPickerChoices),
            ("Tag refresh preserves field ownership", testAdTagFieldOwnership),
            ("Unchanged creative tags have no pending write", testAdTagNoChange),
            ("Creative tag text survives the CLI and catalog reload", testAdTagLiteralValues),
            ("Post actions round-trip a leading dash in the YouTube ID", testLiteralCatalogPostActions),
            ("Option-like topic names survive state changes and deletion", testLiteralCatalogTopic),
            ("Option-like keywords survive addition and removal", testLiteralCatalogKeywords),
            ("Download options reach the cookie reader and cached movie", testLiteralCatalogDownload),
            ("Creator controls round-trip dash-prefixed handles", testLiteralCatalogAccounts),
            ("Playlist import returns the URL error for option-like input", testLiteralPlaylistInput),
            ("Gallery movie commands preserve post and credential identity", testGalleryMovieCommand),
            ("Gallery movie saves survive export and reload warnings", testGalleryDownloadWarnings),
            ("Dismissing the download picker settles the inspector and stops analysis", testGalleryPickerDismissal),
            ("Batch analysis keeps download warnings and reports skipped posts", testBatchDownloadWarnings),
            ("Ad batches freeze submitted topics and credentials", testSubmittedAdBatch),
            ("A pasted URL uses its submitted topic and waits for admission", testAdURLAdmissionAndRouting),
            ("Ad sign-in recovery follows the requested platform and profile", testAdURLRecoveryAndCredentials),
            ("Ad downloads validate the requested post before credentials", testAdPostAdmission),
            ("Cancelled ad downloads stop dispatch and late row callbacks", testCancelledAdDownloadEffects),
            ("Ad download receipts preserve saves through export and refresh warnings", testAdDownloadReceipts),
            ("Ad brand and format choices track the rows they admit", testAdBrowseTagChoices),
            ("Ad rankings and default brief sources survive reordering", testAdBrowseRankings),
            ("Attaching a movie prunes checked downloads but preserves inspection", testAdBrowseDownloadEligibility),
            ("Ad rows and briefs share one topic cohort analysis", testAdBrowseCohortReuse),
            ("Ad empty states distinguish filters, source and evidence", testAdBrowseEmptyReasons),
            ("Opening an ad topic selects a source with matching ads", testAdBrowseTopicSource),
            ("Ad session selections follow the displayed platform", testAdBrowseActiveSessions),
            ("Ad cookie picker identifies the editable fallback file", testAdBrowseCookieFile),
            ("Ad save acknowledgements preserve later edits", testAdSaveAcknowledgement),
            ("Export rejects a directory attachment", testDirectoryAttachment),
            ("Case-only project rename and owner collision", testExportFolderCase),
            ("Detached footage stays with its original render", testRenderedExport),
            ("Brief expiry and cancellation settle before a late reply", testBriefSettlement),
            ("Brief response validation preserves usable drafts", testBriefResponseChecks),
            ("Brief copy and export follow the displayed revision", testBriefActions),
            ("Brief comment sampling stops at four eligible texts", testBriefCommentDemand),
            ("Enhanced briefs identify the submitted references", testBriefAttribution),
            ("Deconstruction quotes only observed calls to action", testAnalysisQuotes),
            ("Deconstruction uses timed opening evidence for mentions", testAnalysisTiming),
            ("Incomplete deconstruction falls back before publication", testAnalysisResponseChecks),
            ("Brief prompt distinguishes unknown and zero counts", testBriefCountEvidence),
            ("Mixed brief prompt samples both formats", testMixedBriefPrompt),
            ("Explorer and dashboard use saved brief annotations", testBriefAnnotations),
            ("Brief infers production format from references", testBriefFormatInference),
            ("Brief availability follows visible candidates", testVisibleBriefCandidates),
            ("Missing CTA stays absent from brief evidence", testMissingBriefCTA),
            ("Mixed brief keeps both reference creators", testMixedBriefAttribution),
            ("Export folder gaps and unknown source extensions", testExportAfterCollisionMoves),
            ("Topic deletion follows older state writes", testOrderedTopicDeletion),
            ("Creator pipeline search, stage counts and ranking", testPipelineRowsAndFilters),
            ("Creator pipeline follower estimate chronology", testPipelineFollowerEstimates),
            ("Creator CRM per-account statistics", testCreatorAccountStats),
            ("Independent outreach writes and contact retries", testCreatorOutreachWrites),
            ("Copy before marking contacted", testOutreachCopyPrerequisites),
            ("Unknown catalog ranks in results and sync", testMissingCatalogRank),
            ("External results keep search rank", testExternalResultRank),
            ("Stable window and dashboard cutoff", testResultCutoffOrder),
            ("Result windows survive format conflicts", testResultWindowProvenance),
            ("Brief choices honor platform, window and eligibility", testBriefCandidateWindows),
            ("Combined brief reserves overlapping posts for scarce windows", testOverlappingBriefReferences),
            ("Combined brief fills all feasible slots across bounded memberships", testMixedBriefAllocationBounds),
            ("Dashboard brief quotes the requested format's comment cohort", testDashboardBriefOpportunityCohorts),
            ("Niche synthesis keeps platform and organic evidence", testNicheSynthesisEvidence),
            ("Explorer retains analysis across thumbnail reloads", testAnalysisSurvivesThumbnailReload),
            ("Niche synthesis reports counts from the rate observation", testSynthesisUsesPairedCounts),
            ("Failed search refresh retains the visible analysis", testFailedSearchRefreshRetainsAnalysis),
            ("Analysis tracks the displayed creator spelling", testAnalysisUsesDisplayedCreator),
            ("Explorer invalidates analysis when its evidence changes", testExplorerAnalysisInputChanges),
            ("Explorer actions use visible selections", testExplorerVisibleSelections),
            ("Explorer query chooses a populated window", testExplorerPreferredQueryWindow),
            ("Explorer computes signals from the full cohort once", testExplorerOutlierEvaluation),
            ("Explorer title follows the effective source filter", testExplorerSourceTitle),
            ("Explorer cancellation precedes dependent effects", testExplorerPrestartCancellation),
            ("Explorer tracking retains operation admission", testExplorerTrackingAdmission),
            ("Related searches start after query preparation", testRelatedQueryHandoff),
            ("Import reports acknowledged selections", testExplorerImportAcknowledgements),
            ("Tracking cannot displace a committed Explorer import", testExplorerCommittedImport),
            ("Explorer import admission, cancellation and visit ownership", testExplorerImportLifetime),
            ("Explorer reconciles lost replies and preserves reload warnings", testExplorerImportRecovery),
            ("Scrape summary includes committed metadata", testExplorerScrapeSummary),
            ("Explorer writes retain full captions", testExplorerCaptionPersistence),
            ("Stat sync retains counts and post-save issues", testStatSyncCommittedCounts),
            ("Alexandria decodes usable structured hashtags before fallback", testStructuredSearchHashtags),
            ("Explorer and dashboard agree on organic hashtag counts", testOrganicHashtagCounts),
            ("Structured disclosure spellings respect ad overrides", testStructuredHashtagDisclosures),
            ("Generated related searches need organic evidence", testRelatedSearchEvidence),
            ("Organic hashtag selection opens the counted cohort", testOrganicHashtagSelection),
            ("Structured Short tags select the expected catalog window", testStructuredShortMarkers),
            ("Local TikTok hashtag evidence survives mixed metadata", testLocalHashtagEvidence),
            ("Alexandria retains usable creator and caption aliases", testAlexandriaTextEvidence),
            ("Alexandria envelopes preserve service failures", testAlexandriaEnvelopeFailures),
            ("Alexandria distinguishes missing and empty result lists", testAlexandriaResultLists),
            ("Alexandria uses the first valid post identity", testAlexandriaPostIDs),
            ("Alexandria validates publication evidence at receipt", testAlexandriaPublicationDates),
            ("Alexandria destinations agree with post identity", testAlexandriaPostDestinations),
            ("Alexandria presents results from its queried platform", testAlexandriaResultPlatform),
            ("Alexandria index totals follow the results wrapper", testAlexandriaIndexTotals),
            ("Connection saves preserve environment overrides and defaults", testFirecrawlOverrideEdits),
            ("Untouched connection keys survive rotation and clear", testFirecrawlCredentialEdits),
            ("Firecrawl URL admission agrees across all connection paths", testFirecrawlEndpointValidation),
            ("Service authentication stays independent of page sessions", testFirecrawlRequestCredentials),
            ("Health follows the changed local service URL", testFirecrawlEndpointHealth),
            ("Only rejected scrape actions trigger a fallback", testFirecrawlActionFallback),
            ("Connection edits commit after key operations succeed", testExplorerConnectionCommit),
            ("Rank inspector selects one matching history", testRankInspectorSelection),
            ("Rank history availability and membership status", testRankInspectorStatus),
            ("Rank observation identity and boundaries", testRankObservationBoundaries),
            ("Rank summary positions and movement bounds", testRankSummaryBoundaries),
            ("Mixed legacy rows isolate source totals", testLegacySessionTotals),
            ("Scoped series and ranks without a session index", testSessionSeriesWithoutIndex),
            ("Source picker counts matching observations", testPickerCountsByObservation),
            ("Source selection survives catalog reloads", testPickerSelectionAfterReload),
            ("Own DB rows, inspection and refresh share one source", testOwnDBResultLibrary),
            ("Own DB context change invalidates analysis and selection", testOwnDBAnalysisReset),
            ("Niche Explorer preserves source rank through platform filtering", testNichePlatformRanks),
            ("Signed compact metric labels and numeric boundaries", testSignedMetricLabels),
            ("View history dates and simultaneous observations", testViewHistoryDates),
            ("View history count boundaries and empty states", testViewHistoryMeasurements),
            ("Batch view gains and stable top five", testBatchViewGainRanking),
            ("Outreach featured post order and ownership", testOutreachPostOrder),
            ("Outreach pitch evidence from one account and post", testOutreachAttribution),
            ("Outreach without a handle or titled post", testOutreachMissingFacts),
            ("Outreach model prompt preserves unknown metrics", testOutreachPrompt),
            ("Outreach settings preserve customized drafts", testOutreachSettings),
            ("Outreach model response validation", testOutreachResponse),
            ("Outreach refinement cancellation and copy", testOutreachCancellation),
            ("Delayed topic navigation belongs to its initiating visit", testDelayedTopicNavigation),
            ("Explorer navigation applies the initiating topic", testExplorerNavigationTopic),
            ("Deletion cleans references by catalog topic identity", testTopicDeletionReferences),
            ("Rejected and committed topic writes report distinct outcomes", testTopicWriteFailureOutcomes),
            ("Restoring an empty topic survives catalog reopening", testRestoredEmptyTopic),
            ("Persisted topics reach the palette and Archive without posts", testPalettePersistedTopics),
            ("Palette cutoff is stable across collation ties", testPaletteCollationTies),
            ("Explorer choices follow the published topic state", testExplorerTopicChoices),
            ("Command palette selection ownership", testCommandPaletteSelection),
            ("Command palette ranking, discovery and catalog reuse", testCommandPaletteSearch),
            ("Command palette and dashboard hashtag membership", testCommandPaletteHashtagCount),
            ("Rising Feed read cutoffs by source", testRisingFeedReadScopes),
            ("Rising Feed disclosure and expiry boundaries", testRisingFeedDisclosureWindow),
            ("Rising Feed deterministic ranking and filter counts", testRisingFeedRankAndFilters),
            ("Rising Feed paired engagement evidence", testRisingFeedMetricProvenance),
            ("Rising Feed topic cohorts and measurement times", testRisingFeedCohortAndEvidenceTimes),
            ("Rising Feed scoped projection arithmetic", testRisingFeedScopedArithmetic),
            ("Hook refinement deadline and retry", testHookDeadline),
            ("Hook prompt uses observed evidence", testHookPromptEvidence),
            ("Hook refinement coverage and cutoff", testHookCoverage),
            ("Opportunity previews expose the filtered tail", testOpportunityPreviews),
            ("Hook Bank searches independent fields and quote topics", testHookSearchFields),
            ("Hook Bank distinguishes empty opportunity outcomes", testOpportunityEmptyEvidence),
            ("Opportunity actions resolve the same catalog source", testOpportunitySources),
            ("Hook keywords and blank manual hints", testHookPatternWords),
            ("Hook pattern medians, ties and takeaways", testHookPatternMeasurements),
            ("Ranked hook samples and model assignment validation", testHookPatternSampleAndResponse),
            ("Hook refinement input and completion ownership", testHookPatternRefinementOwnership),
            ("Traffic metric evidence and breakout markers", testTrafficMetricEvidence),
            ("Matched traffic samples and ties", testMatchedTrafficSample),
            ("Dated view totals in partial histories", testTrafficObservationProvenance),
            ("Traffic calendar boundaries and publication eras", testTrafficCalendarBoundaries),
            ("Measured zeros in traffic bars", testTrafficZeroMeasurements),
            ("Creative tool results follow inspector selection", testCreativeToolSelection),
            ("Comment scrape page identity", testCommentPageIdentity),
            ("YouTube active endpoint owns comments", testCommentEndpointOwnership),
            ("Comment payload and rendered sources", testCommentDocumentSources),
            ("Malformed comment siblings and runs", testCommentMalformedSiblings),
            ("Comment source IDs survive replay", testNormalizedCommentIdentity),
            ("Exact comment like counts survive refresh", testExactCommentLikes),
            ("Rendered and structured quotations agree", testRenderedCommentText),
            ("Comment posts count acknowledged writes", testAcknowledgedCommentPosts),
            ("Comment batch retains displayed selection", testCapturedCommentSelection),
            ("Partial comment batch outcomes", testCommentCollectionOutcomes),
            ("Catalog and sidecar publication retry", testLessonPublicationRetry),
            ("Owned export destinations and obsolete assets", testExportOwnership),
            ("Export rollback and dangling preview links", testExportRollback),
            ("Topic writes and session health revisions", testCatalogRevisions),
            ("Niche Explorer cancellation and source changes", testExplorerRevision),
            ("Metadata replacement and list-specific empty evidence", testMetadataOutcomes),
            ("Conflicting player identities through discovery", testDisputedPlayerOwners),
            ("Frozen favorites across stats and quiet refresh", testAutomaticFavoriteWrites),
            ("Creative tag edits and stale deconstruction", testAdEdits),
            ("Comment provenance, identity and quote fidelity", testCommentFidelity),
            ("Research quotes, measured zeros and CSV line breaks", testReportFidelity),
            ("Outreach refinement preserves intervening edits", testOutreachEdits),
            ("Sidecar recording ownership", testLessonOwner),
            ("Follower response identity", testFollowerResponseIdentity),
            ("YouTube profile follower writes", testYouTubeProfileFollowerWrites),
            ("TikTok profile follower writes", testTikTokProfileFollowerWrites),
            ("Follower fallback cancellation", testFollowerFallbackCancellation),
            ("Exact follower labels", testExactFollowerLabels),
            ("Dashboard stats batch matches its missing count", testDashboardStatsBatch),
            ("Own DB stats batch follows visible order", testOwnDBStatsBatch),
            ("Watch response integrity before stat write", testWatchResponseBeforeStatWrite),
            ("Watch owner is a complete channel profile", testWatchOwnerProfileRoute),
            ("oEmbed response identifies the requested video", testOEmbedResponseIdentity),
            ("Follower pages require valid encoding", testFollowerResponseEncoding),
            ("Discovery counts use platform units", testDiscoveryFollowerUnits),
            ("Dashboard audience follows the selected session", testDashboardFollowerScope),
            ("Exact discovery counts survive catalog storage", testDiscoveryFollowerPrecision),
            ("Rendered creator counts require a measurement", testRenderedFollowerFields),
            ("YouTube primary creator replacement", testYouTubePrimaryCreatorReplacement),
            ("YouTube rendered creator destinations", testYouTubeRenderedCreatorDestinations),
            ("YouTube creator card fields", testYouTubeCreatorCardFields),
            ("YouTube autocomplete document ownership", testYouTubeAutocompleteDocument),
            ("YouTube autocomplete cancellation", testYouTubeAutocompleteCancellation),
            ("YouTube search refinement replacement", testYouTubeSearchRefinementReplacement),
            ("TikTok metadata replacement evidence", testTikTokMetadataReplacementEvidence),
            ("TikTok creator row attribution", testTikTokCreatorRowAttribution),
            ("TikTok rendered metadata destinations", testTikTokRenderedMetadataDestinations),
            ("TikTok suggestion eligibility and order", testTikTokSuggestionEligibilityOrder),
            ("TikTok suggestion fallback cancellation", testTikTokSuggestionFallbackCancellation),
            ("TikTok nested ranking ownership", testTikTokNestedRankingOwnership),
            ("TikTok empty ranking provenance", testTikTokEmptyRankingProvenance),
            ("TikTok ranking list numeric agreement", testTikTokRankingListAgreement),
            ("TikTok original and related search outcomes", testTikTokRelatedWindowEvidence),
            ("TikTok scrape completion controls", testTikTokScrapeCompletionControls),
            ("Failed TikTok search preserves a ranking", testFailedTikTokRanking),
            ("Inert TikTok search scripts preserve a ranking", testInertTikTokRanking),
            ("YouTube card and player owner agreement", testCardPlayerOwnerAgreement),
            ("Duplicate TikTok rank evidence", testTikTokDuplicateRankFields),
            ("YouTube card link format agreement", testMixedRenderedDestinations),
            ("Equivalent TikTok details replay", testCanonicalTikTokDetails),
            ("TikTok caption replacement and sparse refresh", testTikTokDisclosureRefresh),
            ("TikTok detail response identity", testTikTokDetailResponseIdentity),
            ("TikTok discrete provider numbers", testTikTokDiscreteProviderNumbers),
            ("TikTok sparse identified details", testTikTokSparseIdentifiedDetails),
            ("TikTok structured hashtag observations", testTikTokStructuredHashtagObservations),
            ("TikTok complete detail transport", testTikTokCompleteDetailTransport),
            ("TikTok publication at observation time", testTikTokDetailPublicationTime),
            ("Versioned TikTok counts", testVersionedTikTokCounts),
            ("Active TikTok card metadata", testActiveTikTokCardMetadata),
            ("Zero and unknown TikTok card counts", testRenderedTikTokZero),
            ("TikTok Markdown count provenance", testTikTokMarkdownViewCount),
            ("View history across likes-only checks", testViewHistoryRetention),
            ("Creator totals after a sparse check", testCreatorLatestTotals),
            ("Creator like rates require paired posts", testCreatorRatePairs),
            ("Ranked TikTok script provenance", testTikTokScriptProvenance),
            ("Disputed TikTok ranked owner", testTikTokDisputedOwner),
            ("Momentum measurement time", testMomentumMeasurementTime),
            ("Rendered TikTok card boundaries", testRenderedTikTokCards),
            ("Split TikTok detail facts", testSplitTikTokDetails),
            ("Titles containing view counts", testTitleViewCount),
            ("Duplicate reel disclosure", testDuplicateReelCaption),
            ("TikTok calendar validity", testTikTokCalendarValidity),
            ("TikTok primary search rank and pruning", testTikTokPrimaryPruning),
            ("Ranked reel duration conflicts", testRankedReelDuration),
            ("TikTok detail identity", testTikTokDetailIdentity),
            ("Conflicting ranked creators", testRankedCreatorConflict),
            ("Independent totals and observation times", testIndependentTotals),
            ("Discovery keeps sparse history", testSparseDiscoveryHistory),
            ("Rendered title replay", testRenderedTitleReplay),
            ("Markdown captions and disclosure", testMarkdownCaptions),
            ("Markdown and raw destination validation", testMarkdownDestinations),
            ("Whole view count tokens", testWholeViewCount),
            ("Measured zero traffic", testZeroTraffic),
            ("Exact TikTok integer counts", testTikTokCountTypes),
            ("Adjacent TikTok Markdown cards", testAdjacentTikTokMarkdown),
            ("Watch document identity and pruning", testWatchDocumentIdentity),
            ("Discovery card ownership", testDiscoveryCardOwnership),
            ("Equivalent player title replay", testEquivalentPlayerTitleReplay),
            ("Conflicting discovery format", testConflictingDiscoveryFormat),
            ("Historical sparse ranking replay", testHistoricalSparseReplay),
            ("Clearing and preserving observed tags", testObservedTags),
            ("Traffic by observation day", testTrafficDays),
            ("Breakout cohorts with measured zeros", testMeasuredZeroCohort),
            ("Shorts ranking provenance, scoped legacy visibility and unread signals", testRankingAndSignalEvidence),
            ("Save counts across window and reload cancellation", testCommittedCancellation),
            ("Primary search rankings and discovery evidence", testPrimaryRankEvidence),
            ("Research session and watch measurement provenance", testWindowCredentials),
            ("Combined account ranks and failed refresh scheduling", testCombinedRanksAndFailedRefresh),
            ("Observation provenance, quiet refresh completion and cancellation", testMeasurementProvenanceAndRefresh),
            ("Research projections, exports and replacement footage", testReviewProjections),
            ("Cookie scoping and verified empty searches", testResearchCredentialsAndEmptyResults),
            ("Library publication order and partial batch failures", testPublicationOrderAndBatchFailures),
            ("DomainTypes value objects & case-insensitive lookup", testDomainTypes),
            ("AnalyticsCore & CohortOutlierDetector generics", testAnalyticsAndOutliers),
            ("AnalyticsCore scorecard opportunity scoring & creator aggregation", testScorecardAndCreatorAggregation),
            ("Unified parsers & CommentMiner with stub HTTP", testParsersAndCommentMiner),
            ("Watch page evidence boundaries", testWatchEvidenceBoundaries),
            ("Player evidence, window membership and pruning", testPlayerWindowMembership),
            ("Scrape timestamp payloads", testScrapeTimestampPayloads),
            ("Video stat enrichment, abbreviated dates & merge preservation", testVideoStatEnrichmentAndMerge),
            ("Persistence stores with isolated UserDefaults & injected Date", testPersistenceStores),
            ("FirecrawlHealthChecker & scrapers with stub HTTP", testScrapersAndHealthChecker),
            ("CatalogClient with stub CLICommandRunner", testCatalogClient),
            ("CatalogStore load state, legacy migration & background refresh", testCatalogStore),
            ("AdExplorerCoordinator status transitions & cancellation", testAdExplorerCoordinator),
            ("Gallery topic and hashtag changes", testGalleryPickerChanges),
            ("Playlist import distinguishes catalog and offline publication", testPlaylistImportPublication),
            ("Cancelled playlist import reconciles without navigation", testPlaylistImportCancellation),
            ("Playlist batch distinguishes saves, index warnings and reload failures", testPlaylistBatchOutcomes),
            ("Cancelled playlist batches reconcile attempted downloads", testPlaylistBatchCancellation),
            ("Gallery download eligibility after reload", testGalleryDownloadEligibility),
            ("Gallery prefixed and membership search", testGallerySearchEvidence),
            ("Gallery outlier demand and ordering", testGalleryOutlierDemand),
            ("GalleryFilter search, format pills, snapshots & download CLI args", testGalleryFilterSnapshotsAndDownload),
            ("FP totality, algebraic models, combinators & deterministic parsing", testFunctionalInvariantsAndCombinators),
            ("Comment opportunity filter & 3-source analyzer", testCommentOpportunityAnalyzer),
            ("Ranked opportunity quotes survive reordered evidence", testRankedOpportunityQuotes),
            ("Built-in opportunity phrase boundaries", testBuiltInOpportunityBoundaries),
            ("Opportunity trigger typography", testOpportunityTriggerTypography),
            ("Opportunity entity occurrences", testOpportunityEntityOccurrences),
            ("Complete opportunity entity tokens", testCompleteOpportunityEntityTokens),
            ("Usage mentions reach entity filters and creative briefs", testUsageMentionEvidence),
            ("Mention extraction respects email and punctuation boundaries", testMentionTokenBoundaries),
            ("Mention entity rollup, custom keywords, brief pain points & opportunity export", testOpportunitiesBriefsAndExporters),
            ("Rising Feed, BatchDeconstructionRunner & CreatorOutreachDrafter", testRisingFeedBatchDeconAndOutreach),
            ("BatchRefreshRunner happy path & momentum deltas", testBatchRefreshHappyPath),
            ("BatchRefreshRunner partial failure continues cleanly", testBatchRefreshPartialFailure),
            ("Window refresh account identity, rejected entries and observation time", testWindowRefreshEvidence),
            ("BatchRefreshRunner structured Task cancellation", testBatchRefreshCancellation),
            ("NicheExplorerCoordinator cancels stale analysis race", testNicheExplorerAnalysisCancellation),
            ("Top 100 windows, Top 50 partitioning, rank history & favorite freeze rules", testTop100WindowsPartitioningAndPagination),
            ("Account session storage, keyword routing & creator overrides", testAccountSessionRoutingAndCookieStorage),
            ("Scoped observations and Rising Feed momentum", testScopedMomentum),
            ("Video Creator speech, delayed edits and asset replacement", testVideoCreatorEffects),
            ("Video Creator preserves exact beat copy", testExactBeatCopy),
            ("Video Creator draft edits invalidate dependent work", testDraftEditAdmission),
            ("Video Creator saves individual authoring fields", testDraftFieldSaves),
            ("Video Creator speech cancellation and callback lifetime", testSpeechWait),
            ("Video Creator sync uses playable speech", testPlayableSpeech),
            ("Video Creator distinguishes speech failures", testSpeechFailures),
            ("Video Creator preview, auto-draft and clipboard ownership", testCreatorOperationOwnership),
            ("Video Creator source panel lifetime", testSourceChoiceLifetime),
            ("Video Creator catalog movie ordering", testSourceChoiceOrder),
            ("Video Creator HyperFrames prompt parser, storyboard & HTML compiler", testVideoCreatorHyperframesEngine),
        ]

        var passed = 0
        for (name, body) in suites {
            do {
                try await body()
                passed += 1
                print("PASS  \(name)")
            } catch {
                fputs("FAIL  \(name): \(error)\n", stderr)
                exit(1)
            }
        }
        print("All \(passed)/\(suites.count) Swift catalog tests passed.")
    }

    @MainActor
    private static func testRankingAndSignalEvidence() async throws {
        let ids = (1...100).map { String(format: "short%06d", $0) }
        func page(_ ids: [String]) throws -> String {
            let rows = ids.map { ["reelItemRenderer": ["videoId": $0]] }
            let data = try JSONSerialization.data(withJSONObject: ["contents": rows])
            return "<script>var ytInitialData = " + String(decoding: data, as: UTF8.self) + ";</script>"
        }
        let general = try page(ids)
        for count in [0, 2, 100] {
            let primary = try page(Array(ids.prefix(count)))
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids)) { request in
                let url = request.url!
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
                return (Data((query == "coffee #shorts" ? primary : general).utf8), makeHTTPResponse(url: url))
            }
            try expectEqual(scrape.posts.map(\.postId), Array(ids.prefix(count)))
            try expectEqual(scrape.isComplete, count == 100)
        }

        let firstID = "first000001"
        let first = ["shortsLockupViewModel": ["entityId": "shorts-shelf-item-" + firstID]]
        let reels = ids.map { ["reelItemRenderer": ["videoId": $0]] }
        func section(_ rows: [[String: [String: String]]]) -> [String: Any] {
            ["sectionListRenderer": ["contents": [["itemSectionRenderer": ["contents": rows]]]]]
        }
        for primaryOnly in [true, false] {
            let columns: [String: Any] = ["primaryContents": section(primaryOnly ? [first] + reels : [first]),
                                           "secondaryContents": section(reels)]
            let data = try JSONSerialization.data(withJSONObject: ["contents": ["twoColumnSearchResultsRenderer": columns]])
            let html = "<script>var ytInitialData = " + String(decoding: data, as: UTF8.self) + ";</script>"
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids + [firstID])) { request in
                (Data(html.utf8), makeHTTPResponse(url: request.url!))
            }
            try expectEqual(scrape.posts.map(\.postId), primaryOnly ? [firstID] + Array(ids.prefix(99)) : [firstID])
            try expectEqual(scrape.isComplete, primaryOnly)
        }
        for identifiable in [true, false] {
            let tap: [String: Any] = ["innertubeCommand": ["reelWatchEndpoint": ["videoId": firstID]]]
            let lockup: [String: Any] = ["shortsLockupViewModel": identifiable ? ["onTap": tap] : [:]]
            let rows: [[String: Any]] = [lockup] + reels
            let data = try JSONSerialization.data(withJSONObject: ["contents": rows])
            let html = "<script>var ytInitialData = " + String(decoding: data, as: UTF8.self) + ";</script>"
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids + [firstID])) { request in
                    (Data(html.utf8), makeHTTPResponse(url: request.url!))
                }
            try expectEqual(scrape.isComplete, identifiable)
            try expectEqual(scrape.posts.map(\.postId), identifiable ? [firstID] + Array(ids.prefix(99)) : [])
        }
        let generic = ["videoRenderer": ["videoId": firstID]]
        let command = ["innertubeCommand": ["reelWatchEndpoint": ["videoId": firstID]]]
        let modern: [String: Any] = ["lockupViewModel": [
            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": firstID,
            "rendererContext": ["commandContext": ["onTap": command]]]]
        let contextual: [String: Any] = ["videoWithContextRenderer": ["videoId": firstID,
            "navigationEndpoint": ["reelWatchEndpoint": ["videoId": firstID]]]]
        func webCard(_ destination: String) -> [String: Any] {
            ["videoWithContextRenderer": ["videoId": firstID, "navigationEndpoint": [
                "watchEndpoint": ["videoId": firstID],
                "commandMetadata": ["webCommandMetadata": ["url": destination]]]]]
        }
        let playlist: [String: Any] = ["playlistRenderer": ["playlistId": "PLsample",
            "videos": [["childVideoRenderer": ["navigationEndpoint": ["watchEndpoint": ["videoId": firstID]]]]]]]
        func playlistLockup(preview: Bool) -> [String: Any] {
            let endpoint = preview ? ["playlistId": "PLsample", "videoId": firstID] : ["playlistId": "PLsample"]
            return ["lockupViewModel": ["contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST", "contentId": "PLsample",
                "metadata": ["lockupMetadataViewModel": ["title": ["content": "Preview #shorts"]]],
                "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["watchEndpoint": endpoint]]]]]]
        }
        let conflicting: [String: Any] = ["lockupViewModel": [
            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": ids[4],
            "rendererContext": ["commandContext": ["onTap": command]]]]
        let taggedLong: [String: Any] = ["videoWithContextRenderer": ["videoId": firstID,
            "title": ["simpleText": "Workshop #shorts"], "lengthText": ["simpleText": "26:04"],
            "navigationEndpoint": ["watchEndpoint": ["videoId": firstID]]]]
        let overlayLong: [String: Any] = ["videoRenderer": ["videoId": firstID,
            "title": ["simpleText": "Workshop #shorts"], "thumbnailOverlays": [
                ["thumbnailOverlayTimeStatusRenderer": ["text": ["simpleText": "26:04"]]]]]]
        let conflictingReel: [String: Any] = ["reelItemRenderer": ["videoId": firstID,
            "navigationEndpoint": ["reelWatchEndpoint": ["videoId": ids[4]]]]]
        let conflictingTap: [String: Any] = ["shortsLockupViewModel": ["entityId": "shorts-shelf-item-" + firstID,
            "onTap": ["innertubeCommand": ["reelWatchEndpoint": ["videoId": firstID],
                "commandMetadata": ["webCommandMetadata": ["url": "/shorts/" + ids[4]]]]]]]
        let watchTap: [String: Any] = ["watchEndpoint": ["videoId": firstID],
            "commandMetadata": ["webCommandMetadata": ["url": "/shorts/" + firstID]]]
        let watchLockup = ["shortsLockupViewModel": ["onTap": ["innertubeCommand": watchTap]]]
        let longReel = ["reelItemRenderer": ["videoId": firstID, "lengthText": ["simpleText": "26:04"]]] as [String: Any]
        let badge = ["thumbnailBadgeViewModel": ["text": "26:04"]]
        let overlay = ["thumbnailOverlayBadgeViewModel": ["thumbnailBadges": [badge]]]
        let badgeLong: [String: Any] = ["lockupViewModel": ["contentId": firstID,
            "contentImage": ["thumbnailViewModel": ["overlays": [overlay]]],
            "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["watchEndpoint": ["videoId": firstID]]]]],
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "Workshop #shorts"]]]]]
        let newRenderer: [String: Any] = ["newCard": ["onTap": command]]
        let unknown: [String: Any] = ["unrecognizedContainer": ["item": modern]]
        let undecoded: [String: Any] = ["lockupViewModel": ["contentType": "LOCKUP_CONTENT_TYPE_VIDEO"]]
        let head = Array(reels.prefix(3))
        let expected = [firstID] + Array(ids.prefix(99))
        let inferred: [String: Any] = ["videoRenderer": ["videoId": firstID, "title": ["simpleText": "Workshop #shorts"]]]
        let padded: [String: Any] = ["videoRenderer": ["videoId": firstID, "title": ["simpleText": "Workshop #shorts"],
            "lengthText": ["simpleText": " 26:04 "]]]
        let fixtures: [([[String: Any]], [String])] = [
            ([padded] + reels, ids), ([inferred, padded] + reels, ids), ([padded, inferred] + reels, ids),
            (head + [generic, inferred] + reels, Array(ids.prefix(3))),
            (head + [inferred, generic] + reels, Array(ids.prefix(3))),
            ([generic, inferred, first] + reels, expected),
            ([generic, first] + reels, expected), ([first, generic] + reels, expected),
            ([webCard("/shorts/" + firstID)] + reels, expected), ([playlist] + reels, ids),
            (head + [webCard("/shorts/conflicting")] + reels, Array(ids.prefix(3))),
            ([contextual] + reels, expected), (head + [newRenderer] + reels, Array(ids.prefix(3))),
            ([modern] + reels, expected), (head + [unknown] + reels, Array(ids.prefix(3))),
            (head + [conflicting] + reels, Array(ids.prefix(3))), ([taggedLong] + reels, ids),
            ([overlayLong] + reels, ids), (head + [conflictingTap] + reels, Array(ids.prefix(3))),
            ([badgeLong] + reels, ids), ([watchLockup] + reels, expected),
            ([longReel] + reels, []), ([webCard("/playlist?list=PLsample")] + reels, []),
            ([webCard("/channel/UCsample")] + reels, []),
            ([webCard("/embed/" + firstID)] + reels, ids), ([webCard("/live/" + ids[4])] + reels, []),
            (head + [conflictingReel] + reels, Array(ids.prefix(3))),
            ([playlistLockup(preview: true), playlistLockup(preview: false)] + reels, ids),
            (head + [undecoded] + reels, Array(ids.prefix(3)))]
        for (rows, wanted) in fixtures {
            let data = try JSONSerialization.data(withJSONObject: ["contents": rows])
            let html = "<script>var ytInitialData = " + String(decoding: data, as: UTF8.self) + ";</script>"
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids + [firstID])) { request in
                (Data(html.utf8), makeHTTPResponse(url: request.url!))
            }
            try expectEqual(scrape.posts.map(\.postId), wanted)
            try expectEqual(scrape.isComplete, wanted.count == 100)
        }
        for (card, playerID, wanted) in [(inferred, firstID, ids), (inferred, "another0001", expected),
                                         (first as [String: Any], firstID, [])] {
            let search = try JSONSerialization.data(withJSONObject: ["contents": [card] + reels])
            let searchHTML = "<script>var ytInitialData = " + String(decoding: search, as: UTF8.self) + ";</script>"
            let player = try JSONSerialization.data(withJSONObject: ["videoDetails": ["videoId": playerID,
                "lengthSeconds": "1564", "viewCount": "1943", "title": "Quoted \"}]\" text"]])
            let watchHTML = "<meta name=\"title\" content=\"Other title\"><script>var ytInitialPlayerResponse = "
                + String(decoding: player, as: UTF8.self) + "; var config = {};</script>"
            if playerID != firstID {
                try expect(!YouTubeLocalScraper.parseWatchPageDetails(html: watchHTML, expectedVideoID: firstID).hasAnyValue,
                           "A response identifying another player supplies no measurements")
            }
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids)) { request in
                    let url = request.url!
                    let html = url.path != "/watch" ? searchHTML :
                        (url.query == "v=" + firstID ? watchHTML : #"<script>{"viewCount":"37"}</script>"#)
                    return (Data(html.utf8), makeHTTPResponse(url: url))
                }
            try expectEqual(scrape.posts.map(\.postId), wanted)
            try expectEqual(scrape.isComplete, wanted.count == 100)
            if wanted == ids {
                try expectEqual(scrape.posts[49].views, 37)
                try expectEqual(scrape.posts[50].views, nil)
            }
        }
        do {
            _ = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid") { request in
                let fallback = #"{"data":{"markdown":"Related videos","links":["https://www.youtube.com/shorts/other000001"]}}"#
                return (request.url!.host == "fixture.invalid" ? Data(fallback.utf8) : Data(),
                        makeHTTPResponse(url: request.url!))
            }
            throw TestFailure(description: "Discovery links alone must not produce ranked posts")
        } catch FirecrawlError.invalidResponse { }
        let next: [String: Any] = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "NEXT"]]]]
        // Enrichment can leave a vacancy on a page that initially appeared full.
        for (candidate, frozen, seconds, wanted) in [(inferred, false, "1564", ids), (inferred, true, "1564", ids),
                                         (first as [String: Any], true, "1564", Array(ids.prefix(50))),
                                         (inferred, true, "", Array(ids.prefix(50))),
                                         (inferred, true, "42", Array(ids.prefix(50)) + [firstID] + Array(ids[50..<99]))] {
            let rows: [[String: Any]] = Array(reels.prefix(50)) + [candidate] + Array(reels[50..<99]) + [next]
            let data = try JSONSerialization.data(withJSONObject: ["contents": rows])
            let html = #"<script>"INNERTUBE_API_KEY":"key";var ytInitialData="# + String(decoding: data, as: UTF8.self) + "</script>"
            let continuation = try JSONSerialization.data(withJSONObject: ["onResponseReceivedCommands": [
                ["appendContinuationItemsAction": ["targetId": "search-feed", "continuationItems": [reels[99]]]]]])
            let result = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: frozen ? [firstID] : []) { request in
                let url = request.url!
                if request.httpMethod == "POST" { return (continuation, makeHTTPResponse(url: url)) }
                let player = #"<script>var ytInitialPlayerResponse ={"videoDetails":{"videoId":"\#(firstID)","lengthSeconds":"\#(seconds)","viewCount":"1943"}};</script>"#
                let body = url.path == "/results" ? html : (url.query == "v=" + firstID ? player : "")
                return (Data(body.utf8), makeHTTPResponse(url: url))
            }
            try expectEqual(result.posts.map(\.postId), wanted)
            try expectEqual(result.isComplete, wanted.count == 100)
            if seconds == "42" { try expectEqual(result.posts[50].views, nil) }
        }

        for views in [[100, 900], [900, 100], [nil, 900], [900, nil]] as [[Int?]] {
            let duplicates: [[String: Any]] = views.map { count in
                var card: [String: Any] = ["videoId": firstID, "headline": ["simpleText": count == 900 ? "Cafe\u{301}" : "Café"]]
                if let count { card["viewCountText"] = ["simpleText": "\(count) views"] }
                return ["reelItemRenderer": card]
            }
            let data = try JSONSerialization.data(withJSONObject: ["contents": duplicates + reels])
            let html = "<script>var ytInitialData=" + String(decoding: data, as: UTF8.self) + "</script>"
            let result = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                localBaseURL: "http://fixture.invalid") { request in
                let url = request.url!
                return (url.path == "/results" ? Data(html.utf8) : Data(), makeHTTPResponse(url: url))
            }
            try expectEqual(result.posts.map(\.postId), expected)
            try expectEqual(result.posts.first?.views, 900)
            try expectEqual(result.posts.first.map { Array($0.caption.utf8) }, Array("Cafe\u{301}".utf8))
        }
        let longRows = [playlistLockup(preview: true), playlistLockup(preview: false), taggedLong] + reels
        let longData = try JSONSerialization.data(withJSONObject: ["contents": longRows])
        let longHTML = "<script>var ytInitialData = " + String(decoding: longData, as: UTF8.self) + ";</script>"
        let longWindow = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeLong,
            localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids + [firstID])) { request in
                (Data(longHTML.utf8), makeHTTPResponse(url: request.url!))
            }
        try expectEqual(longWindow.posts.map(\.postId), [firstID])
        try expectEqual(longWindow.posts.first?.isYouTubeShort, false)
        try expectEqual(longWindow.posts.first?.postUrl, "https://www.youtube.com/watch?v=" + firstID)
        try expectEqual(longWindow.posts.first?.hashtags, ["shorts"])
        let initial = try JSONSerialization.data(withJSONObject: ["contents": [playlist, next]])
        let pagedHTML = #"<script>"INNERTUBE_API_KEY":"TESTKEY";var ytInitialData = "# + String(decoding: initial, as: UTF8.self) + ";</script>"
        let continued = try JSONSerialization.data(withJSONObject: ["onResponseReceivedCommands": [
            ["appendContinuationItemsAction": ["targetId": "search-feed", "continuationItems": [modern] + reels]]]])
        let paged = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
            localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: Set(ids + [firstID])) { request in
            let data = request.httpMethod == "POST" ? continued : Data(pagedHTML.utf8)
            return (data, makeHTTPResponse(url: request.url!))
        }
        try expectEqual(paged.posts.map(\.postId), expected)
        try expectEqual(paged.isComplete, true)
        let report = try JSONDecoder().decode(BatchRecordReport.self,
            from: Data(#"{"saved":1,"errors":["invalid owner"],"exportError":"unavailable"}"#.utf8))
        try expectEqual(report.saved, 1)
        try expectEqual(report.issues.count, 2)

        for removed in [["A"], ["A", "Z"]] {
            let sessions = ["A", "Z"].map { ["sessionMode": "authenticated", "sessionLabel": $0] }
            let series: [[String: Any]] = sessions.map { session in
                ["sessionMode":"authenticated", "sessionLabel":session["sessionLabel"]!, "allAccounts":false,
                 "firstObservedAt":1000, "observationCount":1, "topic":"coffee", "hashtags":[],
                 "snapshots":[["checkedAt":1000, "views":100]]]
            }
            let removals = removed.map { ["sessionMode":"authenticated", "sessionLabel":$0, "term":"coffee", "window":"youtube_long"] }
            let data: [String: Any] = ["platform":"youtube", "postId":"legacy", "creatorId":"c", "handle":"author",
                "checkedAt":1000, "topic":"coffee", "sessionMode":"authenticated", "sessionLabel":"A",
                "observedSessions":sessions, "scopedMetrics":series, "windowRemovals":removals]
            let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject:data))
            let lib = Library(videos: [video])
            let split = lib.windowPartition(forTerm: "coffee", window: .youtubeLong, scope: .allAccounts)
            for label in ["A", "Z"] {
                let selected = lib.windowPartition(forTerm: "coffee", window: .youtubeLong, scope: .account(label))
                try expectEqual(selected.visibleTop50.count, removed.contains(label) ? 0 : 1)
            }
            try expectEqual(split.visibleTop50.count, removed.count == 1 ? 1 : 0)
        }

        for hasDisclosure in [false, true] {
            var data: [String: Any] = ["platform":"youtube", "postId":"signal", "creatorId":"c", "handle":"author",
                "checkedAt":1000, "lastObservedAt":4000, "firstObservedAt":500, "views":200,
                "previousViews":100, "previousViewsAt":500, "viewsDelta":100]
            if hasDisclosure {
                data["hashtags"] = ["ad"]
                data["adDisclosedAt"] = 3000
            }
            let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject:data))
            let items = RisingFeedSnapshot(library: Library(videos:[video]), scope: .anonymous, lastSeenAt:2000, now:Date(timeIntervalSince1970:4001)).items
            try expectEqual(items.first?.isUnread, hasDisclosure)
            let read = RisingFeedSnapshot(library: Library(videos:[video]), scope: .anonymous, lastSeenAt:3500, now:Date(timeIntervalSince1970:4001)).items
            try expectEqual(read.first?.isUnread, false)
        }
    }

    @MainActor
    private static func testCommittedCancellation() async throws {
        let plan = BatchRefreshPlan(terms:["coffee"], includeTikTok:false, includeYouTube:true, includeTrackedCreators:false,
                                    trackedCreators:[], localBaseURL:"http://fixture.invalid")
        enum Stop { case beforeFirstWrite, duringFirstReload, betweenWindows }
        for stop in [Stop.beforeFirstWrite, .duringFirstReload, .betweenWindows] {
            let windows = RecordingBox<RankingWindow>()
            let store = CatalogStore(cliRunner: { args in
                if args.first == "sync-window" {
                    return Data(#"{"saved":1,"prunedCount":2,"top50Count":1,"top100Count":1,"skippedFrozenFavorites":0,"droppedFavorites":0,"errors":["one entry rejected"]}"#.utf8)
                }
                throw CancellationError()
            })
            let runner = BatchRefreshRunner()
            var scheduled = false
            let deps = BatchRefreshDependencies(scrapeTikTok:{_,_,_ in .init(posts: [])}, scrapeYouTube:{_,_,_ in .init(posts: [])}, importPosts:{_,_,_,_ in 0},
                syncWindow:{ scrape,term,window,source,session in
                    if stop == .duringFirstReload {
                        return try await store.syncWindowPosts(scrape,topic:term,window:window,source:source,session:session)
                    }
                    return SyncWindowReport(saved:1,skippedFrozenFavorites:0,prunedCount:0,droppedFavorites:0,top50Count:1,top100Count:1,errors:[])
                }, scrapeWindow:{ _,window,_,_,_ in
                    await windows.append(window)
                    if stop == .beforeFirstWrite || window == .youtubeShorts { throw CancellationError() }
                    return RankingWindowScrape(posts:[],window:window,observedAt:Date(),collectionSucceeded:true)
                }, fetchFollowers:{_,_ in 0}, latestLibrary:{ Library() }, recordRefreshNow:{ scheduled = true })
            await runner.start(plan:plan, librarySnapshot:Library(), dependencies:deps)?.value
            guard case let .finished(completed,_,summary,cancelled,logs,_) = runner.state else { throw TestFailure(description:"Batch did not finish") }
            try expect(cancelled && !scheduled, "Cancellation must not advance the schedule")
            let saved = stop == .beforeFirstWrite ? 0 : 1
            try expect(summary.contains("\(saved) video snapshot(s) saved"), summary)
            try expectEqual(await windows.snapshot(), stop == .betweenWindows ? [.youtubeLong, .youtubeShorts] : [.youtubeLong])
            try expectEqual(completed, saved)
            try expectEqual(logs.count, saved)
            if saved > 0 {
                let item = try require(logs.first)
                try expect(!item.succeeded && item.detail.contains("YT Long-Form: 1 saved"), item.detail)
                if stop == .duringFirstReload {
                    try expect(item.detail.contains("2 pruned") && item.detail.contains("one entry rejected") && item.detail.contains("reload"), item.detail)
                }
            }
        }
    }

    private static func testPrimaryRankEvidence() async throws {
        for originalCount in [0, 2, 100] {
            let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: "coffee", localBaseURL: "http://fixture.invalid") { req in
                let url = req.url!
                guard let data = req.httpBody,
                      let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let target = (payload["url"] as? String).flatMap({ URLComponents(string: $0) }) else {
                    return (Data(), makeHTTPResponse(url: url, status: 404))
                }
                let original = target.queryItems?.first { $0.name == "q" }?.value == "coffee"
                let count = original ? originalCount : 100
                let start = original ? 100_000 : 200_000
                let links = (0..<count).map { "https://www.tiktok.com/@coffee/video/\(start + $0)" }
                let rows = (0..<count).map { ["id": String(start + $0), "author": ["uniqueId": "coffee"], "video": [:]] as [String: Any] }
                let json = try JSONSerialization.data(withJSONObject: ["itemList": rows])
                let html = "<script type=\"application/json\">" + String(decoding: json, as: UTF8.self) + "</script>"
                let body: [String: Any] = ["html": html, "links": links, "markdown": count == 0 ? "No results found" : ""]
                return (try JSONSerialization.data(withJSONObject: ["success": true, "data": body]), makeHTTPResponse(url: url))
            }
            try expectEqual(outcome.posts.count, 100)
            try expectEqual(outcome.windowScrape.posts.count, originalCount)
            try expectEqual(outcome.windowScrape.isComplete, originalCount == 100)
        }
    }

    private static func testWindowCredentials() async throws {
        let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .youtube, authFilePath: "")
        let page = #"<script>var ytInitialData = {"contents":[{"videoRenderer":{"videoId":"longvid0001","title":{"simpleText":"Coffee"},"viewCountText":{"simpleText":"100 views"}}}]};</script>"#
        for (domain, path, expires, named, watchAllowed) in [
            (".youtube.com", "/", 1, false, true), (".google.com", "/", 0, false, true),
            (".youtube.com", "/results", 0, true, false), (".youtube.com", "/", 0, true, true)
        ] {
            let jar = "# Netscape HTTP Cookie File\n\(domain)\tTRUE\t\(path)\tTRUE\t\(expires)\tSID\tfixture\n.youtube.com\tTRUE\t/\tTRUE\t0\tPREF\ttheme\n"
            let resolved = ResearchSessionStore.resolveSession(forPlatform: .youtube, profiles: [profile],
                topicAssignments: [:], creatorAssignments: [:], defaultProfileID: profile.id, loadCookie: { _ in jar })
            try expectEqual(resolved.context, named ? .authenticated(label: "Work") : .anonymous)
            let requests = RecordingBox<String>()
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeLong,
                localBaseURL: "http://fixture.invalid", authHeader: resolved.authHeader) { req in
                let url = req.url!
                if url.path == "/results" || url.path == "/watch" {
                    await requests.append(url.path + (req.value(forHTTPHeaderField: "Cookie")?.contains("SID=fixture") == true ? "-work" : "-public"))
                }
                let body = url.path == "/results" ? page : url.path == "/watch" ? #"{"viewCount":"250"}"# : ""
                return (Data(body.utf8), makeHTTPResponse(url: url, status: body.isEmpty ? 404 : 200))
            }
            let observed = await requests.snapshot()
            let suffix = named ? "-work" : "-public"
            try expectEqual(observed, watchAllowed ? ["/results" + suffix, "/watch" + suffix] : ["/results" + suffix])
            try expectEqual(scrape.posts.first?.views, watchAllowed ? 250 : 100)
        }
    }

    @MainActor
    private static func testCombinedRanksAndFailedRefresh() async throws {
        for (hidden, visible) in [("A","Z"),("Z","A")] {
            let json = """
            {"platform":"youtube","postId":"both","creatorId":"c","handle":"author","checkedAt":1000,
             "favorite":true,"windowMemberships":[
             {"term":"topic","window":"youtube_long","status":"top100","currentRank":75,"firstSeenAt":1000,"lastSeenAt":1000,"daysSeen":1,"sessionMode":"authenticated","sessionLabel":"\(hidden)"},
             {"term":"topic","window":"youtube_long","status":"top50","currentRank":1,"firstSeenAt":1000,"lastSeenAt":1000,"daysSeen":1,"sessionMode":"authenticated","sessionLabel":"\(visible)"}]}
            """
            let video = try JSONDecoder().decode(Video.self, from: Data(json.utf8))
            let lib = Library(videos: [video])
            let combined = lib.windowPartition(forTerm: "topic", window: .youtubeLong, videos: [video], scope: .allAccounts)
            try expectEqual(combined.visibleTop50.map(\.postId), ["both"])
            try expectEqual(video.membership(forTerm: "topic", window: .youtubeLong, scope: .allAccounts)?.currentRank, 1)
            try expectEqual(video.membership(forTerm: "topic", window: .youtubeLong, scope: .account(hidden))?.currentRank, 75)
        }
        let suite = "review.export." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CatalogStore(cliRunner: { args in
            guard args.first == "sync-window" else { throw URLError(.cannotOpenFile) }
            return Data(#"{"saved":2,"prunedCount":1,"top50Count":2,"top100Count":2,"skippedFrozenFavorites":0,"droppedFavorites":0,"errors":[],"exportError":"unavailable"}"#.utf8)
        }, defaults: defaults)
        let empty = RankingWindowScrape(posts: [], window: .youtubeLong, observedAt: Date(), collectionSucceeded: true)
        let committed = try await store.syncWindowPosts(empty, topic: "coffee", window: .youtubeLong, source: "fixture", session: .anonymous)
        try expectEqual(committed.saved, 2)
        try expectEqual(committed.prunedCount, 1)
        try expectEqual(committed.exportError, "unavailable")
        try expectEqual(committed.issues.count, 2)
        let plan = BatchRefreshPlan(terms: ["coffee"], includeTikTok: false, includeYouTube: true,
                                    includeTrackedCreators: false, trackedCreators: [], localBaseURL: "http://fixture.invalid")
        for confirmedEmpty in [false, true] {
            var scheduled = false
            var writes = 0
            let runner = BatchRefreshRunner()
            let dependencies = BatchRefreshDependencies(
                scrapeTikTok: { _,_,_ in .init(posts: []) }, scrapeYouTube: { _,_,_ in .init(posts: []) }, importPosts: { _,_,_,_ in 0 },
                syncWindow: { _,_,_,_,_ in
                    writes += 1
                    return SyncWindowReport(saved: 0, skippedFrozenFavorites: 0, prunedCount: 0, droppedFavorites: 0,
                                            top50Count: 0, top100Count: 0, errors: [])
                },
                scrapeWindow: { term, win, base, _, _ in
                    try await YouTubeLocalScraper.scrapeWindowVideos(topic: term, window: win, localBaseURL: base) { req in
                        let url = req.url!
                        let message = confirmedEmpty ? "No results found" : "Service temporarily unavailable"
                        let body = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["markdown": message]])
                        return (url.path == "/v2/scrape" ? body : Data(), makeHTTPResponse(url: url))
                    }
                }, fetchFollowers: { _,_ in 0 }, latestLibrary: { Library(videos: []) }, recordRefreshNow: { scheduled = true })
            await runner.start(plan: plan, librarySnapshot: Library(videos: []), dependencies: dependencies)?.value
            try expectEqual(writes, confirmedEmpty ? 2 : 0)
            try expectEqual(scheduled, confirmedEmpty)
        }
    }

    @MainActor
    private static func testMeasurementProvenanceAndRefresh() async throws {
        let suite = "SMAnalysis.provenance." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cookiePath = try ResearchSessionStore.saveCookieHeader("sessionid=test", forProfileID: "work", directory: dir)
        ResearchSessionStore.saveProfiles([ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: cookiePath, assignedKeywords: ["coffee"])], defaults: defaults)
        let issued = RecordingBox<[String]>()
        let payloads = RecordingBox<Data>()
        let now = Date(timeIntervalSince1970: 1_700_500_000)
        let store = CatalogStore(cliRunner: { args in
            await issued.append(args)
            if args.first == "record-checks" {
                await payloads.append(try Data(contentsOf: URL(fileURLWithPath: args[1])))
                return Data(#"{"saved":2,"errors":[]}"#.utf8)
            }
            if args.first == "library" { return Data("{}".utf8) }
            return Data("0".utf8)
        }, httpLoader: { req in
            let url = req.url!
            let body: String
            if url.path == "/oembed" {
                body = #"{"author_url":"https://www.youtube.com/@confirmed"}"#
            } else if url.path == "/watch" {
                try expectEqual(req.value(forHTTPHeaderField: "Cookie"), nil)
                body = #"{"viewCount":"120"}"#
            } else if url.path.contains("/video/") {
                try expectEqual(req.value(forHTTPHeaderField: "Cookie"), "sessionid=test")
                body = #"{"stats":{"playCount":125,"diggCount":10}}"#
            } else {
                return (Data(),makeHTTPResponse(url: url,status: 404))
            }
            return (Data(body.utf8),makeHTTPResponse(url: url))
        }, defaults: defaults, now: { now })
        let yt = try JSONDecoder().decode(Video.self, from: Data(#"{"platform":"youtube","postId":"abcdefghijk","creatorId":"y","handle":"youtube_creator","sessionMode":"authenticated","sessionLabel":"Old","likes":17,"views":300,"checkedAt":1000}"#.utf8))
        let tt = try decodeVideo(platform:"tiktok",postId:"123456789012",handle:"creator",views:250,likes:11)
        try expectEqual(try await store.resolveYouTubeCreators([yt],topic:"coffee"),1)
        try expectEqual(await issued.snapshot(),[["resolve-youtube-owner","--","abcdefghijk","confirmed"],["library"]])
        _ = try await store.enrichVideoStats(videos:[yt,tt],topic:"coffee")
        let payload = await payloads.snapshot()
        try expectEqual(payload.count,1)
        let checks = try JSONSerialization.jsonObject(with:payload[0]) as! [[String:Any]]
        try expectEqual(checks.count,2)
        let youtube = checks.first { $0["platform"] as? String == "youtube" }
        let tiktok = checks.first { $0["platform"] as? String == "tiktok" }
        try expectEqual(youtube?["sessionMode"] as? String,"anonymous")
        try expectEqual(tiktok?["sessionLabel"] as? String,"Work")
        let measured = (youtube?["videos"] as? [[String:Any]])?.first
        try expectEqual(measured?["views"] as? Int,120)
        try expect(measured?["likes"] == nil && measured?["topic"] == nil, "Work fields must stay out of anonymous measurements")

        let refreshed = CatalogStore(cliRunner: { try acknowledgeEmptyBatch($0, revisions: ["coffee": "test-revision"]) }, httpLoader: { req in
            (Data(#"{"data":{"markdown":"No results found"}}"#.utf8),makeHTTPResponse(url:req.url!))
        }, defaults: defaults, now: { now })
        let saved = try JSONDecoder().decode(Library.self, from: Data(#"{"savedNiches":["coffee"],"savedTopicRevisions":{"coffee":"test-revision"},"videos":[{"platform":"youtube","postId":"abcdefghijk","creatorId":"y","handle":"author","checkedAt":1000,"topic":"coffee"}]}"#.utf8))
        refreshed.library = saved
        let cancelled = Task { await refreshed.runQuietBackgroundRefresh(baseURL:"http://localhost:3002") }
        cancelled.cancel()
        await cancelled.value
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults:defaults),nil)
        await refreshed.runQuietBackgroundRefresh(baseURL:"http://localhost:3002")
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults:defaults),now,"A confirmed empty refresh succeeds")
    }

    private static func testReviewProjections() async throws {
        let labels = ["Home", "Work"]
        let accounts = labels.map { ["sessionMode": "authenticated", "sessionLabel": $0] }
        let series: [[String: Any]] = labels.map { label in
            ["allAccounts": false, "sessionMode": "authenticated", "sessionLabel": label,
             "topic": label == "Work" ? "coffee" : "tea", "hashtags": [],
             "firstObservedAt": 1000, "observationCount": 1, "snapshots": [["checkedAt": 1000, "views": 20]]]
        }
        let multiAccount: [String: Any] = ["platform": "tiktok", "postId": "42", "creatorId": "author",
            "handle": "author", "topic": "tea", "checkedAt": 1000, "views": 20,
            "sessionMode": "authenticated", "sessionLabel": "Home", "observedSessions": accounts, "scopedMetrics": series]
        let post = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: multiAccount))
        for (scope, expected) in [(SessionDataScope.account("Home"), 0), (.account("Work"), 1), (.allAccounts, 1)] {
            let library = Library(videos: [post]).scoped(to: scope)
            let row = try require(AnalyticsCore.scorecardRows(for: ["coffee"], videos: [post], savedNiches: [], scope: scope).first)
            try expectEqual(row.tiktokSlice.videoCount, expected)
            try expectEqual(AnalyticsCore.videos(in: library, matchingTerm: "coffee").count, expected)
            try expectEqual(GalleryFilter().searchTerms(in: library).contains("coffee"), expected == 1)
            try expectEqual(GalleryFilter(searchTerm: "COFFEE").apply(to: library).count, expected)
            try expectEqual(GalleryFilter(searchTerm: "cof").apply(to: library).count, 0)
        }
        try expectEqual(AnalyticsCore.parseCompactCount("99999999999999999999"), nil)
        try expectEqual(AnalyticsCore.parseCompactCount(String(Int.max)), Int.max)
        try expectEqual(AnalyticsCore.parseCompactCount("42.5K"), 42_500)
        for text in ["Living with #adhd", "#adventure", "#sponsorEDucation"] {
            try expect(!ContentClassifier.isConfirmedAd(title: text, hashtags: []), text)
        }
        try expect(ContentClassifier.isConfirmedAd(title: "Coffee #AD!", hashtags: []), "Disclosure")
        try expectEqual(AnalyticsCore.median([0.0, 0.5], includingZero: true), 0.25)
        let names = ["Straße", "STRASSE"]
        let scopes = SessionDataScope.availableScopes(in: [], assignedAccountNames: names, includeAllAccountsOption: true)
        try expectEqual(scopes.map(\.scope), [.account("Straße")])
        try expectEqual(SessionDataScope.preferredScope(assignedAccountNames: names, videos: [], allowAllAccounts: true), .account("STRASSE"))
        let shared = try JSONDecoder().decode(Video.self, from: Data(#"""
        {"platform":"youtube","postId":"101","creatorId":"one","handle":"name","topic":"food","views":100,"checkedAt":3000,
         "windowMemberships":[{"term":"coffee","window":"youtube_long","status":"top50","currentRank":8,"firstSeenAt":1000,"lastSeenAt":1000,"daysSeen":1}],
         "rankHistory":[{"term":"coffee","window":"youtube_long","rank":8,"scrapedAt":1000},
                        {"term":"coffee","window":"youtube_long","sessionMode":"authenticated","sessionLabel":"Work","rank":90,"scrapedAt":1001}]}
        """#.utf8))
        var filter = GalleryFilter()
        filter.searchTerm = "coffee"
        try expectEqual(filter.searchTerms(in: Library(videos: [shared])), ["coffee","food"])
        try expectEqual(filter.apply(to: Library(videos: [shared])).map(\.postKey), [shared.postKey])
        for latest in ["coffee", "tea"] {
            let memberships: [[String: Any]] = [("coffee", "top50", false), ("tea", "top50", false),
                                                ("gone", "dropped", false), ("work only", "top50", true)].map { term, status, work in
                ["term": term, "window": "youtube_long", "status": status, "sessionMode": work ? "authenticated" : "anonymous",
                 "sessionLabel": work ? "Work" : "", "firstSeenAt": 1000, "lastSeenAt": 1000, "daysSeen": 1]
            }
            let raw: [String: Any] = ["postId": "ad", "platform": "youtube", "creatorId": "one", "handle": "author",
                "title": "#ad", "topic": latest, "checkedAt": 1000, "windowMemberships": memberships]
            let ad = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: raw))
            let scoped = [ad].compactMap { $0.projected(in: .anonymous) }.filter(\.isLikelyAd)
            try expectEqual(AdTopics.choices(in: scoped), ["coffee","tea"])
            for term in ["coffee","tea"] { try expectEqual(AdTopics.ads(scoped, matching: term).map(\.postId), ["ad"]) }
            try expectEqual(AdTopics.ads(scoped, matching: "work only").count, 0)
        }
        let terms = ["Maße", "Masse", "Café", "Cafe\u{301}"]
        let termVideos = try terms.enumerated().map { index, term in
            try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: [
                "platform": "tiktok", "postId": String(index), "creatorId": "one", "handle": "author", "topic": term, "checkedAt": 1000
            ]))
        }
        let termLibrary = Library(videos: termVideos)
        try expectEqual(filter.searchTerms(in: termLibrary).count, 3)
        try expectEqual(AdTopics.choices(in: termVideos).count, 3)
        for (term, wanted) in [("Maße", ["0"]), ("Masse", ["1"]), ("CAFÉ", ["2", "3"])] {
            var exact = GalleryFilter()
            exact.searchTerm = term
            try expectEqual(exact.apply(to: termLibrary).map(\.postId).sorted(), wanted)
            try expectEqual(AdTopics.ads(termVideos, matching: term).map(\.postId), wanted)
        }
        try expect(AnalyticsCore.video(shared, matchesTerm: "coffee"), "A membership matches even after a second topic is seen")
        try expectEqual(shared.rankHistory(for: shared.windowMemberships[0]).map(\.rank), [8])
        let peer = try JSONDecoder().decode(Video.self, from: Data(#"{"platform":"tiktok","postId":"101","creatorId":"two","handle":"name","topic":"coffee","views":300,"checkedAt":3000}"#.utf8))
        let linked = try JSONDecoder().decode(Video.self, from: Data(#"{"platform":"tiktok","postId":"102","creatorId":"one","handle":"other","views":300,"checkedAt":3000}"#.utf8))
        let slice = AnalyticsCore.computeFormatSlice(videos: [shared,peer], outlierCount: 0)
        try expectEqual(slice.uniqueCreators, 2)
        try expectEqual(slice.topCreatorShare, 0.75)
        try expectEqual(AnalyticsCore.computeFormatSlice(videos: [shared,linked], outlierCount: 0).uniqueCreators, 1)
        let rows = AnalyticsCore.scorecardRows(for: ["coffee"], videos: [peer,shared], savedNiches: [], scope: .anonymous)
        let csv = ResearchExporter.scorecardCSV(rows: rows, format: .all)
        try expectEqual(csv.components(separatedBy: "\n").last?.components(separatedBy: ",").suffix(4).map { $0 }, ["0.0","75.0","anonymous",""])
        let md = ResearchExporter.nicheReportMarkdown(selection: reportSelection("coffee"), scope: .anonymous, now: Date(timeIntervalSince1970: 0), platform: .youtube, sliceLabel: "All", scopedVideos: [shared,peer], topVideos: [], outliers: [:], hashtags: [], comments: [])
        try expect(md.contains("300 / 200"), "Even cohort export")
        let shorts = try (0..<50).map { try decodeVideo(platform: "youtube", postId: "short\($0)", handle: "youtube_shorts") }
        let all = WindowPartition(visibleTop50: shorts, hiddenTop100Count: 2, droppedFavorites: [])
            .combined(with: WindowPartition(visibleTop50: [shared], hiddenTop100Count: 1, droppedFavorites: []))
        try expectEqual(all.visibleTop50.count, 51)
        try expectEqual(all.hiddenTop100Count, 3)

        let original = HyperframesStoryboardGenerator.deterministicStoryboard(script: "New script", prompt: "", sourceVideoPath: "/a",
            transcribedWords: [.init(word: "oldspokenword", start: 0.5, duration: 1)])
        let changed = HyperframesStoryboardGenerator.replacingSource(in: original, with: "/b")
        try expectEqual(changed.sourceVideoPath, "/b")
        try expectEqual(changed.beats.map(\.headline), original.beats.map(\.headline))
        try expect(!HyperframesHTMLCompiler.compile(changed).exportHTML.contains("oldspokenword"), "Export must discard previous transcription")
    }

    private static func testResearchCredentialsAndEmptyResults() async throws {
        func cookie(_ name: String, _ value: String, _ domain: String, _ path: String) throws -> HTTPCookie {
            guard let cookie = HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"]) else {
                throw TestFailure(description: "Invalid fixture")
            }
            return cookie
        }
        let jar = try ResearchCookies.jar([cookie("SID","root",".youtube.com","/"), cookie("SID","page","www.youtube.com","/watch"),
            cookie("google","only",".google.com","/"), cookie("other","unrelated","notyoutube.com","/")], platform: .youtube)
        try expectEqual(ResearchCookies.header(jar, for: URL(string: "https://www.youtube.com/watch?v=1")), "SID=page; SID=root")
        try expectEqual(ResearchCookies.header(jar, for: URL(string: "https://m.youtube.com/watching")), "SID=root")
        try expectEqual(ResearchCookies.header(jar, for: URL(string: "https://unrelated.example/watch")), nil)
        try expectEqual(ResearchCookies.header(jar, for: URL(string: "http://www.youtube.com/watch")), nil)
        let suggestions = try await YouTubeLocalScraper.scrapeSuggestedSearches(keyword: "coffee", localBaseURL: "http://localhost:3002", authHeader: jar) { req in
            let payload = try JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any]
            try expectEqual(payload?["headers"] as? [String:String], nil, "Public suggestions carry no profile cookies")
            return (Data(#"{"data":{"markdown":"[\"coffee\",[]]"}}"#.utf8), makeHTTPResponse(url: req.url!))
        }
        try expectEqual(suggestions, [])
        for raw in ["server down", #"{"success":false}"#, #"{"data":{"markdown":"Try again later"}}"#, #"{"data":{"markdown":"No results found","metadata":{"statusCode":403}}}"#] {
            do {
                _ = try await YouTubeLocalScraper.scrapeTopCreators(topic: "coffee", localBaseURL: "http://localhost:3002") { req in
                    (Data(raw.utf8),makeHTTPResponse(url: req.url!))
                }
                throw TestFailure(description: "Unrecognized response accepted")
            } catch is FirecrawlError { }
        }
        let empty = try await FirecrawlLocalScraper.scrapeTopUsers(topic: "coffee",localBaseURL: "http://localhost:3002") { req in
            (Data(#"{"data":{"markdown":"{\"user_list\":[]}"}}"#.utf8),makeHTTPResponse(url: req.url!))
        }
        try expectEqual(empty.count, 0)
        let unresolved = await YouTubeLocalScraper.resolveCreatorHandles(for: ["video"]) { req in
            (Data(#"{"author_url":"https://www.youtube.com/channel/UCexample","author_name":"Daily Coffee"}"#.utf8),makeHTTPResponse(url: req.url!))
        }
        try expect(unresolved.isEmpty, "Display names are insufficient to assign a handle")
    }

    @MainActor
    private static func testPublicationOrderAndBatchFailures() async throws {
        let suite = "SMAnalysis.publication." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = try decodeVideo(platform: "youtube", postId: "abc", handle: "author")
        let store = CatalogStore(cliRunner: { args in
            switch args.first {
            case "set-ad-override": return Data(#"{"exportError":"media offline"}"#.utf8)
            case "library":
                return Data(#"{"videos":[{"platform":"youtube","postId":"abc","creatorId":"c","handle":"author","checkedAt":1000,"adOverride":true}]}"#.utf8)
            default: throw TestFailure(description: "Unexpected command")
            }
        }, defaults: defaults)
        try await store.setAdOverride(video, state: .ad)
        try expectEqual(store.library.videos.first?.adOverride, true)
        try expect(store.error?.contains("media offline") == true, "The export failure must remain visible after reloading")
        for command in [["delete-topic", "coffee"], ["link-account", "old", "new", "--platform", "youtube"]] {
            for committed in [true, false] {
                let store = CatalogStore(cliRunner: { args in
                    if args == ["library"] { return Data(#"{"savedNiches":["changed"]}"#.utf8) }
                    guard args == command else { throw TestFailure(description: "Unexpected command") }
                    guard committed else { throw TestFailure(description: "Rejected before commit") }
                    return Data(#"{"publicationError":"media offline"}"#.utf8)
                }, defaults: defaults)
                await store.run(command)?.value
                try expectEqual(store.savedNiches, committed ? ["changed"] : [])
                try expectEqual(store.error?.contains("media offline"), committed)
            }
        }
        for laterFails in [false, true] {
            let gate = AsyncGate()
            let calls = RecordingBox<Int>()
            let store = CatalogStore(cliRunner: { _ in
                await calls.append(1)
                if await calls.snapshot().count == 1 {
                    try await gate.signalStartedAndWait()
                    return Data(#"{"savedNiches":["older"]}"#.utf8)
                }
                if laterFails { throw URLError(.cannotDecodeContentData) }
                return Data(#"{"savedNiches":["newer"]}"#.utf8)
            }, defaults: defaults)
            let older = Task { try await store.reload() }
            await gate.waitUntilStarted()
            do { try await store.reload() } catch where laterFails { }
            await gate.releaseAll()
            try await older.value
            try expectEqual(store.savedNiches, laterFails ? ["older"] : ["newer"])
        }
        let post = NichePost(rank: 1, platform: .youtube, postId: "abc", handle: CreatorHandle("author"),
            session: .anonymous, caption: "title", postUrl: "https://www.youtube.com/watch?v=abc", thumbnailUrl: nil,
            publishedAt: nil, hashtags: [], views: 1, likes: nil, comments: nil, shares: nil)
        for saved in [0,1] {
            let store = CatalogStore(cliRunner: { args in
                if args == ["library"] { return Data(#"{"savedNiches":["refreshed"]}"#.utf8) }
                return Data("{\"saved\":\(saved),\"errors\":[\"owner conflict\"]}".utf8)
            }, defaults: defaults)
            do {
                _ = try await store.importNichePosts([post,post],topic:"test",source:"manual",session:.anonymous)
                throw TestFailure(description:"Batch rejections must reach the caller")
            } catch let rejection as CatalogSaveIssues {
                try expectEqual(rejection.saved,saved)
                try expectEqual(rejection.errors,["owner conflict"])
                try expectEqual(store.savedNiches,["refreshed"])
            }
        }
        for response in ["1\n", "unexpected"] {
            do {
                let report = try await CatalogClient.recordChecks(posts: [post], topic: "test", source:"manual", session:.anonymous) { _ in Data(response.utf8) }
                try expectEqual(response,"1\n")
                try expectEqual(report.saved,1)
            } catch is CocoaError { try expectEqual(response,"unexpected") }
        }
    }

    private static func testDomainTypes() async throws {
        // Platform decoding & URL generation
        let yt = try JSONDecoder().decode(Platform.self, from: Data("\"YOUTUBE\"".utf8))
        let tt = try JSONDecoder().decode(Platform.self, from: Data("\"tiktok\"".utf8))
        try expectEqual(yt, .youtube)
        try expectEqual(tt, .tiktok)
        try expectEqual(yt.displayName, "YouTube")
        try expectEqual(tt.followerUnitShort, "fol")
        try expectEqual(yt.followerUnitShort, "subs")

        // CreatorHandle normalization, equality, hashing & placeholders
        let h1 = CreatorHandle("  @MrBeast  ")
        let h2 = CreatorHandle("mrbeast")
        try expectEqual(h1, h2, "Handles should compare case-insensitively")
        try expectEqual(h1.rawValue, "MrBeast")
        try expectEqual(h1.display, "@MrBeast")
        try expectEqual(Set([h1, h2]).count, 1)
        try expect(CreatorHandle("youtube_shorts").isPlaceholder, "youtube_shorts should be placeholder")
        try expect(!h1.isPlaceholder, "Real handle should not be placeholder")

        // AccountKey / Library lookup across mixed-case handles
        let creator = try decodeCreator(
            id: "c1",
            displayName: "MrBeast",
            accounts: [("youtube", "MrBeast", 250_000_000)],
            tracksContent: true,
            tracksAds: true
        )
        let library = Library(creators: [creator])
        let tracking = library.trackingState(platform: .youtube, handle: CreatorHandle("@mrbeast"))
        try expect(tracking.content && tracking.ads, "Mixed-case lookup must match tracked creator")
        try expectEqual(library.followerCount(platform: .youtube, handle: CreatorHandle("MRBEAST")), 250_000_000)

        // SessionContext sum type
        let anon = SessionContext(mode: "anonymous", label: "ShouldBeIgnored")
        try expectEqual(anon, .anonymous)
        try expectEqual(anon.label, nil)
        try expect(SessionDataScope.anonymous.matches(anon), "Anonymous scope matches anonymous session")
        let auth = SessionContext(mode: "authenticated", label: "  ASL Persona ")
        try expectEqual(auth, .authenticated(label: "ASL Persona"))
        try expectEqual(auth.badgeLabel, "Logged in: ASL Persona")
        try expect(SessionDataScope.allAccounts.matches(auth), "All-accounts scope matches auth session")

        // EngagementMetrics math
        let metrics = EngagementMetrics(views: 10_000, likes: 500, comments: 50, shares: 50)
        try expectEqual(metrics.likeRate, 0.05)
        try expectEqual(metrics.engagementRate, 0.06)
        let zeroViews = EngagementMetrics(views: 0, likes: 10)
        try expectEqual(zeroViews.likeRate, nil)
    }

    private static func testAnalyticsAndOutliers() async throws {
        try expectEqual(AnalyticsCore.median([100, 300, 200]), 200.0)
        try expectEqual(AnalyticsCore.median([100, 200, 300, 400]), 250.0)
        try expectEqual(AnalyticsCore.median([0, 0]), 0)

        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000 + 10 * 86_400)
        let video = try decodeVideo(
            platform: "youtube",
            postId: "abc12345678",
            handle: "SignCoach",
            views: 50_000,
            likes: 2_500,
            publishedAt: 1_700_000_000
        )
        try expectEqual(AnalyticsCore.effectiveViewsPerDay(for: video, now: fixedNow), 5_000.0)
        try expect(AnalyticsCore.isWithinRecency(video.publishedAt, maxAgeSeconds: 30 * 86_400, now: fixedNow), "10d old video within 30d window")
        try expect(!AnalyticsCore.isWithinRecency(video.publishedAt, maxAgeSeconds: 5 * 86_400, now: fixedNow), "10d old video outside 5d window")

        // Generic OutlierDetector with PostKey IDs
        let normalPosts: [OutlierMetricItem<PostKey>] = (1...5).map { idx in
            OutlierMetricItem(
                id: PostKey(platform: .tiktok, postId: "p\(idx)"),
                metrics: EngagementMetrics(views: 1_000 + idx * 50, likes: 40)
            )
        }
        let breakoutKey = PostKey(platform: .tiktok, postId: "breakout")
        let breakout = OutlierMetricItem(
            id: breakoutKey,
            metrics: EngagementMetrics(views: 25_000, likes: 1_500)
        )
        let detected = CohortOutlierDetector.detect(in: normalPosts + [breakout])
        try expect(detected[breakoutKey] != nil, "Breakout post should be flagged")
        try expectEqual(detected.count, 1, "Only breakout post should be flagged")
    }

    private static func testScrapersAndHealthChecker() async throws {
        // Health checker
        let online = await FirecrawlHealthChecker.checkLocal(baseURL: "http://localhost:3002") { req in
            (Data(), makeHTTPResponse(url: req.url!, status: 200))
        }
        try expect(online, "HTTP 200 should report Firecrawl Local online")

        let offline = await FirecrawlHealthChecker.checkLocal(baseURL: "http://localhost:3002") { _ in
            throw URLError(.cannotConnectToHost)
        }
        try expect(!offline, "Connection error should report Firecrawl Local offline")

        // FirecrawlLocalScraper.scrapeTopicVideos with stubbed embedded TikTok JSON
        let embeddedTikTok = """
        <html><script type="application/json">
        {"item":{"id":"7345678901234567890","desc":"Learn #asl greetings fast!","author":{"uniqueId":"SignStar"},"video":{"cover":"https://img.example/cover.jpg"},"statsV2":{"playCount":120000,"diggCount":8400,"commentCount":150,"shareCount":600}}}
        </script></html>
        """
        let firecrawlPayload: [String: Any] = [
            "data": ["markdown": "", "rawHtml": embeddedTikTok, "html": embeddedTikTok, "links": []]
        ]
        let firecrawlData = try JSONSerialization.data(withJSONObject: firecrawlPayload)
        let scrapedPosts = try await FirecrawlLocalScraper.scrapeTopicVideos(
            topic: "asl",
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in
                (firecrawlData, makeHTTPResponse(url: req.url!, status: 200))
            }
        )
        try expectEqual(scrapedPosts.count, 1)
        try expectEqual(scrapedPosts[0].platform, .tiktok)
        try expectEqual(scrapedPosts[0].handle, CreatorHandle("signstar"))
        try expectEqual(scrapedPosts[0].views, 120_000)
        try expect(scrapedPosts[0].hashtags.contains("asl"), "Should extract #asl hashtag")

        // FirecrawlAlexandriaClient terms-required error decoding
        let termsJSON = """
        {"error":{"code":"THIRD_PARTY_DATA_TERMS_REQUIRED","requiresAction":{"url":"https://firecrawl.dev/terms"}}}
        """
        var sawTermsError = false
        do {
            _ = try await FirecrawlAlexandriaClient.searchTikTokNiche(
                query: "asl",
                sort: .views,
                limit: 10,
                backend: .local,
                localBaseURL: "http://localhost:3002",
                apiKey: nil,
                httpLoader: { req in
                    (Data(termsJSON.utf8), makeHTTPResponse(url: req.url!, status: 403))
                }
            )
        } catch FirecrawlError.termsRequired(let url, _) {
            sawTermsError = (url?.absoluteString == "https://firecrawl.dev/terms")
        }
        try expect(sawTermsError, "Should throw FirecrawlError.termsRequired with parsed URL")

        // YouTubeLocalScraper.resolveCreatorHandles & fetchCreatorFollowers in parallel TaskGroup
        let resolved = await YouTubeLocalScraper.resolveCreatorHandles(
            for: ["vid00000001", "vid00000002"],
            httpLoader: { req in
                let query = req.url?.absoluteString ?? ""
                let author = query.contains("vid00000001") ? "https://www.youtube.com/@SignAcademy" : "https://www.youtube.com/@HandTalk"
                let json = Data("{\"author_url\":\"\(author)\"}".utf8)
                return (json, makeHTTPResponse(url: req.url!, status: 200))
            }
        )
        try expectEqual(resolved["vid00000001"], CreatorHandle("signacademy"))
        try expectEqual(resolved["vid00000002"], CreatorHandle("handtalk"))

        let followers = await YouTubeLocalScraper.fetchCreatorFollowers(
            platform: .youtube,
            handles: [CreatorHandle("@SignAcademy"), CreatorHandle("youtube_shorts")],
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in
                let html = #"{"subscriberCountText":{"simpleText":"42.5K subscribers"}}"#
                return (Data(html.utf8), makeHTTPResponse(url: req.url!, status: 200))
            }
        )
        try expectEqual(followers.count, 1, "Placeholder handle must be filtered out")
        try expectEqual(followers[CreatorHandle("signacademy")], 42_500)
    }

    private static func testCatalogClient() async throws {
        let recordedJSON = RecordingBox<Data>()

        let ytShort = NichePost(
            rank: 1,
            platform: .youtube,
            postId: "short123456",
            handle: CreatorHandle("SignTutor"),
            session: .authenticated(label: "Persona A"),
            caption: "Quick ASL #shorts",
            postUrl: "https://www.youtube.com/shorts/short123456",
            thumbnailUrl: "https://i.ytimg.com/vi/short123456/hqdefault.jpg",
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            hashtags: ["shorts"],
            views: 9_000,
            likes: 450,
            comments: 20,
            shares: nil,
            knownYouTubeShort: true
        )

        let report = try await CatalogClient.recordChecks(
            posts: [ytShort],
            topic: "asl",
            source: "Unit test",
            session: .authenticated(label: "Persona A"),
            now: Date(timeIntervalSince1970: 1_700_100_000),
            runner: { args in
                if args.count == 2 && args[0] == "record-checks" {
                    let payload = try Data(contentsOf: URL(fileURLWithPath: args[1]))
                    await recordedJSON.append(payload)
                }
                return Data(#"{"saved":1,"errors":[]}"#.utf8)
            }
        )
        try expectEqual(report.saved, 1)
        let payloads = await recordedJSON.snapshot()
        try expectEqual(payloads.count, 1)
        let decoded = try JSONSerialization.jsonObject(with: payloads[0]) as? [[String: Any]]
        try expectEqual(decoded?.first?["platform"] as? String, "youtube")
        try expectEqual(decoded?.first?["creator"] as? String, "SignTutor")
        try expectEqual(decoded?.first?["sessionMode"] as? String, "authenticated")
        try expectEqual(decoded?.first?["sessionLabel"] as? String, "Persona A")
        let videos = decoded?.first?["videos"] as? [[String: Any]]
        try expectEqual(videos?.first?["creativeFormat"] as? String, "YouTube Short")
        try expectEqual(videos?.first?["formatConfirmed"] as? Bool, true)

        let command = CreatorAccountCommand.setTracking(CreatorHandle("@Alice"), .tiktok, .set(content: true, ads: false))
        try expectEqual(command.arguments, ["set-tracking", "--platform", "tiktok", "--content", "true", "--ads", "false", "--", "Alice"])
    }

    @MainActor
    private static func testBatchRefreshHappyPath() async throws {
        let beforeVideo = try decodeVideo(platform: "tiktok", postId: "100", handle: "Alice", title: "ASL Intro", views: 1_000)
        let afterVideo = try decodeVideo(platform: "tiktok", postId: "100", handle: "Alice", title: "ASL Intro", views: 2_500)
        let creator = try decodeCreator(id: "c1", displayName: "Alice", accounts: [("tiktok", "Alice", 5_000)])

        let beforeLib = Library(creators: [creator], videos: [beforeVideo])
        let afterLib = Library(creators: [creator], videos: [afterVideo])
        var recordedNow = false

        let runner = BatchRefreshRunner()
        let plan = BatchRefreshPlan(
            terms: ["asl"],
            includeTikTok: true,
            includeYouTube: true,
            includeTrackedCreators: true,
            trackedCreators: [creator],
            localBaseURL: "http://localhost:3002"
        )
        try expectEqual(plan.plannedStepsCount, 3)

        let deps = BatchRefreshDependencies(
            scrapeTikTok: { _, _, _ in
                .init(posts: [NichePost(rank: 1, platform: .tiktok, postId: "100", handle: CreatorHandle("Alice"), session: .anonymous, caption: "ASL Intro", postUrl: "https://www.tiktok.com/@Alice/video/100", thumbnailUrl: nil, publishedAt: nil, hashtags: ["asl"], views: 2_500, likes: 120, comments: nil, shares: nil)])
            },
            scrapeYouTube: { _, _, _ in .init(posts: []) },
            importPosts: { collection, _, _, _ in collection.posts.count },
            fetchFollowers: { _, handles in handles.count },
            latestLibrary: { afterLib },
            recordRefreshNow: { recordedNow = true }
        )

        let task = runner.start(plan: plan, librarySnapshot: beforeLib, dependencies: deps)
        try expect(task != nil, "Runner should start task")
        await task?.value

        try expect(recordedNow, "recordRefreshNow must be invoked")
        guard case .finished(let completed, let total, let summary, let cancelled, let logs, let deltas) = runner.state else {
            throw TestFailure(description: "Expected .finished state, got \(runner.state)")
        }
        try expectEqual(completed, 3)
        try expectEqual(total, 3)
        try expect(!cancelled, "Run should not be marked cancelled")
        try expectEqual(logs.count, 3)
        try expect(logs.allSatisfy(\.succeeded), "All 3 steps should succeed")
        try expect(summary.contains("Refresh complete: 1 video snapshot(s) saved, 1 account(s) updated."), "Unexpected summary: \(summary)")
        try expectEqual(deltas.count, 1)
        try expectEqual(deltas[0].change.views, 1_500)
    }

    @MainActor
    private static func testBatchRefreshPartialFailure() async throws {
        let runner = BatchRefreshRunner()
        let plan = BatchRefreshPlan(
            terms: ["asl"],
            includeTikTok: true,
            includeYouTube: true,
            includeTrackedCreators: false,
            trackedCreators: [],
            localBaseURL: "http://localhost:3002"
        )
        let deps = BatchRefreshDependencies(
            scrapeTikTok: { _, _, _ in throw FirecrawlError.apiError("TikTok timeout") },
            scrapeYouTube: { _, _, _ in
                .init(posts: [NichePost(rank: 1, platform: .youtube, postId: "yt1", handle: CreatorHandle("Bob"), session: .anonymous, caption: "YT ASL", postUrl: "https://www.youtube.com/watch?v=yt1", thumbnailUrl: nil, publishedAt: nil, hashtags: [], views: 500, likes: nil, comments: nil, shares: nil)])
            },
            importPosts: { collection, _, _, _ in collection.posts.count },
            fetchFollowers: { _, _ in 0 },
            latestLibrary: { Library() },
            recordRefreshNow: {}
        )

        let task = runner.start(plan: plan, librarySnapshot: Library(), dependencies: deps)
        await task?.value

        guard case .finished(let completed, let total, let summary, let cancelled, let logs, _) = runner.state else {
            throw TestFailure(description: "Expected .finished state")
        }
        try expectEqual(completed, 2)
        try expectEqual(total, 2)
        try expect(!cancelled, "Partial error should not mark run as cancelled")
        try expectEqual(logs.count, 2)
        try expect(!logs[0].succeeded && logs[1].succeeded, "First step should fail and second should succeed")
        try expect(summary.contains("1 warning"), "Summary should note warning count: \(summary)")
    }

    @MainActor
    private static func testBatchRefreshCancellation() async throws {
        let gate = AsyncGate()
        let runner = BatchRefreshRunner()
        let plan = BatchRefreshPlan(
            terms: ["asl", "spanish"],
            includeTikTok: true,
            includeYouTube: false,
            includeTrackedCreators: false,
            trackedCreators: [],
            localBaseURL: "http://localhost:3002"
        )
        let deps = BatchRefreshDependencies(
            scrapeTikTok: { _, _, _ in
                try await gate.signalStartedAndWait()
                return .init(posts: [])
            },
            scrapeYouTube: { _, _, _ in .init(posts: []) },
            importPosts: { _, _, _, _ in 0 },
            fetchFollowers: { _, _ in 0 },
            latestLibrary: { Library() },
            recordRefreshNow: {}
        )

        let task = runner.start(plan: plan, librarySnapshot: Library(), dependencies: deps)
        await gate.waitUntilStarted()
        try expect(runner.state.isRunning, "Runner should be in .running state while awaiting scrape")

        runner.cancel()
        await task?.value

        guard case .finished(let completed, let total, let summary, let cancelled, let logs, _) = runner.state else {
            throw TestFailure(description: "Expected .finished after cancel, got \(runner.state)")
        }
        try expect(cancelled, "State must record cancelled == true")
        try expectEqual(completed, 0, "Cancelled in-flight step should not be logged as failure")
        try expectEqual(total, 2)
        try expect(logs.isEmpty, "Cancelled in-flight scrape should not emit an error log")
        try expect(summary.hasPrefix("Stopped early:"), "Summary should report Stopped early: \(summary)")
    }

    @MainActor
    private static func testNicheExplorerAnalysisCancellation() async throws {
        let coordinator = NicheExplorerCoordinator()
        let gateA = AsyncGate()
        let responseA = NicheSearchResponse(query: "old query", posts: [], totalIndexed: 0, fetchedAt: Date())
        let responseB = NicheSearchResponse(query: "new query", posts: [], totalIndexed: 0, fetchedAt: Date())

        let slowTaskA = coordinator.runAnalysis(responseA, scope: .all) { _, scope in
            _ = try? await gateA.signalStartedAndWait()
            return NicheInsights(
                scope: scope,
                overview: "STALE_A",
                commonPatterns: [],
                whatToPostNext: "Old",
                relatedNiches: [],
                dataGaps: "",
                generatedByModel: false
            )
        }

        await gateA.waitUntilStarted()
        try expect(coordinator.analysisState.isAnalyzing, "Should be analyzing while A is running")

        // Launch newer analysis B while A is still in flight — A must be cancelled and cannot overwrite B!
        let fastTaskB = coordinator.runAnalysis(responseB, scope: .organic) { _, scope in
            NicheInsights(
                scope: scope,
                overview: "FRESH_B",
                commonPatterns: [],
                whatToPostNext: "New",
                relatedNiches: [],
                dataGaps: "",
                generatedByModel: false
            )
        }

        await fastTaskB.value
        await gateA.releaseAll()
        await slowTaskA.value

        try expect(!coordinator.analysisState.isAnalyzing, "Analysis should be finished")
        try expectEqual(coordinator.analysisState.insights?.overview, "FRESH_B", "Stale analysis A must not overwrite fresh analysis B")

        // resetAnalysis cancels in-flight task and returns to .idle
        let gateC = AsyncGate()
        let taskC = coordinator.runAnalysis(responseB, scope: .all) { _, scope in
            _ = try? await gateC.signalStartedAndWait()
            return NicheInsights(scope: scope, overview: "SHOULD_NOT_LAND", commonPatterns: [], whatToPostNext: "", relatedNiches: [], dataGaps: "", generatedByModel: false)
        }
        await gateC.waitUntilStarted()
        coordinator.resetAnalysis()
        await taskC.value
        try expectEqual(coordinator.analysisState.insights?.overview, nil, "resetAnalysis must prevent cancelled task from landing")
    }

    private static func testScorecardAndCreatorAggregation() async throws {
        // Empty slice scores 0
        let empty = AnalyticsCore.computeFormatSlice(videos: [], outlierCount: 0)
        try expectEqual(empty.opportunityScore, 0)
        try expectEqual(empty.videoCount, 0)

        let aa = try decodeVideo(platform: "youtube", postId: "a", handle: "aa", views: Int.max - 1)
        let zz = try decodeVideo(platform: "youtube", postId: "z", handle: "zz", views: Int.max)
        for videos in [[aa, zz], [zz, aa]] {
            let slice = AnalyticsCore.computeFormatSlice(videos: videos, outlierCount: 0)
            try expectEqual(slice.topCreatorHandle, "zz")
            try expectEqual(slice.topCreatorShare, 0.5)
        }

        // Open, high-reach, commercial TikTok slice vs dominated low-reach YouTube slice
        let ttVideos = [
            try decodeVideo(platform: "tiktok", postId: "t1", handle: "Alice", title: "Learn ASL #ad", views: 200_000, likes: 12_000),
            try decodeVideo(platform: "tiktok", postId: "t2", handle: "Bob", title: "ASL tips", views: 180_000, likes: 9_000),
            try decodeVideo(platform: "tiktok", postId: "t3", handle: "Carol", title: "ASL basics", views: 150_000, likes: 7_500),
            try decodeVideo(platform: "tiktok", postId: "t4", handle: "Dave", title: "ASL app #sponsored", views: 190_000, likes: 11_000),
        ]
        let ytLong = [
            try decodeVideo(platform: "youtube", postId: "y1", handle: "Monopoly", title: "Full ASL Course", views: 2_000, likes: 80),
            try decodeVideo(platform: "youtube", postId: "y2", handle: "Monopoly", title: "ASL Lesson 2", views: 1_500, likes: 50),
        ]
        let row = try require(AnalyticsCore.scorecardRows(for: ["asl"], videos: ttVideos + ytLong, savedNiches: ["asl"], scope: .anonymous).first)
        try expect(row.isKeptNiche, "Row should reflect kept niche status")
        try expectEqual(row.tiktokSlice.videoCount, 4)
        try expectEqual(row.tiktokSlice.adCount, 2)
        try expectEqual(row.tiktokSlice.uniqueCreators, 4)
        try expectEqual(row.ytLongSlice.videoCount, 2)
        try expectEqual(row.ytLongSlice.uniqueCreators, 1)
        try expect(row.tiktokSlice.opportunityScore > row.ytLongSlice.opportunityScore,
                   "Open high-reach commercial slice must score above single-creator low-reach slice")
        try expectEqual(row.bestChannelLabel(for: .all)?.name, "TikTok")

        // Creator aggregation merges mixed-case handles & tallies ads
        let inputs = [
            CreatorAggregationInput(platform: .tiktok, handle: CreatorHandle("Alice"), postKey: PostKey(platform: .tiktok, postId: "1"), metrics: EngagementMetrics(views: 10_000, likes: 500), isLikelyAd: true),
            CreatorAggregationInput(platform: .tiktok, handle: CreatorHandle("alice"), postKey: PostKey(platform: .tiktok, postId: "2"), metrics: EngagementMetrics(views: 25_000, likes: 1_200), isLikelyAd: false),
            CreatorAggregationInput(platform: .tiktok, handle: CreatorHandle("Bob"), postKey: PostKey(platform: .tiktok, postId: "3"), metrics: EngagementMetrics(views: 5_000, likes: 100), isLikelyAd: false),
        ]
        let creators = AnalyticsCore.deriveTopicCreators(from: inputs, postOutliers: [:], fallbackPlatform: .tiktok)
        try expectEqual(creators.count, 2)
        try expectEqual(creators[0].handle, CreatorHandle("alice"))
        try expectEqual(creators[0].videoCount, 2)
        try expectEqual(creators[0].sponsoredCount, 1)
        try expectEqual(creators[0].totalViews, 35_000)
        try expectEqual(creators[0].bestViews, 25_000)

        let wide = EngagementMetrics(views: Int.max, likes: Int.max, comments: 1, shares: Int.max)
        try expectEqual(wide.engagementRate, 2)
        try expectEqual(wide.weightedEngagementRate, 6)
        let large = inputs.map { CreatorAggregationInput(platform: $0.platform, handle: $0.handle,
            postKey: $0.postKey, metrics: wide, isLikelyAd: false) }
        let leaders = AnalyticsCore.deriveTopicCreators(from: large, postOutliers: [:], fallbackPlatform: .tiktok)
        try expectEqual(leaders.first?.handle, CreatorHandle("Alice"))
        try expectEqual(leaders.first?.totalViews, 2 * Int128(Int.max))
    }

    private static func testParsersAndCommentMiner() async throws {
        // Unified compact number parser
        try expectEqual(AnalyticsCore.parseCompactCount("42.5K"), 42_500)
        try expectEqual(AnalyticsCore.parseCompactCount("1.2M"), 1_200_000)
        try expectEqual(AnalyticsCore.parseCompactCount("12,400"), 12_400)
        try expectEqual(AnalyticsCore.parseCompactCount("2B"), 2_000_000_000)
        try expectEqual(AnalyticsCore.parseCompactCount("0"), nil)
        try expectEqual(AnalyticsCore.parseCompactCount("none"), nil)

        // Relative date parser with deterministic `now` (full + abbreviated units)
        let anchor = Date(timeIntervalSince1970: 1_700_000_000)
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("3 days ago", now: anchor), anchor.addingTimeInterval(-3 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("2 weeks ago", now: anchor), anchor.addingTimeInterval(-14 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("1 year ago", now: anchor), anchor.addingTimeInterval(-365 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("4 yr ago", now: anchor), anchor.addingTimeInterval(-4 * 365 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("3 mo ago", now: anchor), anchor.addingTimeInterval(-3 * 30 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("2 wk ago", now: anchor), anchor.addingTimeInterval(-14 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("5 d ago", now: anchor), anchor.addingTimeInterval(-5 * 86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("12 hr ago", now: anchor), anchor.addingTimeInterval(-12 * 3600))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("30 min ago", now: anchor), anchor.addingTimeInterval(-30 * 60))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("yesterday", now: anchor), anchor.addingTimeInterval(-86_400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("just now", now: anchor), nil)

        // CommentMiner with stub HTTP transport (including TikTok internal i18n keys & DOM comments)
        let ttVideo = try decodeVideo(platform: "tiktok", postId: "999", handle: "SignStar")
        let junkPrefix = (0..<35).map { #"{"text":"pc_web_explorePage_topics_cat_\#($0)"}"# }.joined(separator: ",")
        let ttHTML = #"<p data-e2e="comment-level-1"><span>Can you add Android support?</span></p>{"nav":["# + junkPrefix + #",{"text":"Web_explorePage_dynamicCategories_celebTV"},{"text":"Log in"}],"comments":[{"text":"Does this app work offline?"},{"text":"Does this app work offline?"},{"text":"nice"},{"text":"🔥🔥🔥🔥🔥"},{"text":"https://spam.example.com"},{"text":"Love the finger spelling drills!"}]}"#
        let fcPayload = try JSONSerialization.data(withJSONObject: [
            "data": ["markdown": "", "rawHtml": ttHTML, "html": ttHTML, "links": []]
        ])
        let scraped = try await CommentMiner.scrapeComments(
            for: ttVideo,
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in (fcPayload, makeHTTPResponse(url: req.url!, status: 200)) }
        )
        try expectEqual(scraped.count, 3, "Should reject internal keys/UI chrome/short/URLs and keep DOM + real JSON comments")
        try expectEqual(scraped[0].text, "Can you add Android support?")
        try expectEqual(scraped[1].text, "Does this app work offline?")
        try expectEqual(scraped[2].text, "Love the finger spelling drills!")
    }

    @MainActor private static func testPersistenceStores() async throws {
        let suiteName = "SMAnalysis.CatalogTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // BatchRefreshStore scheduling with injected Date & UserDefaults
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try expect(!BatchRefreshStore.isDueForBackgroundRefresh(now: t0, defaults: defaults), "Off schedule should never be due")
        BatchRefreshStore.saveSchedule(.daily, defaults: defaults)
        try expect(BatchRefreshStore.isDueForBackgroundRefresh(now: t0, defaults: defaults), "Daily schedule with no prior refresh should be due")
        BatchRefreshStore.recordRefreshNow(now: t0, defaults: defaults)
        try expect(!BatchRefreshStore.isDueForBackgroundRefresh(now: t0.addingTimeInterval(12 * 3600), defaults: defaults), "12h elapsed should not be due for daily")
        try expect(BatchRefreshStore.isDueForBackgroundRefresh(now: t0.addingTimeInterval(25 * 3600), defaults: defaults), "25h elapsed should be due for daily")

        // ResearchSessionStore isolation
        let profile = ResearchSessionProfile(id: "p1", name: "ASL Persona", platform: .tiktok, authFilePath: "/tmp/cookie.txt", notes: "test")
        ResearchSessionStore.saveProfiles([profile], defaults: defaults)
        try ResearchSessionStore.setActiveProfileID("p1", for: .tiktok, defaults: defaults)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: defaults), [profile])
        try expectEqual(ResearchSessionStore.activeProfileID(for: .tiktok, defaults: defaults), "p1")
        try expectEqual(ResearchSessionStore.activeProfileID(for: .youtube, defaults: defaults), nil)

        // FirecrawlKeyStore isolation
        FirecrawlKeyStore.saveBackend(.cloud, defaults: defaults)
        FirecrawlKeyStore.saveLocalURL("http://localhost:4040", defaults: defaults)
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: defaults), .cloud)
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: defaults, environment: [:]), "http://localhost:4040")
    }

    @MainActor
    private static func testCatalogStore() async throws {
        let suiteName = "SMAnalysis.CatalogStoreTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed legacy UserDefaults to verify one-time migration into SQLite via CLI runner
        SavedNicheStore.save(["asl"], defaults: defaults)
        ArchivedTopicStore.save(["oldtopic"], defaults: defaults)
        BatchRefreshStore.saveSchedule(.daily, defaults: defaults)

        let commands = RecordingBox<[String]>()
        let fixedNow = Date(timeIntervalSince1970: 1_700_500_000)

        let store = CatalogStore(
            cliRunner: { args in
                await commands.append(args)
                if args == ["library"] {
                    let prior = await commands.snapshot()
                    let migrated = prior.contains { $0.first == "import-topic-states" }
                    let savedList = migrated ? ["asl"] : []
                    let archivedList = migrated ? ["oldtopic"] : []
                    let json: [String: Any] = [
                        "playlists": [],
                        "creators": [],
                        "videos": [
                            [
                                "platform": "tiktok",
                                "postId": "1234567890",
                                "creatorId": "c1",
                                "handle": "Alice",
                                "topic": "asl",
                                "checkedAt": 1_700_000_000.0,
                                "hashtags": ["asl"],
                                "downloaded": false,
                            ]
                        ],
                        "outliers": [],
                        "nicheSuggestions": [],
                        "nicheCreators": [],
                        "savedNiches": savedList,
                        "archivedTopics": archivedList,
                    ]
                    return try JSONSerialization.data(withJSONObject: json)
                }
                return Data(#"{"saved":1,"errors":[]}"#.utf8)
            },
            httpLoader: { req in
                // Health check & quiet background refresh stub
                let emptyFirecrawl = try JSONSerialization.data(withJSONObject: [
                    "data": ["markdown": "", "rawHtml": "", "html": "", "links": []]
                ])
                return (emptyFirecrawl, makeHTTPResponse(url: req.url!, status: 200))
            },
            defaults: defaults,
            now: { fixedNow }
        )

        try expectEqual(store.loadState, .uninitialized)
        let loadTask = store.run()
        await loadTask?.value

        try expectEqual(store.loadState, .ready)
        try expectEqual(store.keptNiches, ["asl"])
        try expect(SavedNicheStore.load(defaults: defaults).isEmpty, "Legacy saved niches must be cleared after migration")
        try expect(ArchivedTopicStore.load(defaults: defaults).isEmpty, "Legacy archived topics must be cleared after migration")

        let ranArgs = await commands.snapshot()
        try expectEqual(ranArgs.filter { $0.first == "import-topic-states" }.count, 1, "Import both legacy sets atomically")

        // Health check triggers quiet background refresh because daily schedule is due
        let healthTask = store.checkFirecrawlHealth(baseURL: "http://localhost:3002")
        await healthTask.value
        try expectEqual(store.localFirecrawlOnline, true)
        try expectEqual(store.loadState, .ready, "Background refresh must return loadState to .ready")
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), nil, "An empty unrecognized scrape must stay due")
    }

    @MainActor
    private static func testAdExplorerCoordinator() async throws {
        let coordinator = AdExplorerCoordinator()
        let gate = AsyncGate()

        let task = coordinator.runOperation(activity: "Downloading ad…") {
            _ = try? await gate.signalStartedAndWait()
            return .succeeded("Done")
        }
        await gate.waitUntilStarted()
        try expectEqual(coordinator.status, .busy("Downloading ad…"))
        // Guard against concurrent overlap while busy
        let blocked = coordinator.runOperation(activity: "Second") { .succeeded("Nope") }
        try expect(blocked == nil, "Coordinator must reject overlapping busy operation")

        coordinator.cancel()
        await task?.value
        try expectEqual(coordinator.status, .idle, "Cancelled operation must reset to .idle")

        let okTask = coordinator.runOperation(activity: "Downloading…") {
            coordinator.updateActivity("Downloading 1 of 1…")
            return .succeeded("Saved 1 ad")
        }
        await okTask?.value
        try expectEqual(coordinator.status, .succeeded("Saved 1 ad"))
    }

    private static func testGalleryFilterSnapshotsAndDownload() async throws {
        // GalleryFilter free-text search + format filtering (All / TikTok / YT Shorts / YT Long-Form)
        let tt = try decodeVideo(platform: "tiktok", postId: "tt1", handle: "SignCoach", title: "ASL Finger Spelling", views: 50_000)
        let ytShort = try decodeVideo(platform: "youtube", postId: "yts1", handle: "youtube_shorts", title: "Quick ASL #shorts", views: 80_000)
        let ytLong = try decodeVideo(platform: "youtube", postId: "ytl1", handle: "DeafAcademy", title: "Complete ASL Course", views: 20_000)
        let lib = Library(videos: [tt, ytShort, ytLong])
        try expectEqual(ytShort.downloadURL?.absoluteString, "https://www.youtube.com/watch?v=yts1")
        try expectEqual(tt.downloadURL, AnalyticsCore.postURL(for: tt))

        var f = GalleryFilter()
        try expectEqual(f.apply(to: lib).count, 3)

        f.formatFilter = .tiktok
        try expectEqual(f.apply(to: lib).map(\.postId), ["tt1"])

        f.formatFilter = .ytShorts
        try expectEqual(f.apply(to: lib).map(\.postId), ["yts1"])

        f.formatFilter = .ytLong
        try expectEqual(f.apply(to: lib).map(\.postId), ["ytl1"])

        f.formatFilter = .all
        f.searchText = "deafacademy"
        try expectEqual(f.apply(to: lib).map(\.postId), ["ytl1"], "Search must match creator handle case-insensitively")

        f.searchText = "finger"
        try expectEqual(f.apply(to: lib).map(\.postId), ["tt1"], "Search must match video title")

        // VideoSnapshot decoding on Video
        let snapJSON: [String: Any] = [
            "platform": "youtube",
            "postId": "vid999",
            "creatorId": "c1",
            "handle": "DeafAcademy",
            "checkedAt": 1_700_200_000.0,
            "hashtags": ["asl"],
            "downloaded": false,
            "views": 15_000,
            "snapshots": [
                ["checkedAt": 1_700_000_000.0, "views": 5_000, "likes": 200],
                ["checkedAt": 1_700_100_000.0, "views": 10_000, "likes": 450],
                ["checkedAt": 1_700_200_000.0, "views": 15_000, "likes": 700],
            ],
        ]
        let snapVideo = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: snapJSON))
        try expectEqual(snapVideo.snapshots?.count, 3)
        try expectEqual(snapVideo.snapshots?.first?.views, 5_000)
        try expectEqual(snapVideo.snapshots?.last?.views, 15_000)

        // Platform detection and the catalog download receipt contract
        try expect(ContentClassifier.isYouTubeURL("https://www.youtube.com/shorts/abc12345"), "Should detect YT Shorts URL")
        try expect(ContentClassifier.isYouTubeURL("https://youtu.be/abc12345"), "Should detect youtu.be URL")
        try expect(!ContentClassifier.isYouTubeURL("https://www.tiktok.com/@a/video/123"), "TikTok URL is not YouTube")

        let recorded = RecordingBox<[String]>()
        let command = MediaDownloadCommand(bucket: .content, url: "https://www.youtube.com/shorts/abc12345",
                                           topic: "asl", handle: CreatorHandle("DeafAcademy"), credential: nil)
        let ytOut = try await CatalogClient.downloadVideo(command) { args in
            await recorded.append(args)
            return Data(#"{"savedPath":"/tmp/source.mp4"}"#.utf8)
        }
        try expectEqual(ytOut.savedPath, "/tmp/source.mp4")
        let allArgs = await recorded.snapshot()
        try expectEqual(
            allArgs.first,
            ["download-url", "--handle=DeafAcademy", "--topic=asl", "--content", "--report", "--", "https://www.youtube.com/shorts/abc12345"]
        )
    }

    private static func testFunctionalInvariantsAndCombinators() async throws {
        // 1. Strict Platform decoding rejects unknown values rather than silently fabricating .tiktok
        var rejectedUnknownPlatform = false
        do {
            _ = try JSONDecoder().decode(Platform.self, from: Data("\"instagram\"".utf8))
        } catch {
            rejectedUnknownPlatform = true
        }
        try expect(rejectedUnknownPlatform, "Unknown platform string must fail decoding instead of defaulting to .tiktok")

        // 2. Algebraic LocalMedia, ViewMomentum, AdOverrideState, and pre-decoded deconstruction on Video
        let richJSON: [String: Any] = [
            "platform": "tiktok",
            "postId": "alg1",
            "creatorId": "c1",
            "handle": "SignLab",
            "checkedAt": 1_700_100_000.0,
            "hashtags": ["asl"],
            "downloaded": true,
            "moviePath": "/tmp/asl/Ads/alg1/source.mp4",
            "previousViews": 10_000,
            "previousViewsAt": 1_700_000_000.0,
            "viewsDelta": 5_000,
            "viewsDeltaPercent": 0.5,
            "adOverride": false,
            "deconstructionJson": #"{"hookType":"POV","hookSummary":"Starts mid-sign","creativeFormat":"UGC talking head","marketingAngle":"Fast daily practice","appRevealTiming":"0-3s","cta":"Try free","onScreenHookText":["Learn ASL"],"transcriptExcerpt":"Watch this","generatedByModel":false}"#,
        ]
        let richVideo = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: richJSON))
        try expectEqual(richVideo.localMedia, .downloaded(URL(fileURLWithPath: "/tmp/asl/Ads/alg1/source.mp4")))
        try expectEqual(richVideo.adOverrideState, .organic)
        try expect(richVideo.isConfirmedAd, "/Ads/ path should mark video as confirmed ad")
        try expect(!richVideo.isLikelyAd, "Explicit .organic override must win over confirmed ad markers")
        try expectEqual(richVideo.momentum?.viewsDelta, 5_000)
        try expectEqual(richVideo.deconstruction?.hookType, "POV")

        // Contradictory wire payload (downloaded=true, moviePath=nil) normalizes safely to .remote
        let badMedia = LocalMedia(downloaded: true, moviePath: nil)
        try expectEqual(badMedia, .remote)

        // 3. Host-validated YouTube URL classifier rejects spoofed query params
        try expect(ContentClassifier.isYouTubeURL("https://www.youtube.com/watch?v=dQw4w9WgXcQ"), "Standard watch URL")
        try expect(ContentClassifier.isYouTubeURL("https://m.youtube.com/shorts/AbCdEf12345"), "Mobile Shorts URL")
        try expect(ContentClassifier.isYouTubeURL("https://youtu.be/dQw4w9WgXcQ"), "Short youtu.be URL")
        try expect(!ContentClassifier.isYouTubeURL("https://evil.example/?r=youtube.com/watch?v=123"), "Must reject spoofed query host")
        try expect(!ContentClassifier.isYouTubeURL("javascript:youtube.com/"), "Must reject non-HTTP scheme")

        // 4. Pure combinators: Sequence.uniqued(by:), concurrentCompactMapValues, total quantile
        let deduped = ["ASL", "asl", "Signing", "signing", "Deaf"].uniqued { $0.lowercased() }
        try expectEqual(deduped, ["ASL", "Signing", "Deaf"])
        let mapped = await concurrentCompactMapValues(["a", "b", "a", "c"], maxConcurrency: 2) { key in
            key == "b" ? nil : key.uppercased()
        }
        try expectEqual(mapped, ["a": "A", "c": "C"])
        try expectEqual(AnalyticsCore.quantile(count: 0, fraction: 0.5) { _ in 0 }, nil)
        try expectEqual(AnalyticsCore.quantile(count: 4, fraction: -1.0) { Double(($0 + 1) * 10) }, 10.0)
        try expectEqual(AnalyticsCore.quantile(count: 4, fraction: 2.0) { Double(($0 + 1) * 10) }, 40.0)

        // 5. Deterministic YouTubeLocalScraper.parseVideos with explicit `now`
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let fakePage = FirecrawlLocalScraper.PageResult(
            markdown: "[Learn ASL Fast](https://www.youtube.com/watch?v=abcDEF12345) 12K views 4 days ago /@SignTeacher",
            html: "",
            links: []
        )
        let parsedPosts = YouTubeLocalScraper.parseVideos(from: fakePage, now: fixedNow)
        try expectEqual(parsedPosts.count, 1)
        try expectEqual(parsedPosts[0].postId, "abcDEF12345")
        try expectEqual(parsedPosts[0].publishedAt, fixedNow.addingTimeInterval(-4 * 86_400))

        // 6. ResearchSessionStore surfaces corrupt JSON via Result & FirecrawlKeyStore honors injected environment
        let suiteName = "SMAnalysis.FPTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data("not valid json".utf8), forKey: "SMAnalysis.researchSessionProfiles")
        if case .success = ResearchSessionStore.loadProfilesResult(defaults: defaults) {
            throw TestFailure(description: "Corrupt profile JSON must return .failure from loadProfilesResult")
        }

        let env = ["FIRECRAWL_API_KEY": "fc-secret", "FIRECRAWL_API_URL": "http://localhost:9999"]
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: defaults, environment: env), .cloud)
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: defaults, environment: env), "http://localhost:9999")
    }

    private static func testCommentOpportunityAnalyzer() async throws {
        // 1. Pre-processing filter: ignore < 5 chars and emoji-only comments
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("hi"), .ignoredTooShort)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("  ok  "), .ignoredTooShort)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("nice"), .ignoredTooShort)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("🔥🔥🔥🔥🔥"), .ignoredEmojiOnly)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter(" 😂 ❤️ 👍 🙌 ✨ "), .ignoredEmojiOnly)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("12345"), .accept("12345"))
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("  @brand "), .accept("@brand"))
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("@sign_coach"), .accept("@sign_coach"))
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("pc_web_explorePage_topics_comedy"), .ignoredInternalKey)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("Web_explorePage_dynamicCategories_celebTV"), .ignoredInternalKey)
        try expectEqual(CommentOpportunityAnalyzer.evaluateFilter("explore.page.topics.comedy"), .ignoredInternalKey)

        // 2. Three opportunity sources: frustration, request, mention ("i use", "@", "website", "app")
        let videoJSON: [String: Any] = [
            "platform": "tiktok",
            "postId": "opp1",
            "creatorId": "c1",
            "handle": "SignCoach",
            "checkedAt": 1_700_000_000.0,
            "hashtags": ["asl"],
            "downloaded": false,
            "savedComments": [
                ["commentId": "c1", "text": "nice", "likes": 1, "scrapedAt": 1.0],
                ["commentId": "c2", "text": "🔥🔥🔥🔥🔥", "likes": 2, "scrapedAt": 1.0],
                ["commentId": "c3", "text": "This app is so frustrating and doesn't work", "likes": 50, "scrapedAt": 1.0],
                ["commentId": "c4", "text": "Please add offline mode for Android", "likes": 40, "scrapedAt": 1.0],
                ["commentId": "c5", "text": "I use Duolingo every morning", "likes": 30, "scrapedAt": 1.0],
                ["commentId": "c6", "text": "Check @aslcoach for lessons", "likes": 25, "scrapedAt": 1.0],
                ["commentId": "c7", "text": "Visit their website for charts", "likes": 20, "scrapedAt": 1.0],
                ["commentId": "c8", "text": "Best app for learning fast", "likes": 15, "scrapedAt": 1.0],
                ["commentId": "c9", "text": "I am so happy with this video", "likes": 10, "scrapedAt": 1.0],
            ],
        ]
        let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: videoJSON))
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])

        try expectEqual(report.totalRawComments, 9)
        try expectEqual(report.ignoredTooShortCount, 1)
        try expectEqual(report.ignoredEmojiOnlyCount, 1)
        try expectEqual(report.processedCommentCount, 7)

        try expectEqual(report.frustrations.map(\.commentText), ["This app is so frustrating and doesn't work"])
        try expectEqual(report.requests.map(\.commentText), ["Please add offline mode for Android"])

        let mentionTriggers = Set(report.mentions.map(\.matchedTrigger))
        try expect(mentionTriggers.contains("i use"), "Should match 'i use'")
        try expect(mentionTriggers.contains("@"), "Should match '@'")
        try expect(mentionTriggers.contains("website"), "Should match 'website'")
        try expect(mentionTriggers.contains("app"), "Should match 'app'")
        try expectEqual(report.mentions.count, 5, "Should match 5 mention comments and NOT 'happy'")

        // 3. Batch scraping only scrapes the passed breakout videos & filters junk
        let v1 = try decodeVideo(platform: "tiktok", postId: "top1", handle: "SignStar")
        let requestedURLs = RecordingBox<String>()
        let scrapedMap = await CommentMiner.scrapeCommentsForVideos(
            [v1],
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in
                if let body = req.httpBody,
                   let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                   let u = obj["url"] as? String {
                    await requestedURLs.append(u)
                }
                let html = #"{"comments":[{"text":"ok"},{"text":"😂😂😂😂😂"},{"text":"I use Lingvano instead!"}]}"#
                let data = try JSONSerialization.data(withJSONObject: [
                    "data": ["markdown": "", "rawHtml": html, "html": html, "links": []]
                ])
                return (data, makeHTTPResponse(url: req.url!, status: 200))
            }
        )
        let urls = await requestedURLs.snapshot()
        try expectEqual(urls.count, 1)
        try expectEqual(try scrapedMap[v1.postKey]?.get().map(\.text), ["I use Lingvano instead!"])
    }

    private static func testOpportunitiesBriefsAndExporters() async throws {
        // 1. Entity extraction from "i use", "@handle", and "<Product> app/website"
        let entities = CommentOpportunityAnalyzer.extractMentionedEntities(
            from: "I use Lingvano and @aslcoach instead of this app, way better than Duolingo app"
        )
        try expect(entities.contains("Lingvano"), "Should extract 'Lingvano' after 'I use'")
        try expect(entities.contains("@aslcoach"), "Should extract '@aslcoach'")
        try expect(entities.contains("Duolingo"), "Should extract 'Duolingo' before 'app'")
        try expect(!entities.contains("this"), "Must ignore stop word 'this' before 'app'")

        // 2. Rollup counts + custom keywords per niche
        let vJSON: [String: Any] = [
            "platform": "tiktok",
            "postId": "roll1",
            "creatorId": "c1",
            "handle": "SignCoach",
            "topic": "asl",
            "title": "Learn ASL basics",
            "checkedAt": 1_700_000_000.0,
            "hashtags": ["asl"],
            "downloaded": false,
            "views": 120_000,
            "savedComments": [
                ["commentId": "m1", "text": "I use Lingvano but it's too expensive", "likes": 45, "scrapedAt": 1.0],
                ["commentId": "m2", "text": "Wish Lingvano app had offline finger spelling drills", "likes": 30, "scrapedAt": 1.0],
                ["commentId": "m3", "text": "Check @aslcoach for free tips", "likes": 12, "scrapedAt": 1.0],
            ],
        ]
        let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: vJSON))
        let customKW = try JSONDecoder().decode(
            CustomOpportunityKeyword.self,
            from: Data(#"{"term":"asl","category":"request","phrase":"finger spelling"}"#.utf8)
        )
        let report = CommentOpportunityAnalyzer.analyze(videos: [video], customKeywords: [customKW])
        try expectEqual(report.mentionRollup.first?.displayName, "Lingvano")
        try expectEqual(report.mentionRollup.first?.mentionCount, 2)
        try expectEqual(report.mentionRollup.first?.frustrationCount, 1)
        try expectEqual(report.mentionRollup.first?.requestCount, 1)
        try expectEqual(report.requests.first?.matchedTrigger, "finger spelling", "Custom niche keyword must match")

        // 3. Opportunity-backed CreativeBrief includes Pain Points section
        let ref = BriefReferenceItem(
            id: video.postKey.description,
            platformLabel: "TikTok",
            handle: "SignCoach",
            title: "Learn ASL basics",
            url: "https://www.tiktok.com/@SignCoach/video/roll1",
            views: 120_000,
            likes: 6_000,
            hookType: "Demo-first",
            rankingWindow: .tiktok,
            creativeFormat: "UGC talking head",
            cta: "Link in bio",
            outlierNote: "3.2× views",
            sampleComments: []
        )
        let brief = CreativeBriefGenerator.instantBrief(
            topic: "asl",
            platform: "TikTok",
            format: .shortForm,
            items: [ref],
            opportunities: report
        )
        try expect(!brief.painPointsAddressed.isEmpty, "Brief should include painPointsAddressed from opportunity report")
        try expect(brief.markdown.contains("## Pain Points & Audience Requests Addressed"), "Markdown should render pain points section")
        try expect(brief.markdown.contains("Lingvano"), "Markdown should cite top mentioned competitor")

        // 4. CSV & Markdown opportunity export + CatalogClient keyword CLI args
        let csv = ResearchExporter.opportunityReportCSV(report)
        let md = ResearchExporter.opportunityReportMarkdown(report, scopeLabel: "asl")
        try expect(csv.contains("Category,Trigger,Entities,Topic,Creator,Video,Likes,Comment"), "CSV header")
        try expect(csv.contains("Lingvano"), "CSV should include extracted entity")
        try expect(md.contains("## Competitor & Product Mentions"), "Markdown should include rollup table")

        let recorded = RecordingBox<[String: String]>()
        let runner: CLICommandRunner = { args in
            try expectEqual(args.count, 2)
            try expectEqual(args.first, "edit-opportunity-keyword")
            let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
            await recorded.append(try JSONDecoder().decode([String: String].self, from: data))
            return Data()
        }
        try await CatalogClient.addOpportunityKeyword(term: "asl", category: .frustration, phrase: "paywall", runner: runner)
        try await CatalogClient.removeOpportunityKeyword(term: "asl", category: .frustration, phrase: "paywall", runner: runner)
        try expectEqual(await recorded.snapshot(), ["add", "remove"].map {
            ["action": $0, "term": "asl", "category": "frustration", "phrase": "paywall"]
        })
    }

    @MainActor
    private static func testRisingFeedBatchDeconAndOutreach() async throws {
        let now = Date(timeIntervalSince1970: 1_700_500_000)

        // 1. Rising Feed & unread badge tracking with isolated UserDefaults
        let risingJSON: [String: Any] = [
            "platform": "tiktok",
            "postId": "rise1",
            "creatorId": "c1",
            "handle": "SignStar",
            "topic": "asl",
            "title": "ASL #ad breakout",
            "checkedAt": 1_700_490_000.0,
            "firstObservedAt": 1_700_400_000.0,
            "hashtags": ["asl", "ad"],
            "downloaded": false,
            "views": 95_000,
            "likes": 5_000,
            "previousViews": 40_000,
            "viewsDelta": 55_000,
            "viewsDeltaPercent": 1.375,
        ]
        let risingVideo = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: risingJSON))
        let peerVideos = try (1...5).map { idx in
            try decodeVideo(platform: "tiktok", postId: "peer\(idx)", handle: "Peer\(idx)", title: "Peer \(idx)", views: 1_000 + idx * 100, likes: 50)
        }
        let lib = Library(videos: [risingVideo] + peerVideos)

        let suiteName = "SMAnalysis.RisingTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var reads = RisingFeedReadState(defaults: defaults)
        let initial = RisingFeedSnapshot(library: lib, scope: .anonymous, lastSeenAt: reads.lastSeenAt(in: .anonymous), now: now)
        try expectEqual(initial.unreadCount, 1)
        let feedItems = initial.items
        try expectEqual(feedItems.first?.id, risingVideo.postKey)
        try expect(feedItems.first?.kinds.contains(.momentum) == true, "Must flag positive viewsDelta as momentum")
        try expect(feedItems.first?.kinds.contains(.newAd) == true, "Must flag recent ad")
        let expectedEng = 5_000.0 / 95_000.0
        try expect(abs((feedItems.first?.engagementRate ?? -1) - expectedEng) < 0.0001, "RisingFeedItem.engagementRate must compute (likes + comments + shares) / views")
        let weightedMetrics = EngagementMetrics(views: 100_000, likes: 4_000, comments: 500, shares: 500)
        try expect(abs((weightedMetrics.engagementRate ?? -1) - 0.05) < 0.0001, "Standard engagement must equal 5.0%")
        try expect(abs((weightedMetrics.weightedEngagementRate ?? -1) - 0.08) < 0.0001, "Weighted engagement must equal (4000 + 1500 + 2500) / 100000 = 8.0%")
        let likesOnlyMetrics = EngagementMetrics(views: 100_000, likes: 4_000, comments: nil, shares: nil)
        try expectEqual(likesOnlyMetrics.engagementRate, likesOnlyMetrics.weightedEngagementRate, "Likes-only videos must match across standard and weighted engagement")

        reads.markAllSeen(in: .anonymous, through: now, defaults: defaults)
        try expectEqual(RisingFeedSnapshot(library: lib, scope: .anonymous, lastSeenAt: reads.lastSeenAt(in: .anonymous), now: now).unreadCount, 0)

        // 2. BatchDeconstructionRunner downloads missing videos, deconstructs, persists & tags
        let runner = BatchDeconstructionRunner()
        let downloadedBox = RecordingBox<PostKey>()
        let taggedBox = RecordingBox<PostKey>()
        let stubDecon = CreativeDeconstruction(
            hookType: "Demo-first",
            hookSummary: "Shows sign immediately",
            creativeFormat: "App screen demo",
            marketingAngle: "Fast daily practice",
            appRevealTiming: "0-3s",
            cta: "Try free",
            onScreenHookText: ["Learn ASL"],
            transcriptExcerpt: "Watch this",
            generatedByModel: false
        )
        var attachedJSON = risingJSON
        attachedJSON["downloaded"] = true
        attachedJSON["moviePath"] = "/tmp/source.mp4"
        let attached = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: attachedJSON))
        var current = risingVideo
        let task = runner.start(
            videos: [risingVideo],
            limit: 5,
            dependencies: BatchDeconstructionDependencies(
                downloadVideo: { video in
                    await downloadedBox.append(video.postKey)
                    current = attached
                    return MediaDownloadReceipt(savedPath: "/tmp/source.mp4")
                },
                latestVideo: { _ in current },
                deconstruct: { video in
                    try expectEqual(video.moviePath, "/tmp/source.mp4")
                    return stubDecon
                },
                reconcileLesson: { _ in },
                tagVideo: { video, _ in
                    await taggedBox.append(video.postKey)
                    return CreativeTagReceipt()
                }
            )
        )
        await task?.value
        guard case .finished(let completed, let failed, let skipped, _) = runner.state else {
            throw TestFailure(description: "Expected .finished state, got \(runner.state)")
        }
        try expectEqual(completed, 1)
        try expectEqual(failed, 0)
        try expectEqual(skipped, 0)
        try expectEqual(await downloadedBox.snapshot(), [risingVideo.postKey])
        try expectEqual(await taggedBox.snapshot(), [risingVideo.postKey])

        // 3. CreatorOutreachDrafter embeds standout video, breakout ratio, and hook style
        let creator = try decodeCreator(
            id: "c1",
            displayName: "SignStar",
            accounts: [("tiktok", "SignStar", 10_000)]
        )
        let hookVideoJSON: [String: Any] = [
            "platform": "tiktok",
            "postId": "hv1",
            "creatorId": "c1",
            "handle": "SignStar",
            "title": "3 ASL signs every beginner misses",
            "hookType": "Problem / Agitation",
            "checkedAt": 1_700_000_000.0,
            "hashtags": ["asl"],
            "downloaded": false,
            "views": 120_000,
        ]
        let hookVideo = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: hookVideoJSON))
        let outreachLib = Library(creators: [creator], videos: [hookVideo])
        let dm = CreatorOutreachDrafter.instantDraft(
            evidence: OutreachEvidence(creator: creator, library: outreachLib),
            settings: OutreachSettings(tone: .paidUGC, productContext: "SignFlow ASL app")
        )
        try expect(dm.message.contains("3 ASL signs every beginner misses"), "DM must reference standout video title")
        let expectedRatio = 12.0.formatted(.number.precision(.fractionLength(1))) + "×"
        try expect(dm.message.contains(expectedRatio), "DM must mention the localized Views ÷ Followers ratio")
        try expect(dm.message.contains("problem / agitation"), "DM must reference creator's hook style")
        try expect(dm.message.contains("SignFlow ASL app"), "DM must include product context")
    }

    private static func testWatchEvidenceBoundaries() throws {
        func parse(_ html: String) -> YouTubeVideoDetails {
            YouTubeLocalScraper.parseWatchPageDetails(html: html, expectedVideoID: "first000001")
        }
        let details = #"{"videoId":"first000001","title":"Primary","viewCount":42,"likeCount":7}"#
        func player(_ fields: String, attributes: String = "") -> String {
            "<script" + attributes + ">var ytInitialPlayerResponse={\"videoDetails\":" + fields + "};</script>"
        }
        for (raw, expected) in [("true", nil), ("false", nil), ("1.5", nil), ("-1", nil),
                                ("0", 0), ("42", 42), (#""42""#, 42)] {
            let parsed = parse(player(#"{"videoId":"first000001","viewCount":\#(raw),"likeCount":\#(raw)}"#))
            try expectEqual(parsed.views, expected, raw)
            try expectEqual(parsed.likes, expected, raw)
        }
        let actionData = #"<script>var ytInitialData={"contents":{"twoColumnWatchNextResults":{"results":{"results":{"contents":[{"videoPrimaryInfoRenderer":{"videoActions":{"likeCount":7.5,"accessibilityLabel":"Like this video along with 42 other people"}}}]}}}}};</script>"#
        try expectEqual(parse(player(#"{"videoId":"first000001"}"#) + actionData).likes, 42)

        let meta = "<meta content='Page title' name='title'>"
        for decoy in ["<template><meta name=\"title\" content=\"Example\"></template>",
                      "<!--<title>Example</title>-->", "<script>const example='<title>Example</title>';</script>"] {
            try expectEqual(parse(decoy + meta).title, "Page title")
            try expectEqual(parse(decoy + meta + player(details)).title, "Primary")
            try expectEqual(parse(decoy + "<title>Page title - YouTube</title>").title, "Page title")
        }
        try expectEqual(parse(player(details, attributes: " data-note=' src=x type=text/plain'")).views, 42)
        for external in [" src", " src='other.js'", " type='text/plain'"] {
            try expectEqual(parse(player(details, attributes: external)).views, nil)
        }
        let idless = #"{"videoDetails":{"viewCount":777,"lengthSeconds":60}}"#
        try expectEqual(parse(idless).views, 777)
        try expectEqual(parse(idless).lengthSeconds, nil)
        for (root, nested) in [("foreign0001", "first000001"), ("first000001", "foreign0001"), ("foreign0001", "")] {
            let id = nested.isEmpty ? "" : #""videoId":"\#(nested)","#
            let response = #"{"videoId":"\#(root)","videoDetails":{\#(id)"viewCount":777}}"#
            try expect(!parse(response).hasAnyValue, response)
        }
        let foreignPlayer = player(details.replacingOccurrences(of: "first000001", with: "foreign0001"))
        let requested = player(details)
        for page in [foreignPlayer + requested, requested + foreignPlayer] {
            try expectEqual(parse(page).views, 42)
            try expectEqual(parse(page.replacingOccurrences(of: "</script><script>", with: "")).views, 42)
        }
        try expect(!parse(foreignPlayer).hasAnyValue, "Foreign-only player supplied metadata")
        let matching = #"{"videoId":"first000001","videoDetails":{"viewCount":777,"lengthSeconds":60}}"#
        try expectEqual(parse(matching).views, 777)
        try expectEqual(parse(matching).lengthSeconds, 60)

        // Unidentified assignments cannot hide a foreign identity or prevent a title-only fallback.
        let idlessPlayer = player(#"{"viewCount":999}"#)
        for assignments in [idlessPlayer + foreignPlayer, foreignPlayer + idlessPlayer] {
            try expect(!parse(meta + assignments).hasAnyValue, "Unmatched page supplied another video's metadata")
        }
        try expectEqual(parse(meta + idlessPlayer).title, "Page title")

        // Choose the actions for this video independently of assignment order.
        let boundAction = actionData.replacingOccurrences(of: #"{"contents":"#, with:
            #"{"currentVideoEndpoint":{"watchEndpoint":{"videoId":"first000001"}},"contents":"#)
        let otherAction = boundAction.replacingOccurrences(of: "first000001", with: "foreign0001")
            .replacingOccurrences(of: "42 other", with: "99 other")
        let plainPlayer = player(#"{"videoId":"first000001"}"#)
        for actions in [otherAction + boundAction, boundAction + otherAction] {
            try expectEqual(parse(plainPlayer + actions).likes, 42)
            try expectEqual(parse(plainPlayer + actions.replacingOccurrences(of: "</script><script>", with: "")).likes, 42)
        }
        try expectEqual(parse(plainPlayer + otherAction).likes, nil)

        let description = #"{"videoDetails":{"videoId":"first000001","viewCount":42,"shortDescription":"<meta name='title' content='Code example'> <title>Example</title>"}}"#
        for response in [description, "<script>" + description + "</script>"] {
            try expectEqual(parse(response).title, nil)
            try expectEqual(parse(response).views, 42)
            try expectEqual(parse(meta + response).title, "Page title")
        }
        let body = "<body><svg><title>Play</title></svg><meta name='title' content='Body example'></body>"
        try expectEqual(parse("<html><head></head>" + body + "</html>").title, nil)
        try expectEqual(parse("<svg><title>Play</title></svg>").title, nil)
        let document = "<!doctype html><html><head><title>Actual title - YouTube</title></head>" + body + "</html>"
        try expectEqual(parse(document).title, "Actual title")
        try expectEqual(parse(document + requested).title, "Primary")
    }

    private static func testPlayerWindowMembership() async throws {
        let firstID = "first000001"
        let ids = (1...100).map { String(format: "short%06d", $0) }
        let reels: [[String: Any]] = ids.map { ["reelItemRenderer": ["videoId": $0]] }
        let caption = "Coffee #shorts"
        func card(_ title: String) -> [String: Any] {
            ["videoRenderer": ["videoId": firstID, "title": ["simpleText": title]]]
        }
        func player(_ fields: String) -> String {
            "<script>var ytInitialPlayerResponse={\"videoDetails\":{\"videoId\":\"" + firstID + "\"" + fields + "}};</script>"
        }
        func checkWindow(_ window: RankingWindow, rows: [[String: Any]], watch: String,
                         expectedIDs: [String], frozen: Set<String> = []) async throws -> [NichePost] {
            let json = try JSONSerialization.data(withJSONObject: ["contents": rows])
            let search = "<script>var ytInitialData=" + String(decoding: json, as: UTF8.self) + ";</script>"
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: window,
                localBaseURL: "http://fixture.invalid", skipEnrichmentIDs: frozen, now: Date(timeIntervalSince1970: 2000)) { request in
                let url = request.url!
                let body = url.path == "/results" ? search : (url.path == "/watch" && url.query == "v=" + firstID ? watch : "")
                return (Data(body.utf8), makeHTTPResponse(url: url))
            }
            let complete = expectedIDs.count == 100
            try expectEqual(scrape.posts.map(\.postId), expectedIDs)
            try expectEqual(scrape.isComplete, complete)
            _ = try await CatalogClient.syncWindow(term: "coffee", window: window, posts: scrape.posts, source: "fixture",
                session: .anonymous, complete: scrape.isComplete, now: scrape.observedAt) { args in
                try expectEqual(args.first, "sync-window")
                let file = try Data(contentsOf: URL(fileURLWithPath: args[1]))
                let payload = try JSONSerialization.jsonObject(with: file) as? [String: Any]
                let entries = payload?["entries"] as? [[String: Any]]
                try expectEqual(entries?.compactMap { ($0["video"] as? [String: Any])?["postId"] as? String }, expectedIDs)
                try expectEqual(payload?["complete"] as? Bool, complete)
                try expectEqual(payload?["prune"] as? Bool, complete)
                return Data(#"{"saved":0,"skippedFrozenFavorites":0,"prunedCount":0,"droppedFavorites":0,"top50Count":0,"top100Count":0,"errors":[]}"#.utf8)
            }
            return scrape.posts
        }

        let titledPlayer = player(#","title":"Coffee #shorts","lengthSeconds":60,"viewCount":42"#)
        for title in ["", caption] {
            let rows = [card(title)] + reels
            let shorts = try await checkWindow(.youtubeShorts, rows: rows, watch: titledPlayer, expectedIDs: [firstID] + ids.prefix(99))
            try expectEqual(shorts.first?.caption, caption)
            try expectEqual(shorts.first?.hashtags, ["shorts"])
            _ = try await checkWindow(.youtubeLong, rows: rows, watch: titledPlayer, expectedIDs: [])
        }
        let frozenRows = Array(reels.prefix(50)) + [card("")] + Array(reels.dropFirst(50))
        let frozen = try await checkWindow(.youtubeShorts, rows: frozenRows, watch: titledPlayer,
            expectedIDs: Array(ids.prefix(50)) + [firstID] + Array(ids[50..<99]), frozen: [firstID])
        try expectEqual(frozen[50].views, nil)
        try expectEqual(frozen[50].caption, "")

        let titleOnly = player(#","title":"Title from sparse player""#)
        let longPlayer = player(#","lengthSeconds":1564,"viewCount":42"#)
        let firstReel = ["reelItemRenderer": ["videoId": firstID]]
        let rows = [reels[0], firstReel] + Array(reels.dropFirst())
        for assignments in [titleOnly + longPlayer, longPlayer + titleOnly] {
            for html in [assignments, assignments.replacingOccurrences(of: "</script><script>", with: "")] {
                let details = YouTubeLocalScraper.parseWatchPageDetails(html: html, expectedVideoID: firstID)
                try expectEqual(details.title, "Title from sparse player")
                try expectEqual(details.views, 42)
                try expectEqual(details.lengthSeconds, 1564)
                _ = try await checkWindow(.youtubeShorts, rows: rows, watch: html, expectedIDs: [ids[0]])
            }
        }
        // Incompatible player durations also block a weak search card in either window.
        let shortPlayer = player(#","lengthSeconds":60"#)
        for html in [shortPlayer + longPlayer, longPlayer + shortPlayer] {
            _ = try await checkWindow(.youtubeShorts, rows: [card(caption)] + reels, watch: html, expectedIDs: [])
            _ = try await checkWindow(.youtubeLong, rows: [card("")], watch: html, expectedIDs: [])
        }
        let otherTitle = player(#","title":"Coffee brewing""#)
        for html in [titledPlayer + otherTitle, otherTitle + titledPlayer] {
            _ = try await checkWindow(.youtubeShorts, rows: [card("")] + reels, watch: html, expectedIDs: [])
        }
        let anotherShort = player(#","title":"Brewing #shorts""#)
        _ = try await checkWindow(.youtubeShorts, rows: [card("")] + reels, watch: titledPlayer + anotherShort,
                                  expectedIDs: [firstID] + ids.prefix(99))
    }

    private static func testScrapeTimestampPayloads() async throws {
        let now = Date(timeIntervalSince1970: 1000.75)
        guard let ancient = YouTubeLocalScraper.parseRelativeDate("9223372036854775807 years ago", now: now) else {
            throw TestFailure(description: "Expected an out-of-range relative date")
        }
        let dates = [ancient, Date(timeIntervalSince1970: 999.5), Date(timeIntervalSince1970: 1001)]
        let posts = dates.enumerated().map { offset, date in
            NichePost(rank: offset + 1, platform: .youtube, postId: "sample00" + String(offset),
                      handle: CreatorHandle("author"), session: .anonymous, caption: "Sample", postUrl: "",
                      thumbnailUrl: nil, publishedAt: date, hashtags: [], views: 42, likes: nil, comments: nil, shares: nil)
        }
        for seconds in [1000, 253_402_300_799] {
            let observation = seconds == 1000 ? now : Date(timeIntervalSince1970: Double(seconds))
            let runner: CLICommandRunner = { args in
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1])))
                let videos: [[String: Any]]
                let result: String
                if args.first == "sync-window", let window = json as? [String: Any], let entries = window["entries"] as? [[String: Any]] {
                    try expectEqual(window["scrapedAt"] as? Int, seconds)
                    videos = entries.compactMap { $0["video"] as? [String: Any] }
                    result = #"{"saved":3,"skippedFrozenFavorites":0,"prunedCount":0,"droppedFavorites":0,"top50Count":3,"top100Count":0,"errors":[]}"#
                } else if args.first == "record-checks", let checks = json as? [[String: Any]] {
                    try expectEqual(checks.compactMap { $0["checkedAt"] as? Int }, [seconds, seconds, seconds])
                    videos = checks.flatMap { $0["videos"] as? [[String: Any]] ?? [] }
                    result = "3"
                } else { throw TestFailure(description: "Unexpected payload") }
                try expectEqual(videos.map { $0["publishedAt"] as? Int }, [nil, 999, seconds == 1000 ? nil : 1001])
                return Data(result.utf8)
            }
            _ = try await CatalogClient.syncWindow(term: "coffee", window: .youtubeLong, posts: posts, source: "test",
                                                   session: .anonymous, now: observation, runner: runner)
            _ = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "test", session: .anonymous,
                                                     now: observation, runner: runner)
        }
        let forbidden: CLICommandRunner = { _ in throw TestFailure(description: "Invalid clock reached CLI") }
        for invalid in [Date(timeIntervalSince1970: .infinity), Date(timeIntervalSince1970: 253_402_300_800)] {
            do {
                _ = try await CatalogClient.syncWindow(term: "coffee", window: .youtubeLong, posts: posts, source: "test",
                                                       session: .anonymous, now: invalid, runner: forbidden)
                throw TestFailure(description: "Invalid observation time accepted")
            } catch let error as CocoaError where error.code == .coderInvalidValue {}
            do {
                _ = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "test", session: .anonymous,
                                                         now: invalid, runner: forbidden)
                throw TestFailure(description: "Invalid observation time accepted")
            } catch let error as CocoaError where error.code == .coderInvalidValue {}
        }
    }

    @MainActor
    private static func testVideoStatEnrichmentAndMerge() async throws {
        // 1. YouTube watch-page HTML parser extracts title, exact views, likes, publishDate, and ownerProfileUrl @handle
        let ytHTML = """
        <meta name="title" content="Things people with ADHD have a hard time with">{"videoDetails":{"viewCount":"166788"},"microformat":{"playerMicroformatRenderer":{"publishDate":"2026-11-23T05:02:51-08:00","ownerProfileUrl":"http://www.youtube.com/@lifeactuator"}},"likeCount":"6713","canonicalBaseUrl":"/@otherchannel"}
        """
        let ytDetails = YouTubeLocalScraper.parseWatchPageDetails(html: ytHTML)
        try expectEqual(ytDetails.title, "Things people with ADHD have a hard time with")
        try expectEqual(ytDetails.views, 166_788)
        try expectEqual(ytDetails.likes, 6_713)
        try expectEqual(ytDetails.handle, CreatorHandle("lifeactuator"), "ownerProfileUrl must take precedence over canonicalBaseUrl")
        try expect(ytDetails.publishedAt != nil, "Must parse ISO-8601 publishDate")

        let related = #"<script>var related={"videoId":"another0001","viewCount":"777"};</script>"#
        for assignment in ["=", " =", "= ", " = ", "\n=\t"] {
            for count in ["1943", "0"] {
                let player = "<script>window[\"ytInitialPlayerResponse\"]" + assignment
                    + #"{"videoDetails":{"videoId":"first000001","lengthSeconds":"1564","viewCount":"\#(count)"}}; var tail={};</script>"#
                for html in [related + player, player + related] {
                    let result = YouTubeLocalScraper.parseWatchPageDetails(html: html, expectedVideoID: "first000001")
                    try expectEqual(result.views, Int(count))
                    try expectEqual(result.lengthSeconds, 1564)
                }
            }
        }
        let decoy = #"ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","lengthSeconds":"60"}}"#
        let primary = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","lengthSeconds":"1564","likeCount":"42"},"microformat":{"playerMicroformatRenderer":{"ownerProfileUrl":"https://www.youtube.com/@author"}}};</script>"#
        let foreign = #"<script>var related={"videoId":"other000001","likeCount":"777","ownerProfileUrl":"https://www.youtube.com/@other"};</script>"#
        for wrapper in ["<script>var sample='\(decoy)';</script>", "<script>// \(decoy)\n</script>",
                        "<script>/* \(decoy) */</script>", "<!--<script>\(decoy)</script>-->",
                        "<script src='external.js'>\(decoy)</script>", "<script>other.\(decoy);</script>",
                        "<script type='text/plain'>\(decoy)</script>", "<template><template></template><script>\(decoy)</script></template>",
                        "<noscript><script>\(decoy)</script></noscript>"] {
            let parsed = YouTubeLocalScraper.parseWatchPageDetails(html: foreign + wrapper + primary, expectedVideoID: "first000001")
            try expectEqual(parsed.lengthSeconds, 1564)
            try expectEqual(parsed.likes, 42)
            try expectEqual(parsed.handle, CreatorHandle("author"))
        }

        let customElement = "<template-example>" + primary + "</template-example>"
        try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: customElement, expectedVideoID: "first000001").lengthSeconds, 1564)
        let malformed = primary.replacingOccurrences(of: #""1564""#, with: "true")
        try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: malformed, expectedVideoID: "first000001").lengthSeconds, nil)
        let unidentified = foreign.replacingOccurrences(of: #""videoId":"other000001","#, with: "")
        let unbound = YouTubeLocalScraper.parseWatchPageDetails(html: unidentified, expectedVideoID: "first000001")
        try expectEqual(unbound.handle, nil)
        try expectEqual(unbound.likes, nil)
        let actionPlayer = #"<script>window.ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001"}};</script>"#
        let actionData = #"<script>var ytInitialData={"contents":{"twoColumnWatchNextResults":{"results":{"results":{"contents":[{"videoPrimaryInfoRenderer":{"videoActions":{"accessibilityLabel":"Like this video along with 1,234 other people"}}}]}}}},"currentVideoEndpoint":{"watchEndpoint":{"videoId":"first000001"}}};</script>"#
        try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: foreign + actionPlayer + actionData, expectedVideoID: "first000001").likes, 1_234)
        let unrelatedActions = actionData.replacingOccurrences(of: "first000001", with: "other000001")
        try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: actionPlayer + unrelatedActions, expectedVideoID: "first000001").likes, nil)

        let ytFallbackHTML = #"like this video along with 5,029 other people "uploadDate":"2025-05-01""#
        let ytFallback = YouTubeLocalScraper.parseWatchPageDetails(html: ytFallbackHTML)
        try expectEqual(ytFallback.likes, 5_029)
        try expect(ytFallback.publishedAt != nil, "Must parse YYYY-MM-DD uploadDate")

        // 2. TikTok date, caption, hashtags & stats parser + enrichTikTokPosts
        let anchor = Date(timeIntervalSince1970: 1_760_000_000)
        try expect(FirecrawlLocalScraper.parseTikTokDate("2025-4-12", now: anchor) != nil, "Should parse YYYY-M-D")
        try expectEqual(FirecrawlLocalScraper.parseTikTokDate("3d ago", now: anchor), anchor.addingTimeInterval(-3 * 86_400))
        let ttHTML = #"{"desc":"What was the thing that always distracted you? #adhd #focus","playCount":"4800000","diggCount":"173200","commentCount":"1310","shareCount":"23100","createTime":"1763062469"}"#
        let ttStats = FirecrawlLocalScraper.parseTikTokVideoStats(html: ttHTML)
        try expectEqual(ttStats.caption, "What was the thing that always distracted you? #adhd #focus")
        try expectEqual(ttStats.hashtags, ["adhd", "focus"])
        try expectEqual(ttStats.views, 4_800_000)
        try expectEqual(ttStats.likes, 173_200)
        try expectEqual(ttStats.comments, 1_310)
        try expectEqual(ttStats.shares, 23_100)
        try expectEqual(ttStats.publishedAt, Date(timeIntervalSince1970: 1_763_062_469))

        let rawTTPost = NichePost(
            rank: 1,
            platform: .tiktok,
            postId: "7572295596321656096",
            handle: CreatorHandle("propeladhd"),
            session: .anonymous,
            caption: "",
            postUrl: "https://www.tiktok.com/@propeladhd/video/7572295596321656096",
            thumbnailUrl: nil,
            publishedAt: nil,
            hashtags: [],
            views: 173_200,
            likes: nil,
            comments: nil,
            shares: nil
        )
        let enrichedTT = await FirecrawlLocalScraper.enrichTikTokPosts([rawTTPost]) { req in
            (Data(ttHTML.utf8), makeHTTPResponse(url: req.url!, status: 200))
        }
        try expectEqual(enrichedTT.first?.views, 4_800_000, "Enrichment must replace card like-count with true playCount")
        try expectEqual(enrichedTT.first?.likes, 173_200)
        try expectEqual(enrichedTT.first?.caption, "What was the thing that always distracted you? #adhd #focus")
        try expectEqual(enrichedTT.first?.hashtags, ["adhd", "focus"])

        // 3. CatalogStore.enrichVideoStats updates YouTube video stats + creator subscriber counts
        let suiteName = "SMAnalysis.EnrichStatsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let cliArgs = RecordingBox<[String]>()
        let store = CatalogStore(
            cliRunner: { args in
                await cliArgs.append(args)
                if args == ["library"] {
                    return Data(#"{"playlists":[],"creators":[],"videos":[],"outliers":[],"nicheSuggestions":[],"nicheCreators":[]}"#.utf8)
                }
                if args.first == "set-followers-batch" {
                    return Data("1\n".utf8)
                }
                return Data(#"{"saved":1,"errors":[]}"#.utf8)
            },
            httpLoader: { req in
                let url = req.url!.absoluteString
                if url.contains("/watch?v=-hMAISUQPag") {
                    return (Data(ytHTML.utf8), makeHTTPResponse(url: req.url!, status: 200))
                }
                if url.contains("/@lifeactuator") {
                    let chHTML = #"{"subscriberCountText":{"simpleText":"84.2K subscribers"}}"#
                    return (Data(chHTML.utf8), makeHTTPResponse(url: req.url!, status: 200))
                }
                return (Data(), makeHTTPResponse(url: req.url!, status: 404))
            },
            defaults: defaults
        )

        let existingVideo = try decodeVideo(
            platform: "youtube",
            postId: "-hMAISUQPag",
            handle: "youtube_shorts",
            title: "Things people with ADHD have a hard time with",
            views: 166_000
        )
        let result = try await store.enrichVideoStats(videos: [existingVideo], topic: "adhd")
        try expectEqual(result.videosUpdated, 1)
        try expectEqual(result.followersUpdated, 1)
        let ran = await cliArgs.snapshot()
        try expect(ran.contains { $0.first == "record-checks" }, "Must save enriched video snapshot")
        try expect(ran.contains { $0.first == "set-followers-batch" }, "Must save resolved creator subscriber count")
    }

    private static func testTop100WindowsPartitioningAndPagination() async throws {
        try expectEqual(RankingWindow.allCases.count, 3)
        try expectEqual(RankingWindow.visibleLimit, 50)
        try expectEqual(RankingWindow.trackedLimit, 100)

        // 1. Decode videos with windowMemberships & rankHistory and verify partitioning (Top 50 visible, #51-100 hidden, dropped favorite frozen)
        let makeMemVideo: (String, Bool, String, Int?, Int) throws -> Video = { postId, fav, status, rank, views in
            var membership: [String: Any] = [
                "term": "adhd",
                "window": "tiktok",
                "status": status,
                "firstSeenAt": 1_700_000_000.0,
                "lastSeenAt": 1_700_259_200.0,
                "daysSeen": 4,
            ]
            if let rank { membership["currentRank"] = rank }
            let obj: [String: Any] = [
                "platform": "tiktok",
                "postId": postId,
                "creatorId": "c-\(postId)",
                "handle": "creator_\(postId)",
                "title": "Video \(postId)",
                "topic": "adhd",
                "checkedAt": 1_700_259_200.0,
                "hashtags": ["adhd"],
                "downloaded": false,
                "favorite": fav,
                "views": views,
                "windowMemberships": [membership],
                "rankHistory": [
                    ["term": "adhd", "window": "tiktok", "scrapedAt": 1_700_000_000.0, "rank": (rank ?? 65) + 4],
                    ["term": "adhd", "window": "tiktok", "scrapedAt": 1_700_259_200.0, "rank": rank ?? 65],
                ],
            ]
            return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: obj))
        }

        let topVid = try makeMemVideo("v1", false, "top50", 3, 250_000)
        let hiddenVid = try makeMemVideo("v2", false, "top100", 68, 90_000)
        let droppedFav = try makeMemVideo("v3", true, "dropped", nil, 500_000)
        let lib = Library(videos: [topVid, hiddenVid, droppedFav])

        let split = lib.windowPartition(forTerm: "adhd", window: .tiktok, videos: lib.videos)
        try expectEqual(split.visibleTop50.map(\.postId), ["v1"], "Only status=top50 must be shown in Top 50 window")
        try expectEqual(split.hiddenTop100Count, 1, "Rank #51-100 must be hidden from view but counted")
        try expectEqual(split.droppedFavorites.map(\.postId), ["v3"], "Dropped favorites must be preserved separately")
        try expectEqual(lib.frozenFavoritePostIDs(forTerm: "adhd", window: .tiktok, scope: .anonymous), ["v3"])
        try expectEqual(topVid.daysSeen(forTerm: "adhd", window: .tiktok), 4)
        try expectEqual(topVid.rankHistory(forTerm: "adhd", window: .tiktok).count, 2)

        let shared = """
        {"platform":"tiktok","postId":"shared","creatorId":"c","handle":"creator","topic":"adhd",
         "checkedAt":1700000000,"hashtags":["adhd"],"downloaded":false,
         "sessionMode":"anonymous","observedSessions":[{"sessionMode":"anonymous"},{"sessionMode":"authenticated","sessionLabel":"Work"}],
         "windowMemberships":[{"term":"adhd","window":"tiktok","status":"top50","currentRank":1,
          "firstSeenAt":1000,"lastSeenAt":2000,"daysSeen":1,"sessionMode":"authenticated","sessionLabel":"Work"}],
         "windowRemovals":[{"term":"adhd","window":"tiktok","sessionMode":"anonymous"}],
         "scopedMetrics":[{"allAccounts":false,"sessionMode":"authenticated","sessionLabel":"Work",
          "firstObservedAt":1000,"observationCount":1,"hashtags":["adhd"],"snapshots":[{"checkedAt":2000}]}]}
        """
        let sharedVideo = try JSONDecoder().decode(Video.self, from: Data(shared.utf8))
        let sharedLib = Library(videos: [sharedVideo])
        guard let anonymous = sharedVideo.projected(in: .anonymous),
              let work = sharedVideo.projected(in: .account("Work")) else {
            throw TestFailure(description: "Expected both account projections")
        }
        try expect(sharedLib.windowPartition(forTerm: "adhd", window: .tiktok, videos: [anonymous], scope: .anonymous).visibleTop50.isEmpty,
                   "A pruned post must stay out of Anonymous")
        try expectEqual(sharedLib.windowPartition(forTerm: "adhd", window: .tiktok, videos: [work], scope: .account("Work")).visibleTop50.map(\.postId), ["shared"])
        let legacy = try decodeVideo(platform: "tiktok", postId: "legacy", handle: "creator")
        try expectEqual(sharedLib.windowPartition(forTerm: "adhd", window: .tiktok, videos: [legacy], scope: .anonymous).visibleTop50.map(\.postId), ["legacy"])

        // 2. CatalogClient.setFavorite & syncWindow CLI invocation + report decoding
        let cliCalls = RecordingBox<[String]>()
        let reply = try await CatalogClient.setFavorite(post: topVid.postKey, favorite: true) { args in
            await cliCalls.append(args)
            return Data(#""saved""#.utf8)
        }
        try expectEqual(reply, .saved)
        let samplePost = NichePost(
            rank: 1,
            platform: .youtube,
            postId: "abcdefghijk",
            handle: CreatorHandle("adhdcoach"),
            session: .anonymous,
            caption: "ADHD Tips #shorts",
            postUrl: "https://www.youtube.com/shorts/abcdefghijk",
            thumbnailUrl: nil,
            publishedAt: nil,
            hashtags: ["adhd", "shorts"],
            views: 50_000,
            likes: 2_000,
            comments: nil,
            shares: nil
        )
        let syncReport = try await CatalogClient.syncWindow(
            term: "adhd",
            window: .youtubeShorts,
            posts: [samplePost],
            source: "test",
            session: .anonymous
        ) { args in
            await cliCalls.append(args)
            return Data(#"{"saved":1,"skippedFrozenFavorites":0,"prunedCount":0,"droppedFavorites":0,"top50Count":1,"top100Count":0,"errors":[]}"#.utf8)
        }
        try expectEqual(syncReport.saved, 1)
        try expectEqual(syncReport.top50Count, 1)
        let recordedCLI = await cliCalls.snapshot()
        try expect(recordedCLI.contains(["set-favorite", "--report", "--platform", "tiktok", "--favorite", "true", "--", "v1"]), "Must invoke set-favorite CLI command")
        try expect(recordedCLI.contains { $0.first == "sync-window" }, "Must invoke sync-window CLI command")

        // 3. YouTube Innertube continuation pagination across pages
        let page1JSON: [String: Any] = [
            "contents": [
                ["videoRenderer": ["videoId": "longvid0001", "title": ["simpleText": "ADHD Focus"], "viewCountText": ["simpleText": "10K views"], "ownerText": ["runs": [["text": "@c1"]]]]],
                ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "TOK_PAGE_2"]]]],
            ]
        ]
        let page1Data = try JSONSerialization.data(withJSONObject: page1JSON)
        let page1HTML = #"<html><script>"INNERTUBE_API_KEY":"TESTKEY","INNERTUBE_CLIENT_VERSION":"2.0";var ytInitialData = "# + String(decoding: page1Data, as: UTF8.self) + #";</script></html>"#
        let page2JSON: [String: Any] = [
            "onResponseReceivedCommands": [
                ["appendContinuationItemsAction": ["targetId": "sidebar", "continuationItems": [
                    ["videoRenderer": ["videoId": "sidebar0001", "title": ["simpleText": "Related"]]]
                ]]],
                ["appendContinuationItemsAction": ["targetId": "search-feed", "continuationItems": [
                    ["videoRenderer": ["videoId": "longvid0002", "title": ["simpleText": "ADHD Habits"], "viewCountText": ["simpleText": "20K views"], "ownerText": ["runs": [["text": "@c2"]]]]]
                ]]],
            ]
        ]
        let page2Data = try JSONSerialization.data(withJSONObject: page2JSON)
        let ytWindowPosts = try await YouTubeLocalScraper.scrapeWindowVideos(
            topic: "adhd",
            window: .youtubeLong,
            targetCount: 100,
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in
                let url = req.url!.absoluteString
                if url.contains("youtube.com/results") {
                    return (Data(page1HTML.utf8), makeHTTPResponse(url: req.url!, status: 200))
                }
                if url.contains("youtubei/v1/search") {
                    return (page2Data, makeHTTPResponse(url: req.url!, status: 200))
                }
                return (Data(), makeHTTPResponse(url: req.url!, status: 404))
            }
        )
        try expectEqual(ytWindowPosts.posts.map(\.postId), ["longvid0001", "longvid0002"], "Pagination must collect results across continuation pages")

        try expect(!ytWindowPosts.isComplete, "Two results cannot establish a full Top 100")
        var firstPageContents: [[String: Any]] = (1...10).map { index in
            ["videoRenderer": ["videoId": String(format: "longvid%04d", index), "title": ["simpleText": "Topic \(index)"]]]
        }
        firstPageContents.append(["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "NEXT"]]]])
        let page = try JSONSerialization.data(withJSONObject: ["contents": firstPageContents])
        let html = #"<script>"INNERTUBE_API_KEY":"TESTKEY";var ytInitialData = "# + String(decoding: page, as: UTF8.self) + ";</script>"
        try await checkBatchRankingOutcome(ytWindowPosts, window: .youtubeLong, succeeded: true)
        for status in [503, 200] {
            let interrupted = try await YouTubeLocalScraper.scrapeWindowVideos(
                topic: "sample", window: .youtubeLong, localBaseURL: "http://localhost:3002",
                httpLoader: { request in
                    let url = request.url!
                    let first = url.path == "/results"
                    return (first ? Data(html.utf8) : Data("{}".utf8), makeHTTPResponse(url: url, status: first ? 200 : status))
                }
            )
            try expectEqual(interrupted.posts.count, 10)
            try expect(!interrupted.isComplete, "A failed or unreadable second page must disable pruning")
            try await checkBatchRankingOutcome(interrupted, window: .youtubeLong, succeeded: false)
        }
        let partialTikTok = FirecrawlLocalScraper.TikTokScrapeOutcome(posts: [], sessionHealth: .notApplicable,
            observedAt: Date(), collectionSucceeded: false, primaryRankCount: 0, confirmedEmptyRanking: true)
        try await checkBatchRankingOutcome(partialTikTok.windowScrape, window: .tiktok, succeeded: false)

        // 4. TikTok whole-word discover slug filtering & multi-page Top-100 harvesting
        let slugs = FirecrawlLocalScraper.discoverSlugs(
            for: "asl",
            suggestions: ["asl alphabet", "asleep the smiths", "aslan", "asl for beginners", "aslam", "asl songs"]
        )
        try expect(slugs.contains("learn-asl"), "Should include learn-<topic> template")
        try expect(slugs.contains("asl-alphabet"), "Should keep whole-word match asl alphabet")
        try expect(slugs.contains("asl-songs"), "Should keep whole-word match asl songs")
        try expect(!slugs.contains("asleep-the-smiths"), "Must reject prefix false-positive asleep")
        try expect(!slugs.contains("aslan"), "Must reject prefix false-positive aslan")
        try expect(!slugs.contains("aslam"), "Must reject prefix false-positive aslam")

        let ttHarvested = try await FirecrawlLocalScraper.scrapeTopicVideos(
            topic: "asl",
            targetCount: 100,
            localBaseURL: "http://localhost:3002",
            httpLoader: { req in
                let url = req.url!.absoluteString
                if url.contains("suggestqueries.google.com") {
                    return (Data(#"["asl ",["asl alphabet","asl songs"]]"#.utf8), makeHTTPResponse(url: req.url!, status: 200))
                }
                if url.contains("/v2/scrape"), let body = req.httpBody,
                   let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                   let target = obj["url"] as? String {
                    let links: [String]
                    if target.contains("/search") && !target.contains("%23") {
                        links = [
                            "https://www.tiktok.com/@creator1/video/7000000000000000001",
                            "https://www.tiktok.com/@creator2/video/7000000000000000002",
                        ]
                    } else if target.contains("/discover/learn-asl") {
                        links = [
                            "https://www.tiktok.com/@creator2/video/7000000000000000002",
                            "https://www.tiktok.com/@creator3/video/7000000000000000003",
                        ]
                    } else if target.contains("/discover/asl-alphabet") {
                        links = [
                            "https://www.tiktok.com/@creator4/video/7000000000000000004",
                        ]
                    } else {
                        links = []
                    }
                    let payload: [String: Any] = ["data": ["markdown": "", "rawHtml": "", "html": "", "links": links]]
                    let data = try JSONSerialization.data(withJSONObject: payload)
                    return (data, makeHTTPResponse(url: req.url!, status: 200))
                }
                return (Data(), makeHTTPResponse(url: req.url!, status: 404))
            }
        )
        try expectEqual(
            ttHarvested.map(\.postId),
            ["7000000000000000001", "7000000000000000002", "7000000000000000003", "7000000000000000004"],
            "TikTok harvester must combine search + discover pages with deduplication"
        )
        try expectEqual(ttHarvested.map(\.rank), [1, 2, 3, 4], "TikTok harvester must assign sequential ranks 1...N")
    }

    @MainActor private static func testAccountSessionRoutingAndCookieStorage() async throws {
        // 1. Backward-compatible decoding of legacy ResearchSessionProfile JSON
        let legacyJSON = #"[{"id":"p-legacy","name":"Old Account","platform":"tiktok","authFilePath":"/tmp/old.cookie","notes":"Legacy"}]"#
        let legacyDecoded = try JSONDecoder().decode([ResearchSessionProfile].self, from: Data(legacyJSON.utf8))
        try expectEqual(legacyDecoded.count, 1)
        try expectEqual(legacyDecoded[0].assignedKeywords, [])
        try expectEqual(legacyDecoded[0].lastSignedInAt, nil)
        try expectEqual(legacyDecoded[0].sessionExpired, false)

        // 2. Secure cookie storage (0600 permissions) + isolated UserDefaults routing
        let suiteName = "SMAnalysis.SessionRoutingTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sm-session-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let aslPath = try ResearchSessionStore.saveCookieHeader("sessionid=asl_secret_cookie; sid_tt=abc", forProfileID: "asl-acc", directory: tempDir)
        let adhdPath = try ResearchSessionStore.saveCookieHeader("sessionid=adhd_secret_cookie; sid_tt=def", forProfileID: "adhd-acc", directory: tempDir)
        let kidsPath = try ResearchSessionStore.saveCookieHeader("sessionid=kids_secret_cookie; sid_tt=ghi", forProfileID: "kids-asl-acc", directory: tempDir)

        let attrs = try FileManager.default.attributesOfItem(atPath: aslPath)
        let perms = attrs[.posixPermissions] as? Int
        try expectEqual(perms, 0o600, "Cookie files must be stored with 0600 permissions")

        let aslProfile = ResearchSessionProfile(
            id: "asl-acc",
            name: "ASL Account",
            platform: .tiktok,
            authFilePath: aslPath,
            assignedKeywords: ["asl", "sign language"]
        )
        let kidsProfile = ResearchSessionProfile(
            id: "kids-asl-acc",
            name: "ASL Kids Account",
            platform: .tiktok,
            authFilePath: kidsPath,
            assignedKeywords: ["asl for kids"]
        )
        let adhdProfile = ResearchSessionProfile(
            id: "adhd-acc",
            name: "ADHD Account",
            platform: .tiktok,
            authFilePath: adhdPath,
            assignedKeywords: ["adhd"]
        )
        try expectEqual(ResearchCookies.header(aslProfile.loadHeaderValue(), for: URL(string: "https://www.tiktok.com/")), "sessionid=asl_secret_cookie; sid_tt=abc")
        ResearchSessionStore.saveProfiles([aslProfile, kidsProfile, adhdProfile], defaults: defaults)

        // 3. Whole-word keyword routing (ASL -> ASL Account, ADHD -> ADHD Account, asleep -> Anonymous)
        let rAsl = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "asl", defaults: defaults)
        try expectEqual(rAsl.profile?.id, "asl-acc")
        try expectEqual(ResearchCookies.header(rAsl.authHeader, for: URL(string: "https://www.tiktok.com/")), "sessionid=asl_secret_cookie; sid_tt=abc")
        try expectEqual(rAsl.context, .authenticated(label: "ASL Account"))
        try expect(rAsl.isAssignedMatch, "ASL exact keyword should be marked as assigned match")

        let rLearnAsl = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "learn asl basics", defaults: defaults)
        try expectEqual(rLearnAsl.profile?.id, "asl-acc")

        let rLongest = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "asl for kids songs", defaults: defaults)
        try expectEqual(rLongest.profile?.id, "kids-asl-acc", "Longest multi-word keyword match must take precedence over shorter keyword")

        let rAdhd = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "adhd focus tips", defaults: defaults)
        try expectEqual(rAdhd.profile?.id, "adhd-acc")

        let rAsleep = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "asleep", defaults: defaults)
        try expectEqual(rAsleep.profile?.id, nil, "\"asleep\" must NOT match whole-word keyword \"asl\"")
        try expectEqual(rAsleep.context, .anonymous)

        // 4. Exact topic override + creator assignment override + creator topic fallback
        try ResearchSessionStore.setAssignedProfileID("adhd-acc", forTopic: "dopamine menu", platform: .tiktok, defaults: defaults)
        let rTopic = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "dopamine menu", defaults: defaults)
        try expectEqual(rTopic.profile?.id, "adhd-acc")

        let rCreatorTopicFallback = ResearchSessionStore.resolveSession(
            forPlatform: .tiktok,
            creatorID: "creator-99",
            creatorTopics: ["learn asl"],
            defaults: defaults
        )
        try expectEqual(rCreatorTopicFallback.profile?.id, "asl-acc")

        try ResearchSessionStore.setAssignedProfileID("adhd-acc", forCreatorID: "creator-99", platform: .tiktok, defaults: defaults)
        let rCreatorDirect = ResearchSessionStore.resolveSession(
            forPlatform: .tiktok,
            creatorID: "creator-99",
            creatorTopics: ["learn asl"],
            defaults: defaults
        )
        try expectEqual(rCreatorDirect.profile?.id, "adhd-acc", "Direct creator assignment must override creator's niche keywords")

        // 5. Session expiry flag persistence
        FirecrawlLocalScraper.TikTokSessionHealth.expired.apply(to: rAsl, defaults: defaults)
        let reloaded = ResearchSessionStore.loadProfiles(defaults: defaults)
        try expectEqual(reloaded.first(where: { $0.id == "asl-acc" })?.sessionExpired, true)

        // 6. Pure functional core routing (zero UserDefaults/FileManager) + .needsSignIn ADT state
        let unsignedProfile = ResearchSessionProfile(
            id: "unsigned-keto",
            name: "Keto Account",
            platform: .tiktok,
            authFilePath: "",
            assignedKeywords: ["keto"]
        )
        let pureNeedsSignIn = ResearchSessionStore.resolveSession(
            forPlatform: .tiktok,
            term: "keto recipes",
            profiles: [unsignedProfile],
            topicAssignments: [:],
            creatorAssignments: [:],
            loadCookie: { _ in nil }
        )
        try expect(pureNeedsSignIn.needsSignIn, "Unsigned matched account must resolve to .needsSignIn rather than .anonymous")
        try expectEqual(pureNeedsSignIn.profile?.id, "unsigned-keto")
        try expectEqual(pureNeedsSignIn.context, .anonymous)

        // 7. Single-source-of-truth: removing keyword from profile immediately stops matching it
        var updatedProfiles = ResearchSessionStore.loadProfiles(defaults: defaults)
        if let idx = updatedProfiles.firstIndex(where: { $0.id == "asl-acc" }) {
            updatedProfiles[idx].assignedKeywords = ["sign language"]
        }
        ResearchSessionStore.saveProfiles(updatedProfiles, defaults: defaults)
        let afterRemoval = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "asl", defaults: defaults)
        try expectEqual(afterRemoval, .anonymous, "Removing 'asl' from assignedKeywords must immediately stop matching 'asl'")

        // 8. Gallery downloads honor an assigned topic profile.
        let topicData: [String: Any] = ["platform": "tiktok", "postId": "123",
            "creatorId": "maker", "handle": "maker", "checkedAt": 1000, "topic": "adhd focus"]
        let galleryPost = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: topicData))
        let download = try CatalogMovieDownload.command(for: galleryPost, defaults: defaults, pickCookie: { nil })
        try expectEqual(download.credential, .account(label: "ADHD Account", cookies: Data(try require(adhdProfile.loadHeaderValue()).utf8)), "TikTok download must use the assigned keyword account cookie")

        // 9. NichePost pure copy-update combinators preserve all fields
        let basePost = NichePost(
            rank: 1,
            platform: .tiktok,
            postId: "777",
            handle: CreatorHandle("creator"),
            session: .authenticated(label: "ADHD Account"),
            caption: "Original",
            postUrl: "https://www.tiktok.com/@creator/video/777",
            thumbnailUrl: "https://img/thumb.jpg",
            publishedAt: nil,
            hashtags: ["adhd"],
            views: 100,
            likes: 10,
            comments: nil,
            shares: nil,
            adOverride: true
        )
        let reranked = basePost.withRank(9).updating(views: 500, likes: 45)
        try expectEqual(reranked.rank, 9)
        try expectEqual(reranked.views, 500)
        try expectEqual(reranked.likes, 45)
        try expectEqual(reranked.adOverride, true, "updating() must preserve adOverride and untouched fields")
        try expectEqual(reranked.session, .authenticated(label: "ADHD Account"))

        // 10. Dual-platform (TikTok + YouTube) niche switching: adhd -> adhd logins, asl -> asl logins
        let adhdYTPath = try ResearchSessionStore.saveCookieHeader("SAPISID=adhd_yt_cookie", forProfileID: "adhd-yt", directory: tempDir)
        let aslYTPath = try ResearchSessionStore.saveCookieHeader("SAPISID=asl_yt_cookie", forProfileID: "asl-yt", directory: tempDir)
        let dualProfiles: [ResearchSessionProfile] = [
            ResearchSessionProfile(id: "adhd-tt", name: "ADHD TikTok", platform: .tiktok, authFilePath: adhdPath, assignedKeywords: ["adhd"]),
            ResearchSessionProfile(id: "adhd-yt", name: "ADHD YouTube", platform: .youtube, authFilePath: adhdYTPath, assignedKeywords: ["adhd"]),
            ResearchSessionProfile(id: "asl-tt", name: "ASL TikTok", platform: .tiktok, authFilePath: aslPath, assignedKeywords: ["asl"]),
            ResearchSessionProfile(id: "asl-yt", name: "ASL YouTube", platform: .youtube, authFilePath: aslYTPath, assignedKeywords: ["asl"]),
        ]
        ResearchSessionStore.saveProfiles(dualProfiles, defaults: defaults)

        let adhdTT = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "adhd", defaults: defaults)
        let adhdYT = ResearchSessionStore.resolveSession(forPlatform: .youtube, term: "adhd", defaults: defaults)
        try expectEqual(adhdTT.profile?.id, "adhd-tt")
        try expectEqual(ResearchCookies.header(adhdTT.authHeader, for: URL(string: "https://www.tiktok.com/")), "sessionid=adhd_secret_cookie; sid_tt=def")
        try expectEqual(ResearchCookies.header(adhdTT.authHeader, for: URL(string: "https://www.youtube.com/")), nil)
        try expectEqual(adhdYT.profile?.id, "adhd-yt")
        try expectEqual(ResearchCookies.header(adhdYT.authHeader, for: URL(string: "https://www.youtube.com/")), "SAPISID=adhd_yt_cookie")

        let aslTT = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: "asl", defaults: defaults)
        let aslYT = ResearchSessionStore.resolveSession(forPlatform: .youtube, term: "asl", defaults: defaults)
        try expectEqual(aslTT.profile?.id, "asl-tt")
        try expectEqual(ResearchCookies.header(aslTT.authHeader, for: URL(string: "https://www.tiktok.com/")), "sessionid=asl_secret_cookie; sid_tt=abc")
        try expectEqual(aslYT.profile?.id, "asl-yt")
        try expectEqual(ResearchCookies.header(aslYT.authHeader, for: URL(string: "https://www.youtube.com/")), "SAPISID=asl_yt_cookie")

        // Verify YouTubeLocalScraper.scrapeWindowVideos forwards the resolved Cookie header on direct YouTube requests
        let recordedCookies = RecordingBox<String>()
        _ = try await YouTubeLocalScraper.scrapeWindowVideos(
            topic: "adhd",
            window: .youtubeLong,
            targetCount: 10,
            localBaseURL: "http://localhost:3002",
            authHeader: adhdYT.authHeader,
            httpLoader: { req in
                if let cookie = req.value(forHTTPHeaderField: "Cookie") {
                    await recordedCookies.append(cookie)
                }
                let html = #"<html><script>var ytInitialData = {"contents":[]};</script></html>"#
                return (Data(html.utf8), makeHTTPResponse(url: req.url!, status: 200))
            }
        )
        let sentYTCookies = await recordedCookies.snapshot()
        try expect(sentYTCookies.contains("SAPISID=adhd_yt_cookie"), "YouTube scraper must send the ADHD YouTube Cookie header")

        // 11. SessionDataScope strictly separates Anonymous vs specific named Accounts vs All Accounts (excludes Anonymous)
        try expect(SessionDataScope.anonymous.matches(.anonymous), "Anonymous scope matches anonymous session")
        try expect(!SessionDataScope.anonymous.matches(.authenticated(label: "ADHD TikTok")), "Anonymous scope must reject authenticated data")
        try expect(SessionDataScope.allAccounts.matches(.authenticated(label: "ADHD TikTok")), "All Accounts matches ADHD TikTok")
        try expect(SessionDataScope.allAccounts.matches(.authenticated(label: "ADHD YouTube")), "All Accounts matches ADHD YouTube")
        try expect(!SessionDataScope.allAccounts.matches(.anonymous), "All Accounts must strictly exclude anonymous data")
        try expect(SessionDataScope.account("ADHD TikTok").matches(.authenticated(label: "ADHD TikTok")), "Account scope matches exact account")
        try expect(!SessionDataScope.account("ADHD TikTok").matches(.authenticated(label: "ASL TikTok")), "Account scope must reject other accounts")
        try expect(!SessionDataScope.account("ADHD TikTok").matches(.anonymous), "Account scope must reject anonymous data")

        let preferredADHD = SessionDataScope.preferredScope(forPlatform: .tiktok, term: "adhd", defaults: defaults)
        try expectEqual(preferredADHD, .account("ADHD TikTok"), "Preferred scope for adhd TikTok must default to ADHD TikTok")
        let preferredCrossPlatformADHD = SessionDataScope.preferredScope(term: "adhd", allowAllAccounts: true, defaults: defaults)
        try expectEqual(preferredCrossPlatformADHD, .allAccounts, "Cross-platform adhd with TikTok + YouTube accounts must default to .allAccounts")
        let preferredUnassigned = SessionDataScope.preferredScope(forPlatform: .tiktok, term: "cooking", defaults: defaults)
        try expectEqual(preferredUnassigned, .anonymous, "Preferred scope for unassigned term must default to Anonymous")

        // 12. Multi-session Video.observedIn + per-session WindowMembership isolation
        let dualSessionJSON: [String: Any] = [
            "platform": "youtube",
            "postId": "dual1234567",
            "creatorId": "c1",
            "handle": "adhdcoach",
            "checkedAt": 1_700_000_000.0,
            "sessionMode": "authenticated",
            "sessionLabel": "ADHD YouTube",
            "hashtags": ["adhd"],
            "downloaded": false,
            "observedSessions": [
                ["sessionMode": "anonymous"],
                ["sessionMode": "authenticated", "sessionLabel": "ADHD YouTube"],
            ],
            "windowMemberships": [
                ["term": "adhd", "window": "youtube_long", "sessionMode": "anonymous", "status": "top50", "currentRank": 12, "firstSeenAt": 1.0, "lastSeenAt": 2.0, "daysSeen": 2],
                ["term": "adhd", "window": "youtube_long", "sessionMode": "authenticated", "sessionLabel": "ADHD YouTube", "status": "top50", "currentRank": 2, "firstSeenAt": 2.0, "lastSeenAt": 2.0, "daysSeen": 1],
            ],
        ]
        let dualVideo = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: dualSessionJSON))
        try expect(dualVideo.observedIn(.anonymous), "Video observed in both Anonymous and ADHD YouTube must remain visible in Anonymous")
        try expect(dualVideo.observedIn(.account("ADHD YouTube")), "Video observed in ADHD YouTube must remain visible in ADHD YouTube")
        try expect(!dualVideo.observedIn(.account("ASL YouTube")), "Video must not appear in unrelated account")
        try expectEqual(dualVideo.membership(forTerm: "adhd", window: .youtubeLong, scope: .anonymous)?.currentRank, 12)
        try expectEqual(dualVideo.membership(forTerm: "adhd", window: .youtubeLong, scope: .account("ADHD YouTube"))?.currentRank, 2)
    }

    private static func testScopedMomentum() async throws {
        let video = try JSONDecoder().decode(Video.self, from: Data(#"""
        {"platform":"youtube","postId":"v1","creatorId":"c","handle":"author","checkedAt":2000,
         "sessionMode":"authenticated","sessionLabel":"Work","views":900,"previousViews":100,"viewsDelta":800,
         "observedSessions":[{"sessionMode":"anonymous"},{"sessionMode":"authenticated","sessionLabel":"Work"}],
         "scopedMetrics":[
            {"allAccounts":false,"sessionMode":"anonymous","firstObservedAt":1000,"observationCount":1,
             "hashtags":[],"snapshots":[{"checkedAt":1000,"views":100}]},
            {"allAccounts":false,"sessionMode":"authenticated","sessionLabel":"Work","firstObservedAt":2000,
             "observationCount":1,"hashtags":[],"snapshots":[{"checkedAt":2000,"views":900}]},
            {"allAccounts":true,"sessionMode":"authenticated","sessionLabel":"Work","firstObservedAt":2000,
             "observationCount":1,"hashtags":[],"snapshots":[{"checkedAt":2000,"views":900}]}
         ]}
        """#.utf8))
        let library = Library(videos: [video])
        for (scope, views) in [(SessionDataScope.anonymous, 100), (.account("work"), 900), (.allAccounts, 900)] {
            let scoped = library.scoped(to: scope)
            try expectEqual(scoped.videos.first?.views, views)
            try expectEqual(scoped.videos.first?.observationCount, 1)
            try expect(scoped.videos.first?.viewsDelta == nil, "A single observation cannot establish momentum")
            let feed = RisingFeedSnapshot(library: library, scope: scope, lastSeenAt: 0, now: Date(timeIntervalSince1970: 2001))
            try expect(feed.items.isEmpty, "Cross-account growth must not appear in Rising Feed")
            try expectEqual(feed.unreadCount, 0)
        }
        try expect(library.scoped(to: .account("Personal")).videos.isEmpty, "Unobserved account must have no sample")
    }

    @MainActor
    private static func testWindowRefreshEvidence() async throws {
        let json = """
        {"platform":"youtube","postId":"v","creatorId":"c","handle":"youtube_creator","checkedAt":2000,
         "views":900,"favorite":true,"hashtags":[],"downloaded":false,"windowMemberships":[
          {"term":"topic","window":"youtube_shorts","status":"dropped","firstSeenAt":1000,"lastSeenAt":2000,"daysSeen":1},
          {"term":"topic","window":"youtube_shorts","status":"top100","currentRank":70,"firstSeenAt":1000,
           "lastSeenAt":2000,"daysSeen":1,"sessionMode":"authenticated","sessionLabel":"Work"}]}
        """
        let library = Library(videos: [try JSONDecoder().decode(Video.self, from: Data(json.utf8))])
        let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .youtube, authFilePath: "")
        let work = ResolvedResearchSession.authenticated(profile: profile, cookieHeader: "fixture", source: .defaultSession)
        try expectEqual(library.frozenFavoritePostIDs(forTerm: "topic", window: .youtubeShorts, scope: .anonymous), ["v"])
        try expectEqual(library.frozenFavoritePostIDs(forTerm: "topic", window: .youtubeShorts, scope: .account("Work")), [])
        let plan = BatchRefreshPlan(terms: ["topic"], includeTikTok: false, includeYouTube: true,
                                    includeTrackedCreators: false, trackedCreators: [], localBaseURL: "")
        for saved in [0, 2] {
            var recordedRefresh = false
            var assigned = ResolvedResearchSession.anonymous
            var stored: [SessionContext] = []
            let fetched = RecordingBox<SessionContext>()
            let runner = BatchRefreshRunner()
            let deps = BatchRefreshDependencies(
                scrapeTikTok: { _, _, _ in .init(posts: []) }, scrapeYouTube: { _, _, _ in .init(posts: []) },
                importPosts: { _, _, _, _ in 0 },
                syncWindow: { _, _, window, _, context in
                    stored.append(context)
                    assigned = work
                    return SyncWindowReport(saved: window == .youtubeLong ? saved : 0, skippedFrozenFavorites: 0,
                                            prunedCount: 0, droppedFavorites: 0, top50Count: 0, top100Count: 0,
                                            errors: ["rejected owner"])
                },
                scrapeWindow: { _, window, _, skip, session in
                    await fetched.append(session.context)
                    if window == .youtubeShorts {
                        try expectEqual(session.authHeader, "fixture")
                        try expect(skip.isEmpty, "Work must enrich its tracked favorite")
                    }
                    return RankingWindowScrape(posts: [], window: window, observedAt: Date(), collectionSucceeded: false)
                },
                fetchFollowers: { _, _ in 0 }, latestLibrary: { library }, recordRefreshNow: { recordedRefresh = true },
                resolveSession: { _, _ in assigned }
            )
            await runner.start(plan: plan, librarySnapshot: library, dependencies: deps)?.value
            try expectEqual(stored, [.anonymous, work.context])
            try expectEqual(await fetched.snapshot(), stored)
            guard case let .finished(_, _, summary, _, logs, _) = runner.state else {
                throw TestFailure(description: "Batch did not finish")
            }
            try expect(!recordedRefresh, "Rejected entries must not advance the refresh schedule")
            try expect(summary.hasPrefix(saved == 0 ? "Refresh failed" : "Partial refresh"), summary)
            try expect(summary.contains("\(saved) video snapshot(s) saved") && summary.contains("warning"), summary)
            try expect(logs.count == 1 && !logs[0].succeeded && logs[0].detail.contains("rejected owner"), "Lost rejection")
        }

        let empty = Data(#"{"playlists":[],"creators":[],"videos":[],"outliers":[]}"#.utf8)
        let counts = RecordingBox<Int?>()
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CatalogStore(cliRunner: { args in
            guard args.first == "sync-window" else { return empty }
            let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
            let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let entries = payload?["entries"] as? [[String: Any]], let video = entries.first?["video"] as? [String: Any] else {
                throw TestFailure(description: "Missing sync entry")
            }
            await counts.append(video["views"] as? Int)
            return Data(#"{"saved":1,"skippedFrozenFavorites":0,"prunedCount":0,"droppedFavorites":0,"top50Count":1,"top100Count":0,"errors":[]}"#.utf8)
        }, httpLoader: { _ in throw URLError(.notConnectedToInternet) }, defaults: defaults)
        let sparse = NichePost(rank: 1, platform: .youtube, postId: "v", handle: CreatorHandle("youtube_creator"),
                               session: .anonymous, caption: "", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                               hashtags: [], views: nil, likes: nil, comments: nil, shares: nil)
        for time in [1000.0, 3000.0] {
            store.library = library
            let scrape = RankingWindowScrape(posts: [sparse], window: .youtubeLong,
                                              observedAt: Date(timeIntervalSince1970: time), collectionSucceeded: false)
            _ = try await store.syncWindowPosts(scrape, topic: "topic", window: .youtubeLong, source: "test", session: .anonymous)
        }
        try expectEqual(await counts.snapshot(), [nil, nil], "A ranked write must retain the missing count at either observation time")
    }

    @MainActor
    private static func testVideoCreatorEffects() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appending(path: "clip.mp4")
        let original = Data("original footage".utf8)
        try original.write(to: source)
        do {
            _ = try VideoWordTranscriber.localRequest(for: source, supported: false)
            throw TestFailure(description: "Unsupported recognition must stop before creating a request")
        } catch VideoWordTranscriber.LocalSpeechError.unavailable {}
        let request = try VideoWordTranscriber.localRequest(for: source, supported: true)
        try expect(request.requiresOnDeviceRecognition, "Every accepted request must use local recognition")

        var board = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: "Opening line", prompt: "", sourceVideoPath: source.path, id: "edit"
        )
        board.beats[0].headline = "Edited headline"
        let coordinator = VideoCreatorCoordinator()
        let words = [TimedWord(word: "hello", start: 0, duration: 1)]
        for editDuringRecognition in [true, false] {
            let gate = AsyncGate()
            var copy = "original"
            var sourcePath: String? = source.path
            var generated = false
            var committed = false
            let task = Task { @MainActor in
                await VideoCreatorCoordinator.transcribe(
                    script: copy, duration: 30, isCurrent: { copy == "original" && sourcePath == source.path },
                    recognize: {
                        if editDuringRecognition { try await gate.signalStartedAndWait() }
                        return words
                    },
                    generate: { _, _ in
                        generated = true
                        if !editDuringRecognition { try? await gate.signalStartedAndWait() }
                        return board
                    },
                    apply: { _, _, _ in committed = true }
                )
            }
            await gate.waitUntilStarted()
            if editDuringRecognition { copy = "replacement" } else { sourcePath = nil }
            await gate.releaseAll()
            try expectEqual(await task.value, .idle)
            try expectEqual(generated, !editDuringRecognition)
            try expect(!committed, "Stale transcription modified the editor")
        }
        var preparation: Task<Void, Never>?
        let sync = await VideoCreatorCoordinator.transcribe(
            script: "", duration: 30, isCurrent: { true }, recognize: { words }, generate: { _, _ in board },
            apply: { _, _, _ in
                preparation = coordinator.preparePreview { throw CocoaError(.fileWriteOutOfSpace) }
            }
        )
        await preparation?.value
        try expect(coordinator.preview == nil, "A staging failure must clear the old preview")
        guard case .succeeded = sync else { throw TestFailure(description: "Completed transcription was lost") }
        try expect(coordinator.previewFailure?.contains(CocoaError(.fileWriteOutOfSpace).localizedDescription) == true,
                   "The independent staging failure must remain visible")
        let staged: HyperframesStoryboard = await withCheckedContinuation { completion in
            coordinator.schedulePreviewStage(delayNanoseconds: 0, currentStoryboard: { board }) { latest in
                completion.resume(returning: latest)
            }
            board.aspect = .landscape16x9
        }
        try expectEqual(staged, board, "The staged board must include the edit and the later aspect choice")
        let folder = try VideoCreatorWorkspaceIO.exportProject(storyboard: staged, to: root)
        let asset = folder.appending(path: "assets/source.mp4")
        board.sourceVideoPath = asset.path
        _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        try expectEqual(try Data(contentsOf: asset), original)
        board.sourceVideoPath = source.path
        let replacement = Data("replacement footage".utf8)
        try replacement.write(to: source)
        _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        try expectEqual(try Data(contentsOf: asset), replacement)
        final class FailingAssetCopy: FileManager, @unchecked Sendable {
            override func copyItem(at srcURL: URL, to dstURL: URL) throws {
                try Data("partial copy".utf8).write(to: dstURL)
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        do {
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root, fileManager: FailingAssetCopy())
            throw TestFailure(description: "A failed copy must fail the export")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {}
        try expectEqual(try Data(contentsOf: asset), replacement, "A partial copy must never replace the previous footage")
        try fm.removeItem(at: source)
        do {
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            throw TestFailure(description: "A missing source must fail the export")
        } catch is CocoaError {}
        try expectEqual(try Data(contentsOf: asset), replacement, "A failed replacement must preserve the previous footage")
        let exported = try JSONDecoder().decode(HyperframesStoryboard.self, from: Data(contentsOf: folder.appending(path: "storyboard.json")))
        try expectEqual(exported.aspect, .landscape16x9)
        try expectEqual(exported.beats[0].headline, "Edited headline")
    }

    private static func testVideoCreatorHyperframesEngine() async throws {
        // 1. Prompt directive parsing on the exact user opener prompt
        let userPrompt = "edit the first thirty seconds into a finished opener using Hyperframes. Keyword titles timed to my words. a graphic for each numbered point. Punch-ins where they help. no terminal: no preview, no renders"
        let directives = HyperframesPromptParser.parse(userPrompt)
        try expectEqual(directives.targetDurationSeconds, 30.0)
        try expect(directives.keywordTitlesTimedToWords, "Must detect keyword titles timed to words")
        try expect(directives.numberedPointGraphics, "Must detect numbered point graphics")
        try expect(directives.punchInsEnabled, "Must detect punch-ins")
        try expect(directives.noTerminalMode, "Must detect no-terminal mode")
        try expect(directives.isOpener, "Must detect opener intent")

        let quickDirectives = HyperframesPromptParser.parse("create a 15s hook teaser without zooms and no numbered graphics")
        try expectEqual(quickDirectives.targetDurationSeconds, 15.0)
        try expect(!quickDirectives.punchInsEnabled, "Negated 'without zooms' must disable punch-ins")
        try expect(!quickDirectives.numberedPointGraphics, "Negated 'no numbered graphics' must disable numbered graphics")
        try expect(!quickDirectives.noTerminalMode, "Should not enable noTerminalMode unless requested")

        let noPunchDirectives = HyperframesPromptParser.parse("edit 20 seconds opener with keyword titles, no punch-ins")
        try expectEqual(noPunchDirectives.targetDurationSeconds, 20.0)
        try expect(!noPunchDirectives.punchInsEnabled, "Negated 'no punch-ins' must disable punch-ins")
        try expect(noPunchDirectives.keywordTitlesTimedToWords, "Affirmative keyword titles must remain enabled")

        // 2. Short-duration 8-beat timeline partition & punch-in clamping invariants
        let denseScript = """
        Hook line that grabs attention immediately.
        1. First insight about short-form retention.
        2. Second insight about visual contrast.
        3. Third insight about sound cues.
        4. Fourth insight about pacing.
        5. Fifth insight about pattern interrupts.
        6. Sixth insight about proof frames.
        Follow for the complete teardown today.
        """
        let shortBoard = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: denseScript,
            prompt: "edit the first 6 seconds opener with keyword titles, numbered graphics, punch-ins",
            id: "short-6s"
        )
        try expectEqual(shortBoard.durationSeconds, 6.0)
        try expectEqual(shortBoard.beats.count, 8, "Should keep up to 8 beats")
        try expectEqual(shortBoard.beats.first?.start, 0.0)
        try expect(abs((shortBoard.beats.last?.end ?? 0) - 6.0) < 0.05, "Last beat must end cleanly at 6.0s")
        for idx in shortBoard.beats.indices {
            let b = shortBoard.beats[idx]
            try expect(b.duration > 0, "Every beat must have positive duration")
            try expect(b.end <= 6.05, "Every beat must stay within totalDuration")
            if idx + 1 < shortBoard.beats.count {
                try expect(b.end <= shortBoard.beats[idx + 1].start + 0.02, "Beats must be monotonically non-overlapping")
            }
        }
        for cue in shortBoard.punchIns {
            try expect(cue.start >= 0 && cue.duration > 0 && cue.end <= 6.05, "Every punch-in cue must stay within [0, totalDuration]")
        }

        // 3. Smart constructor & PointGraphicSymbol closed enum invariants
        let normalizedHook = TeaserBeat.make(id: "b1", kind: .hookTitle, start: -2, duration: 0, headline: "Hi", keyword: "Hi", subtitle: "", pointNumber: 9, graphicSymbol: .bolt)
        try expectEqual(normalizedHook.start, 0)
        try expect(normalizedHook.duration >= 0.25, "Duration must clamp above zero")
        try expectEqual(normalizedHook.pointNumber, nil, "Non-numbered beat must strip pointNumber")
        let normalizedPoint = TeaserBeat.make(id: "b2", kind: .numberedPoint, start: 1, duration: 2, headline: "P1", keyword: "P1", subtitle: "", pointNumber: nil, graphicSymbol: .target)
        try expectEqual(normalizedPoint.pointNumber, 1, "Numbered beat must default pointNumber >= 1")
        let fallbackSymbol = try JSONDecoder().decode(PointGraphicSymbol.self, from: Data(#""legacy-unknown""#.utf8))
        try expectEqual(fallbackSymbol, .spark, "Unknown legacy graphic symbol must decode safely to .spark")

        // 4. VideoCreatorCoordinator cancels stale operation when replaced
        let coordinator = await MainActor.run { VideoCreatorCoordinator() }
        await MainActor.run {
            coordinator.runOperation(activity: "Stale run") {
                try? await Task.sleep(for: .seconds(5))
                return .succeeded("stale")
            }
            coordinator.runOperation(activity: "Fresh run", replaceExisting: true) {
                return .succeeded("fresh")
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        let finalCoordStatus = await MainActor.run { coordinator.status }
        try expectEqual(finalCoordStatus, .succeeded("fresh"), "Replacement operation must win over cancelled stale operation")

        // 2. Deterministic storyboard with numbered points, word timing & punch-ins
        let script = """
        Stop losing half your audience before second three.
        1. Open with the exact frustration people already vent about in comments.
        2. Show a bold numbered visual graphic for every single takeaway.
        3. Drop subtle punch-ins right on the sharpest keyword.
        Save this opener structure and test it today.
        """
        let storyboard = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: script,
            prompt: userPrompt,
            topic: "adhd",
            aspect: .vertical9x16,
            style: .swissEditorial,
            id: "test-opener-1"
        )
        try expectEqual(storyboard.durationSeconds, 30.0)
        try expectEqual(storyboard.beats.first?.kind, .hookTitle)
        let pointBeats = storyboard.beats.filter { $0.kind == .numberedPoint }
        try expectEqual(pointBeats.count, 3, "Must create 3 numbered-point graphic beats")
        try expectEqual(pointBeats.map(\.pointNumber), [1, 2, 3])
        try expectEqual(storyboard.beats.last?.kind, .ctaCard)
        try expect(!storyboard.punchIns.isEmpty, "Must place punch-in cues when requested")
        try expect(!storyboard.timedWords.isEmpty, "Must synthesize word timings for caption rail")

        // 3. HyperFrames HTML/CSS/JS compiler output invariants
        let bundle = HyperframesHTMLCompiler.compile(
            storyboard,
            previewVideoSrc: "source.mp4",
            exportVideoRelativeSrc: "assets/source.mp4"
        )
        try expect(bundle.exportHTML.contains("data-composition-id="), "Must emit HyperFrames data-composition-id")
        try expect(bundle.exportHTML.contains("data-width=\"1080\""), "Must emit 9:16 width")
        try expect(bundle.exportHTML.contains("data-height=\"1920\""), "Must emit 9:16 height")
        try expect(bundle.exportHTML.contains("data-track-index=\"1\""), "Must emit numbered graphics track")
        try expect(bundle.exportHTML.contains("data-track-index=\"2\""), "Must emit keyword titles track")
        try expect(bundle.exportHTML.contains("src=\"assets/source.mp4\""), "Export HTML must reference relative assets video")
        try expect(bundle.previewHTML.contains("src=\"source.mp4\""), "Preview HTML must reference staged video")
        try expect(bundle.exportHTML.contains("hf-point-num\">01<"), "Must render numbered graphic 01")
        try expect(bundle.exportHTML.contains("hf-point-num\">03<"), "Must render numbered graphic 03")
        try expect(bundle.configJSON.contains("\"compositionId\""), "Must emit valid hyperframes.json")

        // 4. Project folder export to isolated temp dir
        let tempParent = FileManager.default.temporaryDirectory.appending(path: "SMAnalysis-HFTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempParent) }
        let exported = try VideoCreatorWorkspaceIO.exportProject(storyboard: storyboard, to: tempParent)
        try expect(FileManager.default.fileExists(atPath: exported.appending(path: "index.html").path), "Must write index.html")
        try expect(FileManager.default.fileExists(atPath: exported.appending(path: "hyperframes.json").path), "Must write hyperframes.json")
        try expect(FileManager.default.fileExists(atPath: exported.appending(path: "PROMPT.txt").path), "Must write PROMPT.txt")
        try expect(FileManager.default.fileExists(atPath: exported.appending(path: "storyboard.json").path), "Must write storyboard.json")
    }
}
