import AppKit
import NaturalLanguage
import SwiftUI

enum SwissColor {
    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let canvas = adaptive(
        light: NSColor(srgbRed: 0.973, green: 0.973, blue: 0.965, alpha: 1),
        dark: NSColor(srgbRed: 0.067, green: 0.067, blue: 0.071, alpha: 1)
    )

    static let surface = adaptive(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.102, alpha: 1)
    )

    static let surfaceMuted = adaptive(
        light: NSColor(srgbRed: 0.941, green: 0.941, blue: 0.929, alpha: 1),
        dark: NSColor(srgbRed: 0.125, green: 0.125, blue: 0.133, alpha: 1)
    )

    static let ink = adaptive(
        light: NSColor(srgbRed: 0.067, green: 0.067, blue: 0.067, alpha: 1),
        dark: NSColor(srgbRed: 0.949, green: 0.949, blue: 0.941, alpha: 1)
    )

    static let inkSecondary = adaptive(
        light: NSColor(srgbRed: 0.369, green: 0.369, blue: 0.384, alpha: 1),
        dark: NSColor(srgbRed: 0.569, green: 0.569, blue: 0.588, alpha: 1)
    )

    static let inkTertiary = adaptive(
        light: NSColor(srgbRed: 0.588, green: 0.588, blue: 0.604, alpha: 1),
        dark: NSColor(srgbRed: 0.376, green: 0.376, blue: 0.396, alpha: 1)
    )

    static let hairline = adaptive(
        light: NSColor(srgbRed: 0.878, green: 0.878, blue: 0.863, alpha: 1),
        dark: NSColor(srgbRed: 0.165, green: 0.165, blue: 0.176, alpha: 1)
    )

    static let hairlineSubtle = adaptive(
        light: NSColor(srgbRed: 0.922, green: 0.922, blue: 0.910, alpha: 1),
        dark: NSColor(srgbRed: 0.133, green: 0.133, blue: 0.145, alpha: 1)
    )

    /// International Signal Red — single functional accent.
    static let accent = adaptive(
        light: NSColor(srgbRed: 0.882, green: 0.149, blue: 0.110, alpha: 1),
        dark: NSColor(srgbRed: 1.0, green: 0.271, blue: 0.227, alpha: 1)
    )

    static let positive = adaptive(
        light: NSColor(srgbRed: 0.106, green: 0.478, blue: 0.263, alpha: 1),
        dark: NSColor(srgbRed: 0.204, green: 0.780, blue: 0.482, alpha: 1)
    )

    static let caution = adaptive(
        light: NSColor(srgbRed: 0.722, green: 0.420, blue: 0.0, alpha: 1),
        dark: NSColor(srgbRed: 0.941, green: 0.647, blue: 0.208, alpha: 1)
    )

    // Restrained chart scale (monochrome ink + neutral grays + single accent)
    static let seriesPrimary = ink
    static let seriesSecondary = adaptive(
        light: NSColor(srgbRed: 0.463, green: 0.463, blue: 0.478, alpha: 1),
        dark: NSColor(srgbRed: 0.560, green: 0.560, blue: 0.580, alpha: 1)
    )
    static let seriesTertiary = adaptive(
        light: NSColor(srgbRed: 0.745, green: 0.745, blue: 0.757, alpha: 1),
        dark: NSColor(srgbRed: 0.302, green: 0.302, blue: 0.322, alpha: 1)
    )
}

enum SwissFont {
    static let displayTitle = Font.system(size: 26, weight: .bold)
    static let sectionTitle = Font.system(size: 13, weight: .semibold)
    static let kicker = Font.system(size: 10, weight: .semibold)
    static let kpiValue = Font.system(size: 26, weight: .semibold).monospacedDigit()
    static let body = Font.system(size: 12.5, weight: .regular)
    static let bodyStrong = Font.system(size: 12.5, weight: .semibold)
    static let tabular = Font.system(size: 12, weight: .regular).monospacedDigit()
    static let tabularStrong = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let micro = Font.system(size: 11, weight: .regular)
    static let microStrong = Font.system(size: 11, weight: .semibold)
    static let microTabular = Font.system(size: 11, weight: .medium).monospacedDigit()
}

/// Emil Kowalski-inspired restrained motion system for a crisp desktop research tool:
/// strong custom ease-out curves under 250ms, never ease-in, never scale(0), and
/// graceful opacity-only degradation under Reduce Motion.
enum SwissMotion {
    /// Strong ease-out (`cubic-bezier(0.23, 1, 0.32, 1)`) for tactile press feedback (140ms).
    static let press = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.14)
    /// Crisp hover color/border response (120ms).
    static let hover = Animation.easeOut(duration: 0.12)
    /// Strong ease-out for discrete UI state changes & status transitions (180ms).
    static let state = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.18)
    /// Strong ease-out for gliding active-tab indicators (200ms).
    static let tabSlide = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.20)
    /// Strong ease-out for entering UI elements (200ms).
    static let enter = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.20)
    /// Faster strong ease-out for exiting UI elements (140ms — asymmetric enter/exit).
    static let exit = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.14)
    /// Gentle opacity-only fade used when Reduce Motion is enabled.
    static let reducedFade = Animation.easeOut(duration: 0.12)

    static func pressScale(isPressed: Bool, reduceMotion: Bool, amount: CGFloat = 0.97) -> CGFloat {
        (isPressed && !reduceMotion) ? amount : 1.0
    }

    static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96)).animation(enter),
            removal: .opacity.combined(with: .scale(scale: 0.97)).animation(exit)
        )
    }
}

enum SwissNumber {
    static func compact(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value.magnitude >= 1_000_000 {
            return "\((value / 1_000_000).formatted(.number.precision(.fractionLength(1))))M"
        }
        if value.magnitude >= 1_000 {
            return "\((value / 1_000).formatted(.number.precision(.fractionLength(1))))K"
        }
        return "\(Int(value.rounded()))"
    }

    static func compact(_ value: Int) -> String {
        compact(Double(value))
    }

    static func changeLabel(_ change: ViewCountChange) -> String {
        let sign = change.views >= 0 ? "+" : ""
        let count = sign + compact(change.views)
        guard let fraction = change.fraction else { return count }
        let percent = (fraction * 100).formatted(.number.precision(.fractionLength(1)))
        return "\(count) (\(sign)\(percent)%)"
    }
}

struct SwissHairline: View {
    var axis: Axis = .horizontal
    var strong: Bool = false

    var body: some View {
        Rectangle()
            .fill(strong ? SwissColor.ink : SwissColor.hairline)
            .frame(
                width: axis == .vertical ? 1 : nil,
                height: axis == .horizontal ? 1 : nil
            )
    }
}

struct SwissKicker: View {
    let text: String
    var color: Color = SwissColor.inkSecondary

    init(_ text: String, color: Color = SwissColor.inkSecondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(SwissFont.kicker)
            .tracking(1.1)
            .foregroundStyle(color)
    }
}

struct SwissSectionHeader<Trailing: View>: View {
    let index: String?
    let title: String
    let subtitle: String?
    @ViewBuilder let trailing: () -> Trailing

    init(
        index: String? = nil,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.index = index
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissHairline()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let index {
                        Text(index)
                            .font(SwissFont.kicker.monospacedDigit())
                            .tracking(1.0)
                            .foregroundStyle(SwissColor.accent)
                    }
                    Text(title.uppercased())
                        .font(SwissFont.kicker)
                        .tracking(1.2)
                        .foregroundStyle(SwissColor.ink)
                    if let subtitle {
                        Text("— \(subtitle)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                trailing()
            }
        }
    }
}

extension SwissSectionHeader where Trailing == EmptyView {
    init(index: String? = nil, title: String, subtitle: String? = nil) {
        self.init(index: index, title: title, subtitle: subtitle) { EmptyView() }
    }
}

enum SwissTagTone {
    case neutral
    case accent
    case ink
    case positive
    case caution
}

struct SwissTag: View {
    let text: String
    var tone: SwissTagTone = .neutral

    init(_ text: String, tone: SwissTagTone = .neutral) {
        self.text = text
        self.tone = tone
    }

    private var foreground: Color {
        switch tone {
        case .neutral: SwissColor.inkSecondary
        case .accent: SwissColor.accent
        case .ink: SwissColor.surface
        case .positive: SwissColor.positive
        case .caution: SwissColor.caution
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: Color.clear
        case .accent: SwissColor.accent.opacity(0.08)
        case .ink: SwissColor.ink
        case .positive: SwissColor.positive.opacity(0.08)
        case .caution: SwissColor.caution.opacity(0.08)
        }
    }

    private var border: Color {
        switch tone {
        case .neutral: SwissColor.hairline
        case .accent: SwissColor.accent.opacity(0.45)
        case .ink: SwissColor.ink
        case .positive: SwissColor.positive.opacity(0.4)
        case .caution: SwissColor.caution.opacity(0.45)
        }
    }

    var body: some View {
        Text(text)
            .font(SwissFont.kicker.monospacedDigit())
            .tracking(0.4)
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background, in: Rectangle())
            .overlay {
                Rectangle().strokeBorder(border, lineWidth: 1)
            }
            .fixedSize()
    }
}

struct SwissKPIItem: Identifiable {
    let id: String
    let label: String
    let value: String
    let detail: String
    var emphasize: Bool = false

    init(label: String, value: String, detail: String, emphasize: Bool = false) {
        self.id = label
        self.label = label
        self.value = value
        self.detail = detail
        self.emphasize = emphasize
    }
}

struct SwissKPIStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: [SwissKPIItem]

    var body: some View {
        VStack(spacing: 0) {
            SwissHairline(strong: true)
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 {
                        SwissHairline(axis: .vertical)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SwissKicker(item.label)
                        Text(item.value)
                            .font(SwissFont.kpiValue)
                            .foregroundStyle(item.emphasize ? SwissColor.accent : SwissColor.ink)
                            .lineLimit(1)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : SwissMotion.state, value: item.value)
                        Text(item.detail)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, idx == 0 ? 0 : 16)
                    .padding(.trailing, idx == 0 ? 16 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            SwissHairline()
        }
    }
}

struct SwissUnderlineTabItem<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    let count: Int?

    var id: Value { value }

    init(_ value: Value, label: String, count: Int? = nil) {
        self.value = value
        self.label = label
        self.count = count
    }
}

struct SwissUnderlineTabs<Value: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var indicatorNamespace
    @State private var hoveredValue: Value?
    let items: [SwissUnderlineTabItem<Value>]
    @Binding var selection: Value
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 16 : 22) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                let isHovered = hoveredValue == item.value
                Button {
                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.tabSlide) {
                        selection = item.value
                    }
                } label: {
                    VStack(spacing: compact ? 5 : 7) {
                        HStack(spacing: 5) {
                            Text(item.label)
                                .font(compact
                                    ? .system(size: 11.5, weight: isSelected ? .semibold : .regular)
                                    : .system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(
                                    isSelected || isHovered ? SwissColor.ink : SwissColor.inkSecondary
                                )
                            if let count = item.count {
                                Text("\(count)")
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(isSelected ? SwissColor.accent : SwissColor.inkTertiary)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                            }
                        }
                        ZStack {
                            Rectangle()
                                .fill(Color.clear)
                                .frame(height: compact ? 1.5 : 2)
                            if isSelected {
                                Rectangle()
                                    .fill(SwissColor.ink)
                                    .frame(height: compact ? 1.5 : 2)
                                    .matchedGeometryEffect(
                                        id: "swiss-tab-indicator",
                                        in: indicatorNamespace,
                                        isSource: true
                                    )
                            } else if isHovered {
                                Rectangle()
                                    .fill(SwissColor.hairline)
                                    .frame(height: compact ? 1.5 : 2)
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SwissTabButtonStyle())
                .onHover { hovering in
                    withAnimation(SwissMotion.hover) {
                        hoveredValue = hovering ? item.value : (hoveredValue == item.value ? nil : hoveredValue)
                    }
                }
            }
        }
    }
}

private struct SwissTabButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion, amount: 0.98))
            .animation(SwissMotion.press, value: configuration.isPressed)
    }
}

struct SwissFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let proposedW = proposal.width, proposedW <= 0 {
            let minH = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
            return CGSize(width: 0, height: minH)
        }
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
            )
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: bounds.width > 0 ? bounds.width : nil, height: nil)
            )
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: min(size.width, max(0, bounds.width)), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}

enum SwissLanguageFilter {
    private static let nonEnglishWords: Set<String> = [
        // Indonesian / Malay
        "adalah", "artinya", "yang", "dan", "untuk", "apa", "itu", "cara", "gejala", "obat", "pada", "anak", "dewasa", "ciri",
        // Spanish / Portuguese
        "que", "como", "para", "sintomas", "significa", "por", "con", "los", "las", "una", "del", "nao", "como", "mais", "tudo", "sobre",
        // French / German / Italian / Turkish / Tagalog
        "est", "pour", "avec", "dans", "quoi", "cest", "und", "ist", "wie", "mit", "oder", "che", "cosa", "sono", "come", "nedir", "nasil", "belirtileri", "ang", "ano", "paano",
    ]

    /// Returns true if a suggested search phrase appears to be English (strict Latin script + language check).
    static func isEnglishSuggestion(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        var hasAsciiLetter = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic {
                let v = scalar.value
                if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                    hasAsciiLetter = true
                } else if (0xC0...0xFF).contains(v) {
                    // Allow basic accented Latin-1 characters (e.g. café), reject all other scripts
                    continue
                } else {
                    return false
                }
            }
        }
        guard hasAsciiLetter else { return false }

        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.contains(where: { nonEnglishWords.contains($0) }) {
            return false
        }

        if words.count >= 2 && text.count >= 10 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
            if let dominant = hypotheses.max(by: { $0.value < $1.value }),
               dominant.key != .english,
               dominant.value >= 0.78,
               (hypotheses[.english] ?? 0) < 0.15 {
                return false
            }
        }
        return true
    }
}

struct SwissPrimaryButtonStyle: ButtonStyle {
    var useAccent: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        SwissPrimaryButtonBody(configuration: configuration, useAccent: useAccent, compact: compact)
    }
}

private struct SwissPrimaryButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let configuration: ButtonStyle.Configuration
    let useAccent: Bool
    let compact: Bool

    var body: some View {
        let baseBG = useAccent ? SwissColor.accent : SwissColor.ink
        let fg = useAccent ? Color.white : SwissColor.surface
        let bgOpacity: Double = !isEnabled ? 0.35 : (configuration.isPressed ? 0.82 : (isHovered ? 0.88 : 1.0))

        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 5 : 7)
            .background(baseBG.opacity(bgOpacity), in: Rectangle())
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed && isEnabled, reduceMotion: reduceMotion))
            .contentShape(Rectangle())
            .animation(SwissMotion.press, value: configuration.isPressed)
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct SwissOutlineButtonStyle: ButtonStyle {
    var active: Bool = false
    var destructive: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        SwissOutlineButtonBody(
            configuration: configuration,
            active: active,
            destructive: destructive,
            compact: compact
        )
    }
}

private struct SwissOutlineButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let configuration: ButtonStyle.Configuration
    let active: Bool
    let destructive: Bool
    let compact: Bool

    var body: some View {
        let fg: Color = destructive ? SwissColor.accent : (active ? SwissColor.surface : SwissColor.ink)
        let bg: Color = {
            if active {
                return SwissColor.ink.opacity(configuration.isPressed ? 0.84 : (isHovered ? 0.90 : 1.0))
            }
            if configuration.isPressed {
                return destructive ? SwissColor.accent.opacity(0.14) : SwissColor.surfaceMuted
            }
            if isHovered && isEnabled {
                return destructive ? SwissColor.accent.opacity(0.08) : SwissColor.surfaceMuted.opacity(0.65)
            }
            return Color.clear
        }()
        let border: Color = {
            if destructive {
                return SwissColor.accent.opacity(isHovered ? 0.85 : 0.55)
            }
            if active {
                return SwissColor.ink
            }
            return isHovered && isEnabled ? SwissColor.ink.opacity(0.45) : SwissColor.hairline
        }()

        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: .medium))
            .foregroundStyle(fg.opacity(isEnabled ? 1.0 : 0.4))
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 4.5 : 6)
            .background(bg, in: Rectangle())
            .overlay {
                Rectangle().strokeBorder(border.opacity(isEnabled ? 1.0 : 0.4), lineWidth: 1)
            }
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed && isEnabled, reduceMotion: reduceMotion))
            .contentShape(Rectangle())
            .animation(SwissMotion.press, value: configuration.isPressed)
            .animation(SwissMotion.hover, value: isHovered)
            .animation(SwissMotion.state, value: active)
            .onHover { isHovered = $0 }
    }
}

struct SwissIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwissIconButtonBody(configuration: configuration)
    }
}

private struct SwissIconButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let configuration: ButtonStyle.Configuration

    var body: some View {
        configuration.label
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion, amount: 0.90))
            .opacity(configuration.isPressed ? 0.65 : (isHovered ? 0.80 : 1.0))
            .contentShape(Rectangle())
            .animation(SwissMotion.press, value: configuration.isPressed)
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// Tactile inline text/action link button style with subtle hover shift and 0.97 press feedback.
struct SwissLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwissLinkButtonBody(configuration: configuration)
    }
}

private struct SwissLinkButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let configuration: ButtonStyle.Configuration

    var body: some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : (isHovered ? 0.72 : 1.0))
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion))
            .contentShape(Rectangle())
            .animation(SwissMotion.press, value: configuration.isPressed)
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// Reusable sharp-edged Swiss text input with focus ink border and hover affordance.
struct SwissTextField: View {
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    let placeholder: String
    @Binding var text: String
    var font: Font = SwissFont.body
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .focused($isFocused)
            .onSubmit { onSubmit?() }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(SwissColor.canvas)
            .overlay {
                Rectangle()
                    .strokeBorder(
                        isFocused ? SwissColor.ink : (isHovered ? SwissColor.ink.opacity(0.35) : SwissColor.hairline),
                        lineWidth: 1
                    )
            }
            .animation(SwissMotion.hover, value: isFocused)
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct SwissCardButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        SwissCardButtonBody(configuration: configuration, selected: selected)
    }
}

private struct SwissCardButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let configuration: ButtonStyle.Configuration
    let selected: Bool

    var body: some View {
        let borderColor: Color = selected
            ? SwissColor.accent
            : (isHovered ? SwissColor.ink.opacity(0.38) : SwissColor.hairline)

        configuration.label
            .overlay {
                Rectangle()
                    .strokeBorder(borderColor, lineWidth: selected ? 2 : 1)
            }
            .scaleEffect(SwissMotion.pressScale(isPressed: configuration.isPressed, reduceMotion: reduceMotion, amount: 0.985))
            .contentShape(Rectangle())
            .animation(SwissMotion.press, value: configuration.isPressed)
            .animation(SwissMotion.hover, value: isHovered)
            .animation(SwissMotion.state, value: selected)
            .onHover { isHovered = $0 }
    }
}

/// Reusable Swiss search input with focus border highlight and smooth clear button (never scale(0)).
struct SwissSearchField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 230

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(isFocused ? SwissColor.ink : SwissColor.inkTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(SwissFont.micro)
                .focused($isFocused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(SwissColor.inkTertiary)
                }
                .buttonStyle(SwissIconButtonStyle())
                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(SwissColor.canvas)
        .overlay {
            Rectangle()
                .strokeBorder(
                    isFocused ? SwissColor.ink : (isHovered ? SwissColor.ink.opacity(0.35) : SwissColor.hairline),
                    lineWidth: 1
                )
        }
        .frame(width: width)
        .animation(SwissMotion.hover, value: isFocused)
        .animation(SwissMotion.hover, value: isHovered)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: text.isEmpty)
        .onHover { isHovered = $0 }
    }
}

private struct SwissRowHoverModifier: ViewModifier {
    @State private var isHovered = false
    var horizontalBleed: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalBleed)
            .background(isHovered ? SwissColor.surfaceMuted.opacity(0.55) : Color.clear)
            .padding(.horizontal, -horizontalBleed)
            .contentShape(Rectangle())
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

extension View {
    /// Subtle hover tint for wide multi-column Swiss table rows with zero layout shift.
    func swissRowHover(bleed: CGFloat = 8) -> some View {
        modifier(SwissRowHoverModifier(horizontalBleed: bleed))
    }
}

struct SwissTableHeaderRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                content()
            }
            .font(SwissFont.kicker)
            .tracking(0.8)
            .foregroundStyle(SwissColor.inkSecondary)
            .padding(.vertical, 8)
            SwissHairline(strong: true)
        }
    }
}
