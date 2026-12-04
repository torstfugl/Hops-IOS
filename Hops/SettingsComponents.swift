import SwiftUI

// The building blocks of Settings: frosted glass cards of rows, each row led by a small
// coloured icon badge (as in the iPhone's own Settings, in muted colours that sit on the
// dark backdrop), small-caps section headers and footers under the cards.

// MARK: Colours

/// The icon badges' colours: muted, so a column of them doesn't shout over the covers behind.
enum SettingsTint {
    static let account = Color(red: 0.33, green: 0.47, blue: 0.86)
    static let appearance = Color(red: 0.55, green: 0.40, blue: 0.85)
    static let theme = Color(red: 0.38, green: 0.40, blue: 0.50)
    static let nowPlaying = Color(red: 0.86, green: 0.36, blue: 0.52)
    static let playback = Color(red: 0.90, green: 0.47, blue: 0.27)
    static let downloads = Color(red: 0.27, green: 0.66, blue: 0.45)
    static let privacy = Color(red: 0.30, green: 0.56, blue: 0.78)
    static let lyrics = Color(red: 0.22, green: 0.62, blue: 0.66)
    static let developer = Color(red: 0.45, green: 0.47, blue: 0.53)
    static let about = Color(red: 0.42, green: 0.45, blue: 0.55)
    static let warning = Color(red: 0.92, green: 0.60, blue: 0.22)
    static let destructive = Color(red: 0.88, green: 0.32, blue: 0.32)
}

// MARK: Layout

enum SettingsMetrics {
    static let cardRadius: CGFloat = 22
    static let rowPadding: CGFloat = 14
    static let iconSide: CGFloat = 30
    static let iconSpacing: CGFloat = 14
    static let rowMinHeight: CGFloat = 54
}

extension View {
    /// The same height and padding for every row.
    func settingsRowFrame() -> some View {
        self
            .padding(.horizontal, SettingsMetrics.rowPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
    }
}

// MARK: Sections and cards

/// A rounded frosted glass card holding rows.
struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous)
    }

    @Environment(\.colorScheme) private var scheme

    /// Frosted in dark mode; in light mode the page behind is almost white, so the card is a
    /// solid grouped-background fill to stay visible.
    private var cardFill: AnyShapeStyle {
        scheme == .light ? AnyShapeStyle(Color(.secondarySystemBackground)) : AnyShapeStyle(.ultraThinMaterial)
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity)
        .background(cardFill)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .light ? 0.12 : 0.08), lineWidth: 1))
    }
}

/// The small-caps title over a card.
struct SettingsSectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .tracking(0.9)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The note under a card.
struct SettingsFooter: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
    }
}

/// A header, a card of rows and an optional footer.
struct SettingsSection<Content: View>: View {
    private let title: String
    private let footer: String?
    private let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: title)
            SettingsCard { content }
            if let footer {
                SettingsFooter(text: footer)
            }
        }
    }
}

/// A hairline between rows, starting under the row titles (past the icon badges).
struct SettingsDivider: View {
    var inset: CGFloat = SettingsMetrics.rowPadding + SettingsMetrics.iconSide + SettingsMetrics.iconSpacing

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 0.5)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

// MARK: Rows

/// The coloured rounded-square badge with a symbol, leading every row.
struct SettingsIcon: View {
    let systemName: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 30

    init(systemName: String, tint: Color) {
        self.systemName = systemName
        self.tint = tint
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [tint, tint.opacity(0.72)], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: side * 0.47, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: side, height: side)
            .background(shape.fill(gradient))
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A small capsule tag after a title ("Beta").
struct SettingsBadge: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .tracking(0.5)
            .font(.caption2.weight(.bold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.12)))
    }
}

/// Icon badge, title and an optional line under it.
struct SettingsRowLabel: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    var destructive = false

    private var titleColor: Color { destructive ? SettingsTint.destructive : Color.primary }

    var body: some View {
        HStack(spacing: SettingsMetrics.iconSpacing) {
            SettingsIcon(systemName: icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                titleLine
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.body)
                .foregroundColor(titleColor)
            if let badge {
                SettingsBadge(text: badge)
            }
        }
    }
}

/// Rows that are buttons or links: the row lights up faintly while pressed.
struct SettingsRowButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        SettingsRowButtonBody(configuration: configuration)
    }
}

private struct SettingsRowButtonBody: View {
    let configuration: ButtonStyleConfiguration

    private var highlight: Color {
        Color.primary.opacity(configuration.isPressed ? 0.09 : 0)
    }

    var body: some View {
        configuration.label
            .contentShape(Rectangle())
            .background(highlight)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// A switch. The whole row flips it, not only the switch.
struct SettingsToggleRow: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowLabel(icon: icon, tint: tint, title: title, subtitle: subtitle, badge: badge)
        }
        .toggleStyle(AccentToggleStyle())
        .settingsRowFrame()
        .contentShape(Rectangle())
        // A tap on the switch itself is handled by the switch (AccentToggleStyle): the inner
        // gesture wins, so this one only takes taps on the rest of the row.
        .onTapGesture { flip() }
    }

    private func flip() {
        isOn.toggle()
        Haptics.selection()
    }
}

/// A title with its value on the right.
struct SettingsValueRow: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            SettingsRowLabel(icon: icon, tint: tint, title: title)
            Spacer(minLength: 8)
            Text(value)
                .font(.body.monospacedDigit())
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .settingsRowFrame()
        .accessibilityElement(children: .combine)
    }
}

/// A row that does something when tapped.
struct SettingsButtonRow: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? ButtonRole.destructive : nil, action: action) {
            HStack(spacing: 8) {
                SettingsRowLabel(icon: icon, tint: tint, title: title, subtitle: subtitle, destructive: destructive)
                Spacer(minLength: 8)
            }
            .settingsRowFrame()
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

/// A row that opens a page.
struct SettingsLinkRow<Destination: View>: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    let destination: () -> Destination

    init(icon: String, tint: Color, title: String, subtitle: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 8) {
                SettingsRowLabel(icon: icon, tint: tint, title: title, subtitle: subtitle)
                Spacer(minLength: 8)
                SettingsChevron()
            }
            .settingsRowFrame()
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

struct SettingsChevron: View {
    var systemName = "chevron.right"

    var body: some View {
        Image(systemName: systemName)
            .font(.footnote.weight(.semibold))
            .foregroundColor(Color.secondary.opacity(0.7))
            .accessibilityHidden(true)
    }
}

/// A level from `range`, set with a slider under the row's title, shown as a percentage on
/// the right.
struct SettingsSliderRow: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.05

    private var percent: Int {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        return Int((clamped * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SettingsRowLabel(icon: icon, tint: tint, title: title, subtitle: subtitle)
                Spacer(minLength: 8)
                Text("\(percent)%")
                    .font(.body.monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
            Slider(value: $value, in: range, step: step) {
                Text(title)
            }
            .padding(.leading, SettingsMetrics.iconSide + SettingsMetrics.iconSpacing)
            .accessibilityValue("\(percent) percent")
        }
        .settingsRowFrame()
    }
}

/// One choice of a menu or segmented row.
struct SettingsOption: Identifiable {
    let tag: String
    let title: String
    var icon: String? = nil
    var id: String { tag }
}

/// A row that opens a menu of choices, the current one shown on the right.
struct SettingsMenuRow: View {
    let icon: String
    let tint: Color
    let title: String
    let options: [SettingsOption]
    @Binding var selection: String

    private var currentTitle: String {
        options.first(where: { $0.tag == selection })?.title ?? ""
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in
                    Text(option.title).tag(option.tag)
                }
            }
        } label: {
            menuLabel
        }
        .accessibilityLabel(title)
        .accessibilityValue(currentTitle)
    }

    private var menuLabel: some View {
        HStack(spacing: 8) {
            SettingsRowLabel(icon: icon, tint: tint, title: title)
            Spacer(minLength: 8)
            Text(currentTitle)
                .font(.body)
                .foregroundColor(.secondary)
                .lineLimit(1)
            SettingsChevron(systemName: "chevron.up.chevron.down")
        }
        .settingsRowFrame()
        .contentShape(Rectangle())
    }
}

/// A segmented choice drawn on glass: the selected segment's highlight slides across.
struct SettingsSegmented: View {
    let options: [SettingsOption]
    @Binding var selection: String
    @Namespace private var highlightSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(options: [SettingsOption], selection: Binding<String>) {
        self.options = options
        self._selection = selection
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                segment(option)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
    }

    private func segment(_ option: SettingsOption) -> some View {
        let selected: Bool = option.tag == selection
        return Button {
            select(option.tag)
        } label: {
            segmentLabel(option, selected: selected)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private func segmentLabel(_ option: SettingsOption, selected: Bool) -> some View {
        HStack(spacing: 6) {
            if let icon = option.icon {
                Image(systemName: icon).font(.footnote.weight(.semibold))
            }
            Text(option.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundColor(selected ? Color.primary : Color.secondary)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(highlight(selected))
        .contentShape(Capsule())
    }

    @ViewBuilder
    private func highlight(_ selected: Bool) -> some View {
        if selected {
            Capsule()
                .fill(Color.primary.opacity(0.16))
                .matchedGeometryEffect(id: "segment", in: highlightSpace)
        }
    }

    private func select(_ tag: String) {
        guard tag != selection else { return }
        Haptics.selection()
        if reduceMotion {
            selection = tag
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                selection = tag
            }
        }
    }
}

// MARK: Appearance

/// A small mock of the player in the chosen accent: the cover, a progress bar, a switch and
/// the play button, so a choice shows at once what it changes.
struct AccentPreview: View {
    @EnvironmentObject private var theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.3)
    }

    var body: some View {
        HStack(spacing: 12) {
            cover
            middle
            Spacer(minLength: 4)
            playButton
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .animation(animation, value: theme.choice)
        .animation(animation, value: theme.custom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Accent preview, \(theme.choice.title)")
    }

    private var cover: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 48, height: 48)
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(theme.onAccent)
            )
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(theme.choice.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                miniSwitch
            }
            progress
        }
    }

    private var progress: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                Capsule().fill(theme.accent).frame(width: geo.size.width * 0.62)
            }
        }
        .frame(height: 4)
    }

    private var miniSwitch: some View {
        Capsule()
            .fill(theme.accent)
            .frame(width: 28, height: 17)
            .overlay(
                Circle().fill(theme.onAccent).frame(width: 13, height: 13).padding(2),
                alignment: .trailing
            )
    }

    private var playButton: some View {
        Circle()
            .fill(theme.accent)
            .frame(width: 42, height: 42)
            .overlay(
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.onAccent)
                    .offset(x: 1)
            )
    }
}

/// The accent swatches: five to a row, the chosen one ringed.
struct AccentSwatchGrid: View {
    @EnvironmentObject private var theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns: [GridItem] = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    private var choices: [AccentChoice] {
        AccentChoice.allCases.filter { $0 != .custom }
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(choices) { choice in
                swatchButton(choice)
            }
        }
    }

    private func swatchButton(_ choice: AccentChoice) -> some View {
        let selected: Bool = theme.choice == choice
        return Button {
            pick(choice)
        } label: {
            VStack(spacing: 6) {
                AccentSwatch(choice: choice, selected: selected)
                Text(choice.title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundColor(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .accessibilityLabel(choice.title)
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private func pick(_ choice: AccentChoice) {
        guard theme.choice != choice else { return }
        Haptics.selection()
        if reduceMotion {
            theme.choice = choice
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                theme.choice = choice
            }
        }
    }
}

/// One swatch: the colour (a colour wheel for Album art), a ring and a check when chosen.
private struct AccentSwatch: View {
    let choice: AccentChoice
    let selected: Bool

    private static let wheel = AngularGradient(
        colors: [.red, .orange, .yellow, .green, .teal, .blue, .purple, .red],
        center: .center
    )

    /// The check's colour: what reads on the swatch.
    private var checkColor: Color {
        guard let base = choice.presetUIColor else { return .white }
        return Color(uiColor: AccentPalette.onAccent(base))
    }

    var body: some View {
        swatchFill
            .frame(width: 34, height: 34)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
            .overlay(check)
            .padding(4)
            .overlay(ring)
            .scaleEffect(selected ? 1.0 : 0.94)
    }

    @ViewBuilder
    private var swatchFill: some View {
        if let c = choice.preset {
            Circle().fill(c)
        } else {
            Circle().fill(Self.wheel)
        }
    }

    private var check: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(checkColor)
            .shadow(color: .black.opacity(choice.presetUIColor == nil ? 0.4 : 0), radius: 1)
            .opacity(selected ? 1 : 0)
    }

    private var ring: some View {
        Circle()
            .strokeBorder(Color.primary, lineWidth: 2)
            .opacity(selected ? 0.9 : 0)
    }
}
