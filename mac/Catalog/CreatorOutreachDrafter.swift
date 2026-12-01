import AppKit
import Foundation
import FoundationModels
import SwiftUI

enum OutreachPitchTone: String, CaseIterable, Identifiable, Sendable {
    case casualDM = "Casual DM"
    case paidUGC = "Paid UGC Pitch"
    case affiliate = "Collab / Affiliate"

    var id: String { rawValue }
}

struct CreatorOutreachDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    let creatorID: String
    let creatorHandle: CreatorHandle
    let platformLabel: String
    let tone: OutreachPitchTone
    let subject: String
    let message: String
    let bestVideoTitle: String?
    let bestViews: Int?
    let breakoutRatio: Double?
    let topHookStyle: String?
    let generatedByModel: Bool

    init(
        id: UUID = UUID(),
        creatorID: String,
        creatorHandle: CreatorHandle,
        platformLabel: String,
        tone: OutreachPitchTone,
        subject: String,
        message: String,
        bestVideoTitle: String?,
        bestViews: Int?,
        breakoutRatio: Double?,
        topHookStyle: String?,
        generatedByModel: Bool
    ) {
        self.id = id
        self.creatorID = creatorID
        self.creatorHandle = creatorHandle
        self.platformLabel = platformLabel
        self.tone = tone
        self.subject = subject
        self.message = message
        self.bestVideoTitle = bestVideoTitle
        self.bestViews = bestViews
        self.breakoutRatio = breakoutRatio
        self.topHookStyle = topHookStyle
        self.generatedByModel = generatedByModel
    }
}

@Generable
private struct GeneratedOutreachDraft {
    @Guide(description: "Concise email subject line under 60 characters.")
    var subject: String
    @Guide(description: "Short, personalized, human-sounding DM or outreach pitch (3-5 sentences max) referencing the creator's specific video and hook style. Avoid robotic corporate fluff.")
    var message: String
}

enum CreatorOutreachDrafter {
    static func instantDraft(
        creator: Creator,
        videos: [Video],
        library: Library,
        tone: OutreachPitchTone = .paidUGC,
        productContext: String = ""
    ) -> CreatorOutreachDraft {
        let creatorVideos = videos.filter { $0.creatorId == creator.id }
        let sortedByViews = creatorVideos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        let bestVideo = sortedByViews.first
        let bestRatio = creatorVideos.compactMap { v -> Double? in
            library.punchAboveWeight(views: v.views, platform: v.platform, handle: v.handle)?.ratio
        }.max()
        let topHook = creatorVideos.compactMap { $0.hookType ?? $0.deconstruction?.hookType }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let handle = creator.primaryAccount?.handle ?? CreatorHandle(creator.displayName)
        let platformLabel = creator.primaryAccount?.platformLabel ?? "TikTok"
        let cleanProduct = productContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let productLine = cleanProduct.isEmpty ? "our mobile app" : cleanProduct
        let videoRef = bestVideo.map { video -> String in
            let viewsText = video.views.map { " (\(SwissNumber.compact($0)) views)" } ?? ""
            return "\"\(video.name)\"\(viewsText)"
        } ?? "your recent \(platformLabel) videos"
        let hookNote = topHook.map { " Your \($0.lowercased()) opening hook stood out right away." } ?? ""
        let ratioNote = bestRatio.flatMap { $0 >= Library.punchAboveWeightThreshold ? " Getting \($0.formatted(.number.precision(.fractionLength(1))))× your audience size on a single post is seriously impressive." : nil } ?? ""

        let subject: String
        let message: String
        switch tone {
        case .casualDM:
            subject = "Quick idea after watching your \(platformLabel) video"
            message = """
                Hey @\(handle.rawValue) — just watched \(videoRef) and loved how naturally you broke it down.\(hookNote)\(ratioNote)

                We're building \(productLine) and think your style would resonate huge with our audience. Would you be open to a quick paid collab or UGC clip this month? Happy to send over a 1-paragraph brief and rates!
                """
        case .paidUGC:
            subject = "Paid UGC partnership — @\(handle.rawValue) × \(cleanProduct.isEmpty ? "Creator Collab" : cleanProduct)"
            message = """
                Hi \(creator.displayName),

                I've been following your \(platformLabel) content — especially \(videoRef).\(hookNote)\(ratioNote)

                We're looking for 2–3 authentic short-form UGC videos for \(productLine) (no forced scripts, built around your natural hook pacing). Could you share your rates for a 30s UGC video + usage rights?
                """
        case .affiliate:
            subject = "Creator partner invite for @\(handle.rawValue)"
            message = """
                Hey @\(handle.rawValue)! Really enjoyed \(videoRef).\(hookNote)\(ratioNote)

                We're inviting a small group of standout creators to partner on \(productLine) with both a flat base fee and recurring revenue share. Interested in taking a quick look?
                """
        }

        return CreatorOutreachDraft(
            creatorID: creator.id,
            creatorHandle: handle,
            platformLabel: platformLabel,
            tone: tone,
            subject: subject,
            message: message,
            bestVideoTitle: bestVideo?.name,
            bestViews: bestVideo?.views,
            breakoutRatio: bestRatio,
            topHookStyle: topHook,
            generatedByModel: false
        )
    }

    struct RefinementInput: Equatable {
        let draft: CreatorOutreachDraft
        let context: String
        let message: String
    }

    @MainActor static func refine(
        current: () -> RefinementInput,
        enhance: (RefinementInput) async -> (CreatorOutreachDraft?, String?),
        publish: (CreatorOutreachDraft?, String?) -> Void
    ) async {
        let input = current()
        let (result, note) = await enhance(input)
        guard current() == input, !Task.isCancelled else { return }
        publish(result, note)
    }

    static func enhanceWithAI(
        base: CreatorOutreachDraft,
        productContext: String,
        message: String? = nil,
        timeoutSeconds: Double = 10
    ) async -> (draft: CreatorOutreachDraft?, note: String?) {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return (nil, "Apple Intelligence unavailable — showing structured draft.")
        }
        let payload: [String: Any] = [
            "currentDraft": message ?? base.message,
            "creatorHandle": "@\(base.creatorHandle.rawValue)",
            "platform": base.platformLabel,
            "tone": base.tone.rawValue,
            "bestVideoTitle": base.bestVideoTitle ?? "",
            "bestViews": base.bestViews ?? 0,
            "viewsToFollowersRatio": base.breakoutRatio ?? 0,
            "topHookStyle": base.topHookStyle ?? "",
            "productContext": productContext.isEmpty ? "a mobile app" : productContext,
        ]
        let instructions = """
            You are a founder writing a short, warm, high-reply-rate outreach DM to a social media creator.
            Reference their actual standout video naturally, keep it concise (3-4 sentences), and never sound spammy or generic.
            """
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return (nil, nil)
        }
        let prompt = String(decoding: data, as: UTF8.self)
        do {
            let result: CreatorOutreachDraft? = try await withThrowingTaskGroup(of: CreatorOutreachDraft?.self) { group in
                group.addTask {
                    let session = LanguageModelSession(model: model, instructions: instructions)
                    #if compiler(>=6.4)
                    let options = GenerationOptions(samplingMode: .greedy)
                    #else
                    let options = GenerationOptions(sampling: .greedy)
                    #endif
                    let res = try await session.respond(to: prompt, generating: GeneratedOutreachDraft.self, options: options)
                    return CreatorOutreachDraft(
                        id: base.id,
                        creatorID: base.creatorID,
                        creatorHandle: base.creatorHandle,
                        platformLabel: base.platformLabel,
                        tone: base.tone,
                        subject: res.content.subject,
                        message: res.content.message,
                        bestVideoTitle: base.bestVideoTitle,
                        bestViews: base.bestViews,
                        breakoutRatio: base.breakoutRatio,
                        topHookStyle: base.topHookStyle,
                        generatedByModel: true
                    )
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeoutSeconds))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            return (result, result == nil ? "Apple Intelligence timed out — showing structured draft." : nil)
        } catch {
            return (nil, "Apple Intelligence skipped — showing structured draft.")
        }
    }
}

enum OutreachClipboard {
    enum CopyError: LocalizedError {
        case emptyMessage, writeFailed

        var errorDescription: String? {
            switch self {
            case .emptyMessage: "Enter a message before copying."
            case .writeFailed: "The message could not be copied. Try again."
            }
        }
    }

    @MainActor static func copy(_ message: String, write: (String) -> Bool,
                                then onCopied: @MainActor () async throws -> Void) async throws {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CopyError.emptyMessage }
        guard write(message) else { throw CopyError.writeFailed }
        try await onCopied()
    }
}

struct CreatorOutreachSheet: View {
    let creator: Creator
    let library: Library
    let onMarkContacted: ((String) async throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var messageFocused: Bool
    @State private var messageHovered = false
    @State private var tone: OutreachPitchTone = .paidUGC
    @State private var productContext = ""
    @State private var draft: CreatorOutreachDraft
    @State private var editableMessage: String
    @State private var enhancing = false
    @State private var statusNote: String?
    @State private var copyConfirmation: UUID?
    @State private var copying = false

    init(creator: Creator, library: Library, onMarkContacted: ((String) async throws -> Void)? = nil) {
        self.creator = creator
        self.library = library
        self.onMarkContacted = onMarkContacted
        let initial = CreatorOutreachDrafter.instantDraft(creator: creator, videos: library.videos, library: library)
        self._draft = State(initialValue: initial)
        self._editableMessage = State(initialValue: initial.message)
    }

    var body: some View {
        let copied = copyConfirmation != nil
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("CREATOR OUTREACH · \(draft.platformLabel)")
                    Text("Draft DM for \(creator.displayName)")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }

            SwissHairline(strong: true)

            SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if let best = draft.bestVideoTitle {
                    SwissTag("Top: \(String(best.prefix(34)))")
                }
                if let ratio = draft.breakoutRatio, ratio >= Library.punchAboveWeightThreshold {
                    SwissTag("\(ratio.formatted(.number.precision(.fractionLength(1))))× V÷Fol", tone: .accent)
                }
                if let hook = draft.topHookStyle {
                    SwissTag(hook, tone: .ink)
                }
            }

            HStack(spacing: 6) {
                SwissKicker("Tone")
                ForEach(OutreachPitchTone.allCases) { option in
                    Button(option.rawValue) {
                        tone = option
                        rebuildInstantDraft()
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: tone == option, compact: true))
                }
                Spacer()
                Button {
                    enhanceDraft()
                } label: {
                    if enhancing {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("Refining…")
                        }
                    } else {
                        Text(draft.generatedByModel ? "AI Refined" : "Refine with AI")
                    }
                }
                .buttonStyle(SwissOutlineButtonStyle(active: draft.generatedByModel, compact: true))
                .disabled(enhancing)
            }

            SwissTextField(
                placeholder: "Your app / product pitch (e.g. ASL learning app with live camera feedback)",
                text: $productContext,
                font: SwissFont.micro,
                onSubmit: { rebuildInstantDraft() }
            )
            .onChange(of: productContext) { _, _ in
                if !draft.generatedByModel {
                    rebuildInstantDraft()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SwissKicker("Subject")
                    Text(draft.subject)
                        .font(SwissFont.microStrong)
                        .foregroundStyle(SwissColor.ink)
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
                TextEditor(text: $editableMessage)
                    .font(SwissFont.body)
                    .scrollContentBackground(.hidden)
                    .focused($messageFocused)
                    .padding(10)
                    .background(SwissColor.canvas)
                    .overlay {
                        Rectangle().strokeBorder(
                            messageFocused
                                ? SwissColor.ink
                                : (messageHovered ? SwissColor.ink.opacity(0.35) : SwissColor.hairline),
                            lineWidth: 1
                        )
                    }
                    .frame(minHeight: 170)
                    .animation(SwissMotion.hover, value: messageFocused)
                    .animation(SwissMotion.hover, value: messageHovered)
                    .onHover { messageHovered = $0 }
            }

            if let statusNote {
                Text(statusNote)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
            }

            SwissHairline()

            HStack {
                if let onMarkContacted {
                    Button("Copy & Mark Contacted") {
                        copyMessage(markContacted: onMarkContacted)
                    }
                    .buttonStyle(SwissOutlineButtonStyle())
                }
                Spacer()
                Button {
                    copyMessage()
                } label: {
                    Text(copied ? "Copied" : "Copy DM")
                        .frame(minWidth: 66)
                        .contentTransition(.opacity)
                }
                .buttonStyle(SwissPrimaryButtonStyle())
            }
            .disabled(editableMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(copying)
        .interactiveDismissDisabled(copying)
        .onChange(of: editableMessage) { _, _ in copyConfirmation = nil }
        .task(id: copyConfirmation) {
            guard copyConfirmation != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            copyConfirmation = nil
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 430, idealHeight: 480)
        .background(SwissColor.surface)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: statusNote)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: copied)
    }

    private func rebuildInstantDraft() {
        let updated = CreatorOutreachDrafter.instantDraft(
            creator: creator,
            videos: library.videos,
            library: library,
            tone: tone,
            productContext: productContext
        )
        draft = updated
        editableMessage = updated.message
        statusNote = nil
    }

    private func enhanceDraft() {
        enhancing = true
        statusNote = nil
        Task {
            defer { enhancing = false }
            await CreatorOutreachDrafter.refine(current: {
                .init(draft: draft, context: productContext, message: editableMessage)
            }, enhance: { input in
                await CreatorOutreachDrafter.enhanceWithAI(base: input.draft, productContext: input.context, message: input.message)
            }, publish: { enhanced, note in
                if let enhanced {
                    draft = enhanced
                    editableMessage = enhanced.message
                }
                statusNote = note
            })
        }
    }

    private func copyMessage(markContacted: ((String) async throws -> Void)? = nil) {
        guard !copying else { return }
        copying = true
        copyConfirmation = nil
        let message = editableMessage
        let subject = draft.subject
        Task { @MainActor in
            defer { copying = false }
            do {
                try await OutreachClipboard.copy(message, write: { value in
                    NSPasteboard.general.clearContents()
                    return NSPasteboard.general.setString(value, forType: .string)
                }) {
                    copyConfirmation = UUID()
                    if let markContacted {
                        try await markContacted(subject)
                        dismiss()
                    }
                }
                statusNote = nil
            } catch {
                statusNote = error.localizedDescription
            }
        }
    }
}
