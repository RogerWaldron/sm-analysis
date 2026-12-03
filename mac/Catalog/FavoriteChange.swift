import SwiftUI

/// One window owns each change until a post-write snapshot arrives, even if its inspector closes.
struct FavoriteChange: Equatable, Identifiable {
    let id: UUID
    let key: PostKey
    let target: Bool
    let context: DashboardScope?
    private(set) var phase: Phase = .writing

    enum Outcome: Equatable {
        case saved, rejected(String), uncertain(String)
    }

    struct Read: Equatable {
        let outcome: Outcome
        // Any accepted library request started after the write reply can reconcile this change.
        let afterRevision: Int
        let id: UUID
    }

    enum Phase: Equatable {
        case writing
        case reading(Read)
        case recovery(Read, String)
        case finished(Outcome)
    }

    var allowsChange: Bool {
        if case .finished = phase { return true }
        return false
    }

    var needsReload: Bool {
        if case .recovery = phase { return true }
        return false
    }

    mutating func cancelBeforeDispatch() {
        guard phase == .writing else { return }
        phase = .finished(.rejected("Cancelled before saving."))
    }

    mutating func received(_ outcome: Outcome, after revision: Int, readID: UUID) {
        guard phase == .writing else { return }
        phase = .reading(Read(outcome: outcome, afterRevision: revision, id: readID))
    }

    mutating func retry(id: UUID) {
        guard case .recovery(let read, _) = phase else { return }
        phase = .reading(Read(outcome: read.outcome, afterRevision: read.afterRevision, id: id))
    }

    mutating func failed(readID: UUID, reason: String) {
        guard case .reading(let read) = phase, read.id == readID else { return }
        phase = .recovery(read, reason)
    }

    mutating func published(revision: Int) {
        switch phase {
        case .reading(let read), .recovery(let read, _):
            if revision > read.afterRevision { phase = .finished(read.outcome) }
        case .writing, .finished: break
        }
    }

    // Show a confirmed change while waiting for the library. Uncertain writes have no known value.
    func displayedValue(current: Bool?) -> Bool? {
        switch phase {
        case .writing, .finished: current
        case .reading(let read), .recovery(let read, _):
            switch read.outcome {
            case .saved: target
            case .rejected, .uncertain: nil
            }
        }
    }

    func message(current: Bool?) -> String {
        let setting = target ? "on" : "off"
        func summary(_ outcome: Outcome) -> String {
            switch outcome {
            case .saved: "Saved favorite \(setting)."
            case .rejected(let reason): "Favorite change rejected. \(reason)"
            case .uncertain(let reason): "Could not confirm favorite \(setting). \(reason)"
            }
        }
        let detail: String
        switch phase {
        case .writing:
            detail = "Turning favorite \(setting)…"
        case .reading(let read):
            detail = "\(summary(read.outcome)) Reloading the library…"
        case .recovery(let read, let reason):
            detail = "\(summary(read.outcome)) Library reload failed. \(reason)"
        case .finished(let outcome):
            let status = current.map { "Library shows favorite \($0 ? "on" : "off")." } ?? "Post absent from the library."
            detail = "\(summary(outcome)) \(status)"
        }
        let source = context.map { "\($0.label) · " } ?? ""
        return "\(source)\(key) · \(detail)"
    }
}

struct FavoriteStar: Equatable {
    let key: PostKey
    let value: Bool?
    let canToggle: Bool
    let changeID: UUID?
    let libraryRevision: Int
}

struct FavoriteButton: View {
    enum Style { case inspector, row, labeled }
    let store: CatalogStore
    let key: PostKey
    let style: Style
    var context: DashboardScope? = nil

    var body: some View {
        let star = store.favoriteStar(key)
        let title = star.value.map { $0 ? "Favorited" : "Favorite" } ?? "Favorite unknown"
        let symbol = star.value.map { $0 ? "star.fill" : "star" } ?? "questionmark.circle"
        Group {
            if style == .labeled {
                Button(title, systemImage: symbol) { store.toggleFavorite(star, context: context) }
                    .buttonStyle(SwissOutlineButtonStyle(active: star.value == true, compact: true))
            } else {
                Button { store.toggleFavorite(star, context: context) } label: {
                    Image(systemName: symbol)
                        .font(.system(size: style == .inspector ? 13 : 11.5))
                        .foregroundStyle(star.value == true ? SwissColor.accent : SwissColor.inkTertiary)
                }
                .buttonStyle(SwissIconButtonStyle())
                .opacity(star.canToggle ? 1 : 0.5)
            }
        }
        .accessibilityLabel(title)
        .disabled(!star.canToggle)
        .help(star.canToggle ? (star.value == true ? "Remove from Favorites" : "Favorite to preserve permanently")
              : "Check the favorite status before making another change.")
    }
}

struct FavoriteFeedback: View {
    let store: CatalogStore
    var key: PostKey? = nil

    var body: some View {
        let changes = store.favoriteChanges.values.filter { key == nil || $0.key == key }
            .sorted {
                if $0.needsReload != $1.needsReload { return $0.needsReload }
                return $0.key.description < $1.key.description
            }
        if !changes.isEmpty {
            let messages = VStack(alignment: .leading, spacing: 6) {
                ForEach(changes) { change in
                    HStack {
                        Text(change.message(current: store.favoriteValues[change.key]))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        switch change.phase {
                        case .recovery:
                            Button("Reload Library") { store.retryFavoriteRead(change) }
                        case .finished:
                            Button("Dismiss") { store.dismissFavorite(change) }
                        case .writing, .reading:
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            .padding(10)
            ViewThatFits(in: .vertical) {
                messages
                ScrollView { messages }.frame(height: 120)
            }
            .frame(maxHeight: 120)
            .fixedSize(horizontal: false, vertical: true)
            .background(.bar)
        }
    }
}
