import SwiftUI

// The building blocks of Settings: frosted glass cards of plain text rows (title on the
// left, value or control on the right), small-caps section headers and short footers.

// MARK: Colours

enum SettingsTint {
    // No longer used by Settings' rows; kept for the Library sign-in card's gradient.
    static let account = Color(red: 0.33, green: 0.47, blue: 0.86)
    static let appearance = Color(red: 0.55, green: 0.40, blue: 0.85)
    static let warning = Color(red: 0.92, green: 0.60, blue: 0.22)
    static let destructive = Color(red: 0.88, green: 0.32, blue: 0.32)
}

// MARK: Layout

enum SettingsMetrics {
    static let cardRadius: CGFloat = 22
    static let rowPadding: CGFloat = 16
    static let rowMinHeight: CGFloat = 52
    static let sectionSpacing: CGFloat = 30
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

/// A rounded frosted glass card holding rows, with a faint highlight along its edge.
struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous)
    }

    private var isLight: Bool { scheme == .light }

    /// The 1pt edge: a white sheen on glass (brighter at the top), a faint line on white.
    private var edge: LinearGradient {
        let colors: [Color] = isLight
            ? [Color.black.opacity(0.07), Color.black.opacity(0.07)]
            : [Color.white.opacity(0.11), Color.white.opacity(0.06)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    /// Frosted in dark mode; in light mode the page behind is almost white, so the card is a
    /// solid grouped-background fill with a soft shadow to stay visible. (No shadow on the
    /// glass: a shadowed material is rendered offscreen and can lose its blur.)
    @ViewBuilder
    private var cardBackground: some View {
        if isLight {
            shape
                .fill(Color(.secondarySystemBackground))
                .shadow(color: Color.black.opacity(0.07), radius: 12, x: 0, y: 4)
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .background(cardBackground)
        .overlay(shape.strokeBorder(edge, lineWidth: 1))
    }
}

/// The small-caps title over a card.
struct SettingsSectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .tracking(1.2)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 20)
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
            .padding(.horizontal, 20)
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
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: title)
            SettingsCard { content }
            if let footer {
                SettingsFooter(text: footer)
            }
        }
    }
}

/// A hairline between rows, starting under the row titles.
struct SettingsDivider: View {
    var inset: CGFloat = SettingsMetrics.rowPadding

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 0.5)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

// MARK: Rows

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

/// A row's title and an optional short line under it.
struct SettingsRowLabel: View {
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    var destructive = false

    private var titleColor: Color { destructive ? SettingsTint.destructive : Color.primary }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleLine
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

/// A capsule button on glass (Sign out): a faint fill, its text in the primary colour or red.
struct SettingsGlassButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        SettingsGlassButtonBody(configuration: configuration, destructive: destructive)
    }
}

private struct SettingsGlassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let destructive: Bool

    private var pressed: Bool { configuration.isPressed }
    private var textColor: Color { destructive ? SettingsTint.destructive : Color.primary }

    var body: some View {
        configuration.label
            .font(.headline)
            .foregroundColor(textColor)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Capsule().fill(Color.primary.opacity(pressed ? 0.16 : 0.1)))
            .contentShape(Capsule())
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: pressed)
    }
}

/// A switch. The whole row flips it, not only the switch.
struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    var badge: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowLabel(title: title, subtitle: subtitle, badge: badge)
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
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsRowLabel(title: title)
                .layoutPriority(1)
            Spacer(minLength: 8)
            Text(value)
                .font(.body.monospacedDigit())
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .settingsRowFrame()
        .accessibilityElement(children: .combine)
    }
}

/// A row that does something when tapped.
struct SettingsButtonRow: View {
    let title: String
    var subtitle: String? = nil
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? ButtonRole.destructive : nil, action: action) {
            HStack(spacing: 8) {
                SettingsRowLabel(title: title, subtitle: subtitle, destructive: destructive)
                Spacer(minLength: 8)
            }
            .settingsRowFrame()
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

/// A row that opens a page.
struct SettingsLinkRow<Destination: View>: View {
    let title: String
    var subtitle: String? = nil
    let destination: () -> Destination

    init(title: String, subtitle: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.subtitle = subtitle
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 8) {
                SettingsRowLabel(title: title, subtitle: subtitle)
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

/// A level from `range`: the title with the level as a percentage on the right, and an
/// accent slider under them, full width.
struct SettingsSliderRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.05
    @EnvironmentObject private var theme: Theme

    // Written out: the private environment object would make the memberwise init private.
    init(title: String, subtitle: String? = nil, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 0.05) {
        self.title = title
        self.subtitle = subtitle
        self._value = value
        self.range = range
        self.step = step
    }

    private var percent: Int {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        return Int((clamped * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            slider
        }
        .settingsRowFrame()
    }

    private var header: some View {
        HStack(spacing: 8) {
            SettingsRowLabel(title: title, subtitle: subtitle)
            Spacer(minLength: 8)
            Text("\(percent)%")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundColor(.secondary)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
    }

    private var slider: some View {
        Slider(value: $value, in: range, step: step, label: {
            Text(title)
        }, onEditingChanged: { editing in
            if !editing { Haptics.selection() }
        })
        .tint(theme.accent)
        .accessibilityValue("\(percent) percent")
    }
}

/// One choice of a menu or segmented row.
struct SettingsOption: Identifiable {
    let tag: String
    let title: String
    var icon: String? = nil
    var id: String { tag }
}

/// A row that opens a menu of choices; the current one shows in a pill on the right.
struct SettingsMenuRow: View {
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
            SettingsRowLabel(title: title)
            Spacer(minLength: 8)
            pill
        }
        .settingsRowFrame()
        .contentShape(Rectangle())
    }

    private var pill: some View {
        HStack(spacing: 5) {
            Text(currentTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundColor(.secondary)
        }
        .foregroundColor(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.primary.opacity(0.1)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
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
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(highlight(selected))
        .contentShape(Capsule())
    }

    @ViewBuilder
    private func highlight(_ selected: Bool) -> some View {
        if selected {
            Capsule()
                .fill(Color.primary.opacity(0.16))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.15), radius: 4, x: 0, y: 2)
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
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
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
        LazyVGrid(columns: columns, spacing: 16) {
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
            .frame(maxWidth: .infinity, minHeight: 44)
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
            .frame(width: 36, height: 36)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
            .overlay(check)
            .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1)
            .padding(4)
            .overlay(ring)
            .scaleEffect(selected ? 1.0 : 0.92)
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
