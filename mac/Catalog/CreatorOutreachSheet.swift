import AppKit
import SwiftUI

struct OutreachEditor {
    private(set) var draft: CreatorOutreachDraft
    private(set) var editableMessage: String
    private(set) var tone: OutreachPitchTone
    private(set) var productContext: String
    private(set) var refinement: CreatorOutreachDrafter.RefinementInput?
    private(set) var copyConfirmation: UUID?

    init(evidence: OutreachEvidence) {
        let initial = CreatorOutreachDrafter.instantDraft(evidence: evidence)
        draft = initial
        editableMessage = initial.message
        tone = initial.settings.tone
        productContext = initial.settings.productContext
    }

    private var selectedSettings: OutreachSettings { OutreachSettings(tone: tone, productContext: productContext) }
    var hasPendingSettings: Bool { selectedSettings != draft.settings }
    private var matchesDraft: Bool { editableMessage.utf8.elementsEqual(draft.message.utf8) }
    var showsRefined: Bool { draft.generatedByModel && matchesDraft }

    mutating func editMessage(_ text: String) {
        guard !editableMessage.utf8.elementsEqual(text.utf8) else { return }
        cancelRefinement()
        copyConfirmation = nil
        editableMessage = text
    }

    mutating func setSettings(tone: OutreachPitchTone, productContext: String) {
        let previous = selectedSettings
        self.tone = tone
        self.productContext = productContext
        guard selectedSettings != previous else { return }
        cancelRefinement()
        if !draft.generatedByModel && matchesDraft { applySettings() }
    }

    mutating func applySettings() {
        guard hasPendingSettings else { return }
        cancelRefinement()
        draft = CreatorOutreachDrafter.instantDraft(evidence: draft.evidence, settings: selectedSettings)
        editMessage(draft.message)
    }

    mutating func keepCurrentDraft() {
        tone = draft.settings.tone
        productContext = draft.settings.productContext
    }

    mutating func startRefinement(id: UUID = UUID()) {
        guard !hasPendingSettings, refinement == nil else { return }
        refinement = .init(id: id, draft: draft, message: editableMessage)
    }

    mutating func cancelRefinement() { refinement = nil }

    mutating func finishRefinement(_ result: CreatorOutreachDraft?) {
        if let result {
            draft = result
            editMessage(result.message)
        }
        refinement = nil
    }

    mutating func messageForCopy() -> String? {
        guard !hasPendingSettings else { return nil }
        cancelRefinement()
        copyConfirmation = nil
        return editableMessage
    }

    mutating func recordCopy(_ outcome: OutreachClipboard.Outcome, message: String, id: UUID = UUID()) {
        copyConfirmation = outcome.didCopy && editableMessage.utf8.elementsEqual(message.utf8) ? id : nil
    }

    mutating func expireCopy(_ id: UUID) {
        if copyConfirmation == id { copyConfirmation = nil }
    }
}

struct CreatorOutreachSheet: View {
    let onMarkContacted: (@MainActor (String) async throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var messageFocused: Bool
    @State private var messageHovered = false
    @State private var editor: OutreachEditor
    @State private var statusNote: String?
    @State private var copying = false

    init(evidence: OutreachEvidence, onMarkContacted: (@MainActor (String) async throws -> Void)? = nil) {
        self.onMarkContacted = onMarkContacted
        _editor = State(initialValue: OutreachEditor(evidence: evidence))
    }

    var body: some View {
        let copyConfirmation = editor.copyConfirmation
        let copied = copyConfirmation != nil
        let draft = editor.draft
        let evidence = draft.evidence
        let refinement = editor.refinement
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker(evidence.platform.map { "CREATOR OUTREACH · \($0.displayName)" } ?? "CREATOR OUTREACH")
                    Text(evidence.handle.map { "Draft DM for \($0.display)" } ?? "Draft DM")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    if evidence.profileLabel != evidence.handle?.display {
                        Text("CRM profile · \(evidence.profileLabel)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }

            SwissHairline(strong: true)

            SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if let best = evidence.post?.title {
                    SwissTag("Top: \(String(best.prefix(34)))")
                }
                if let reach = evidence.post?.reach, reach.qualifies {
                    SwissTag("\(reach.ratio.formatted(.number.precision(.fractionLength(1))))× V÷Fol", tone: .accent)
                }
                if let hook = evidence.post?.hook {
                    SwissTag(hook, tone: .ink)
                }
            }

            HStack(spacing: 6) {
                SwissKicker("Tone")
                ForEach(OutreachPitchTone.allCases) { option in
                    Button(option.rawValue) {
                        editor.setSettings(tone: option, productContext: editor.productContext)
                        statusNote = nil
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: editor.tone == option, compact: true))
                }
                Spacer()
                Button {
                    statusNote = nil
                    editor.startRefinement()
                } label: {
                    if refinement != nil {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("Refining…")
                        }
                    } else {
                        Text(editor.showsRefined ? "AI Refined" : "Refine with AI")
                    }
                }
                .buttonStyle(SwissOutlineButtonStyle(active: editor.showsRefined, compact: true))
                .disabled(refinement != nil || editor.hasPendingSettings)
            }

            SwissTextField(
                placeholder: "Your app / product pitch (e.g. ASL learning app with live camera feedback)",
                text: Binding(get: { editor.productContext }, set: {
                    editor.setSettings(tone: editor.tone, productContext: $0)
                    statusNote = nil
                }),
                font: SwissFont.micro
            )
            if editor.hasPendingSettings {
                HStack {
                    Button("Apply settings and replace message") { editor.applySettings() }
                    Button("Keep current draft") { editor.keepCurrentDraft() }
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SwissKicker("Subject")
                    ScrollView(.horizontal) {
                        Text(draft.subject)
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.ink)
                            .textSelection(.enabled)
                            .fixedSize()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                TextEditor(text: Binding(get: { editor.editableMessage }, set: {
                    editor.editMessage($0)
                    statusNote = nil
                }))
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
            .disabled(editor.hasPendingSettings || editor.editableMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(copying)
        .interactiveDismissDisabled(copying)
        .task(id: refinement) {
            guard let refinement else { return }
            await CreatorOutreachDrafter.refine(refinement, current: { editor.refinement },
                                                enhance: { await CreatorOutreachDrafter.enhanceWithAI($0) }) { result, note in
                editor.finishRefinement(result)
                statusNote = note
            }
        }
        .task(id: copyConfirmation) {
            guard let copyConfirmation else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            editor.expireCopy(copyConfirmation)
        }
        .padding(22)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 430, idealHeight: 480)
        .background(SwissColor.surface)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: statusNote)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: copied)
    }

    private func copyMessage(markContacted: (@MainActor (String) async throws -> Void)? = nil) {
        guard !copying, let message = editor.messageForCopy() else { return }
        copying = true
        statusNote = nil
        let subject = editor.draft.subject
        Task { @MainActor in
            defer { copying = false }
            let outcome = await OutreachClipboard.copy(message, subject: subject, write: { value in
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString(value, forType: .string)
            }, markContacted: markContacted)
            editor.recordCopy(outcome, message: message)
            statusNote = outcome.note
            if outcome == .contacted { dismiss() }
        }
    }
}
