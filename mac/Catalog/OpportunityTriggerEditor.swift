import SwiftUI

typealias OpportunityKeywordWrite = @MainActor (String, OpportunityCategory, String) async throws -> Void

@MainActor @Observable
final class OpportunityTriggerDraft {
    let term: String
    var phrase = ""
    var category = OpportunityCategory.frustration
    private(set) var saving = false
    private(set) var error: String?

    init(term: String) { self.term = term }

    private var trimmedPhrase: String {
        let scalars = phrase.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        return String(scalars[first...last])
    }

    var canAdd: Bool { !saving && !trimmedPhrase.dropFirst().isEmpty }

    @discardableResult
    func add(using write: @escaping OpportunityKeywordWrite) -> Task<Void, Never>? {
        guard canAdd else { return nil }
        let keyword = CustomOpportunityKeyword(term: term, category: category, phrase: trimmedPhrase)
        return submit(keyword, using: write) { self.phrase = "" }
    }

    @discardableResult
    func remove(_ keyword: CustomOpportunityKeyword, using write: @escaping OpportunityKeywordWrite) -> Task<Void, Never>? {
        guard AnalyticsCore.normalizedTerm(keyword.term) == AnalyticsCore.normalizedTerm(term) else { return nil }
        return submit(keyword, using: write) {}
    }

    private func submit(_ keyword: CustomOpportunityKeyword, using write: @escaping OpportunityKeywordWrite,
                        onSaved: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard !saving else { return nil }
        saving = true
        error = nil
        return Task {
            defer { saving = false }
            do {
                try await write(keyword.term, keyword.category, keyword.phrase)
                onSaved()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct OpportunityTriggerEditor: View {
    @State private var draft: OpportunityTriggerDraft
    @State private var expanded = false
    let keywords: [CustomOpportunityKeyword]
    let add: OpportunityKeywordWrite
    let remove: OpportunityKeywordWrite?

    init(term: String, keywords: [CustomOpportunityKeyword], add: @escaping OpportunityKeywordWrite, remove: OpportunityKeywordWrite?) {
        _draft = State(initialValue: OpportunityTriggerDraft(term: term))
        self.keywords = keywords
        self.add = add
        self.remove = remove
    }

    var body: some View {
        @Bindable var draft = draft
        VStack(alignment: .leading, spacing: 8) {
            Button("Custom Triggers (\(keywords.count))") { expanded.toggle() }
                .buttonStyle(SwissOutlineButtonStyle(active: expanded, compact: true))
            if expanded {
                HStack(spacing: 8) {
                    Picker("Category", selection: $draft.category) {
                        ForEach(OpportunityCategory.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 118)
                    SwissTextField(
                        placeholder: "Add niche trigger phrase (e.g. finger spelling, Lingvano)…",
                        text: $draft.phrase, font: SwissFont.micro, onSubmit: { draft.add(using: add) }
                    )
                    .frame(maxWidth: 320)
                    Button("Add") { draft.add(using: add) }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                        .disabled(!draft.canAdd)
                }
                if !keywords.isEmpty {
                    SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(keywords) { keyword in
                            HStack(spacing: 5) {
                                Text("\(keyword.category.rawValue): \(keyword.phrase)")
                                    .font(SwissFont.micro)
                                    .foregroundStyle(SwissColor.ink)
                                if let remove {
                                    Button { draft.remove(keyword, using: remove) } label: {
                                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                    }
                                    .buttonStyle(SwissIconButtonStyle())
                                    .accessibilityLabel("Remove \(keyword.phrase)")
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                        }
                    }
                }
                if let error = draft.error { Text(error).font(SwissFont.micro).foregroundStyle(SwissColor.accent) }
            }
        }
        .disabled(draft.saving)
    }
}
