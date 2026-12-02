import SwiftUI

@MainActor @Observable
final class CreatorAccountDraft {
    let creator: Creator?
    var handle = ""
    var platform: Platform
    private(set) var isSubmitting = false
    private(set) var error: String?

    init(creator: Creator? = nil) {
        self.creator = creator
        platform = creator?.accounts.contains { $0.platform == .tiktok } == true ? .youtube : .tiktok
    }

    var canSubmit: Bool { !isSubmitting && !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func submit(save: (CreatorAccountCommand) async throws -> Void, dismiss: () -> Void) async {
        guard canSubmit else { return }
        let command = creator.map { CreatorAccountCommand.link(creatorID: $0.id, handle: handle, platform: platform) }
            ?? .track(handle)
        isSubmitting = true
        error = nil
        do {
            try await save(command)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            isSubmitting = false
        }
    }
}

struct CreatorAccountForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CreatorAccountDraft
    let save: (CreatorAccountCommand) async throws -> Void

    init(creator: Creator? = nil, save: @escaping (CreatorAccountCommand) async throws -> Void) {
        _draft = State(initialValue: CreatorAccountDraft(creator: creator))
        self.save = save
    }

    var body: some View {
        @Bindable var draft = draft
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                SwissKicker(draft.creator == nil ? "CREATOR" : "CROSS-PLATFORM")
                Text(draft.creator.map { "Link Account to \($0.displayName)" } ?? "Track creator")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(SwissColor.ink)
            }
            if draft.creator != nil {
                Picker("Platform", selection: $draft.platform) {
                    ForEach(Platform.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            SwissTextField(placeholder: "Creator handle (e.g. @asl_for_teens)", text: $draft.handle, onSubmit: submit)
            if let error = draft.error { Text(error).font(SwissFont.micro).foregroundStyle(SwissColor.ink) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle())
                Button(draft.creator == nil ? "Track creator" : "Link account", action: submit)
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .disabled(!draft.canSubmit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: draft.creator == nil ? 360 : 400)
        .background(SwissColor.surface)
        .disabled(draft.isSubmitting)
        .interactiveDismissDisabled(draft.isSubmitting)
    }

    private func submit() {
        Task { await draft.submit(save: save) { dismiss() } }
    }
}
