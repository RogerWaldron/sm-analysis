import Foundation
import FoundationModels

enum OutreachPitchTone: String, CaseIterable, Identifiable, Sendable {
    case casualDM = "Casual DM"
    case paidUGC = "Paid UGC Pitch"
    case affiliate = "Collab / Affiliate"

    var id: String { rawValue }
}

private func outreachText(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

struct OutreachEvidence: Identifiable, Equatable, Sendable {
    struct FeaturedPost: Equatable, Sendable {
        let title: String?
        let views: Int
        let reach: ViewsPerFollower?
        var ratio: Double? { reach?.ratio }
        let hook: String?
    }

    let creatorID: String
    var id: String { creatorID }
    let profileLabel: String
    let name: String?
    let handle: CreatorHandle?
    let platform: Platform?
    let post: FeaturedPost?

    init(creator: Creator, library: Library) {
        creatorID = creator.id
        profileLabel = creator.displayName
        // The catalog defaults a profile label to its first @handle, even after linking accounts.
        name = outreachText(creator.displayName).flatMap {
            $0.hasPrefix("@") || CreatorHandle($0).isPlaceholder ? nil : $0
        }
        var best: (video: Video, views: Int)?
        for video in library.videos where video.creatorId == creator.id {
            // A placeholder account can contain posts from several unrelated authors.
            guard !video.handle.isPlaceholder, let views = video.views, views >= 0 else { continue }
            if let best {
                if best.views > views { continue }
                if best.views == views,
                   (best.video.platform.rawValue, best.video.postId) <= (video.platform.rawValue, video.postId) { continue }
            }
            best = (video, views)
        }
        if let (video, views) = best {
            handle = video.handle
            platform = video.platform
            let hook = video.resolvedHookType
            post = FeaturedPost(title: video.postKey.observedCaption(video.title), views: views,
                                reach: library.punchAboveWeight(views: views, platform: video.platform, handle: video.handle),
                                hook: hook?.lowercased() == "other" ? nil : hook)
        } else {
            let account = creator.accounts.first { !$0.handle.isPlaceholder }
            handle = account?.handle
            platform = account?.platform
            post = nil
        }
    }
}

struct OutreachSettings: Equatable, Sendable {
    let tone: OutreachPitchTone
    let productContext: String

    init(tone: OutreachPitchTone = .paidUGC, productContext: String = "") {
        self.tone = tone
        self.productContext = productContext.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var product: String { productContext.isEmpty ? "our mobile app" : productContext }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tone == rhs.tone && lhs.productContext.utf8.elementsEqual(rhs.productContext.utf8)
    }
}

struct CreatorOutreachDraft: Equatable, Sendable {
    let evidence: OutreachEvidence
    let settings: OutreachSettings
    let subject: String
    let message: String
    let generatedByModel: Bool

    func refined(subject: String, message: String) throws -> Self {
        guard let subject = outreachText(subject), let message = outreachText(message) else {
            throw RefinementError.emptyResponse
        }
        guard subject.count < 60, !subject.contains(where: \.isNewline) else {
            throw RefinementError.invalidSubject
        }
        return Self(evidence: evidence, settings: settings, subject: subject, message: message, generatedByModel: true)
    }

    enum RefinementError: Error { case emptyResponse, invalidSubject }
}

@Generable
private struct GeneratedOutreachDraft {
    @Guide(description: "Concise email subject line under 60 characters.")
    var subject: String
    @Guide(description: "Short, personalized, human-sounding DM or outreach pitch (3-5 sentences max) using only the supplied creator and video facts. Avoid robotic corporate fluff.")
    var message: String
}

enum CreatorOutreachDrafter {
    static func instantDraft(evidence: OutreachEvidence, settings: OutreachSettings = OutreachSettings()) -> CreatorOutreachDraft {
        let recipient = evidence.handle?.display ?? evidence.name
        let videoRef = evidence.post.map { post in
            let title = post.title.map { "“\($0)”" } ?? "your video"
            return "\(title) (\(SwissNumber.compact(post.views)) views)"
        }
        let introduction = videoRef.map { "I'm reaching out about \($0)." }
        let hookNote = evidence.post?.hook.map { " Your \($0.lowercased()) opening could work well for this project." } ?? ""
        let ratioNote = evidence.post?.reach.flatMap {
            $0.qualifies ? " Getting \($0.ratio.formatted(.number.precision(.fractionLength(1))))× your audience size on that post is seriously impressive." : nil
        } ?? ""
        let subject: String
        let message: String
        switch settings.tone {
        case .casualDM:
            subject = evidence.post == nil ? "Quick collaboration idea" : "Quick idea for your \(evidence.platform?.displayName ?? "") audience"
            let opening = introduction ?? "I wanted to reach out about a collaboration."
            message = """
                Hey \(recipient ?? "there") — \(opening)\(hookNote)\(ratioNote)

                We're building \(settings.product) and think your style would resonate huge with our audience. Would you be open to a quick paid collab or UGC clip this month? Happy to send over a 1-paragraph brief and rates!
                """
        case .paidUGC:
            let partner = recipient.map { "\($0) × " } ?? ""
            subject = "Paid UGC partnership — \(partner)\(settings.productContext.isEmpty ? "Creator Collab" : settings.productContext)"
            let opening = introduction ?? "I'd love to work with you on a paid collaboration."
            message = """
                Hi \(evidence.name ?? evidence.handle?.display ?? "there"),

                \(opening)\(hookNote)\(ratioNote)

                We're looking for 2–3 authentic short-form UGC videos for \(settings.product) (no forced scripts, built around your natural hook pacing). Could you share your rates for a 30s UGC video + usage rights?
                """
        case .affiliate:
            subject = "Creator partner invite" + (recipient.map { " for \($0)" } ?? "")
            let opening = introduction ?? "I wanted to invite you to our creator partner program."
            message = """
                Hey \(recipient ?? "there")! \(opening)\(hookNote)\(ratioNote)

                We're inviting a small group of standout creators to partner on \(settings.product) with both a flat base fee and recurring revenue share. Interested in taking a quick look?
                """
        }
        let line = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        return CreatorOutreachDraft(evidence: evidence, settings: settings, subject: line, message: message, generatedByModel: false)
    }

    struct RefinementInput: Equatable, Sendable {
        let id: UUID
        let draft: CreatorOutreachDraft
        let message: String

        func prompt() throws -> String {
            let evidence = draft.evidence
            var payload: [String: Any] = [
                "currentDraft": message,
                "tone": draft.settings.tone.rawValue,
                "productContext": draft.settings.product
            ]
            payload["creatorName"] = evidence.name
            payload["creatorHandle"] = evidence.handle?.display
            payload["platform"] = evidence.platform?.displayName
            payload["bestVideoTitle"] = evidence.post?.title
            payload["bestViews"] = evidence.post?.views
            payload["viewsToFollowersRatio"] = evidence.post?.ratio
            payload["topHookStyle"] = evidence.post?.hook
            let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    @MainActor static func refine(
        _ input: RefinementInput,
        current: () -> RefinementInput?,
        enhance: (RefinementInput) async -> (CreatorOutreachDraft?, String?),
        publish: (CreatorOutreachDraft?, String?) -> Void
    ) async {
        guard current() == input, !Task.isCancelled else { return }
        let (result, note) = await enhance(input)
        guard current() == input, !Task.isCancelled else { return }
        publish(result, note)
    }

    private enum ModelError: Error { case unavailable }

    private static func generatePitch(_ prompt: String) async throws -> (subject: String, message: String) {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { throw ModelError.unavailable }
        let instructions = """
            You are a founder writing a short, warm outreach DM to a social media creator.
            Keep it concise (3–4 sentences). Mention a specific video, metric or hook only if supplied.
            Do not invent a recipient name or claim the sender watched the video.
            """
        try Task.checkCancellation()
        let session = LanguageModelSession(model: model, instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        let response = try await session.respond(to: prompt, generating: GeneratedOutreachDraft.self, options: options)
        return (response.content.subject, response.content.message)
    }

    static func enhanceWithAI(
        _ input: RefinementInput,
        generate: @escaping @Sendable (String) async throws -> (subject: String, message: String) = generatePitch,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        waitUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }
    ) async -> (CreatorOutreachDraft?, String?) {
        let result = await ModelDeadline<Result<CreatorOutreachDraft, Error>>.run(for: .seconds(10), now: now, waitUntil: waitUntil) {
            do {
                let response = try await generate(input.prompt())
                return .success(try input.draft.refined(subject: response.subject, message: response.message))
            } catch {
                return .failure(error)
            }
        }
        switch result {
        case .completed(.success(let draft)): return (draft, nil)
        case .completed(.failure(ModelError.unavailable)):
            return (nil, "Apple Intelligence unavailable. Your draft was kept.")
        case .completed(.failure(is CreatorOutreachDraft.RefinementError)):
            return (nil, "Apple Intelligence returned an invalid pitch. Your draft was kept.")
        case .expired: return (nil, "Apple Intelligence timed out. Your draft was kept.")
        case .cancelled: return (nil, nil)
        default: return (nil, "Apple Intelligence could not refine the pitch. Your draft was kept.")
        }
    }
}

enum OutreachClipboard {
    enum Outcome: Equatable {
        case emptyMessage, writeFailed, copied, contacted, contactFailed(String)

        var note: String? {
            switch self {
            case .emptyMessage: "Enter a message before copying."
            case .writeFailed: "The message could not be copied. Try again."
            case .copied, .contacted: nil
            case .contactFailed(let reason): "Message copied. Could not confirm the contact update. \(reason)"
            }
        }

        var didCopy: Bool {
            switch self {
            case .emptyMessage, .writeFailed: false
            case .copied, .contacted, .contactFailed: true
            }
        }
    }

    @MainActor static func copy(_ message: String, subject: String, write: (String) -> Bool,
                                markContacted: (@MainActor (String) async throws -> Void)? = nil) async -> Outcome {
        guard outreachText(message) != nil else { return .emptyMessage }
        guard write(message) else { return .writeFailed }
        guard let markContacted else { return .copied }
        do {
            try await markContacted(subject)
            return .contacted
        } catch {
            return .contactFailed(error.localizedDescription)
        }
    }
}
