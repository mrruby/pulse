import SwiftUI
import UIKit

// MAGIC ("Marketing Ads/AI Girls Inside Club") brand: colours, type, and the small pieces every screen shares.
// Adaptive colours live in Resources/Assets.xcassets (Any/Dark). Text colours there are tuned for 4.5:1 contrast,
// so the bright brand orange and pink are only used as fills, or as text on the dark night card.

enum Brand {
    // Surfaces
    static let background = Color("Background")
    static let grouped = Color("Grouped")
    static let surface = Color("Surface")
    static let surfaceSoft = Color("SurfaceSoft")
    static let lavender = Color("Lavender")
    static let panelYellow = Color("PanelYellow")
    static let panelPink = Color("PanelPink")
    static let panelLilac = Color("PanelLilac")
    static let line = Color("Line")

    // Text
    static let ink = Color("Ink")
    static let ink2 = Color("Ink2")
    static let orangeText = Color("OrangeText")
    static let pinkText = Color("PinkText")
    static let purpleText = Color("PurpleText")

    // Fills
    static let purple = Color("Purple")
    static let secondaryFill = Color("SecondaryFill")
    static let onSecondary = Color("OnSecondary")
    static let shadowTint = Color("ShadowTint")
    static let orange = Color("Orange")
    static let pink = Color("Pink")
    static let pinkDeep = Color("PinkDeep")
    static let lilac = Color("Lilac")
    static let yellow = Color("Yellow")
    static let inkFixed = Color("InkFixed")
    static let gradientPink = Color("GradientPink")

    // The night card looks the same in both schemes.
    static let night = Color("Night")
    static let nightDeep = Color("NightDeep")
    static let nightText = Color("NightText")
    static let nightText2 = Color("NightText2")

    /// #6B3FD1 → #B4A3FF → #FFB3DC
    static let gradient = LinearGradient(
        colors: [Color(hex: 0x6B3FD1), Color(hex: 0xB4A3FF), Color(hex: 0xFFB3DC)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    /// #EEDCF6 → #FFD1E8 → #FFF1BF, darkened in dark mode.
    static let softGradient = LinearGradient(
        colors: [Color("Soft1"), Color("Soft2"), Color("Soft3")],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    static let nightGradient = LinearGradient(colors: [night, nightDeep], startPoint: .top, endPoint: .bottomTrailing)
    /// Lavender wash at the top of each screen, like the hero of the club's site.
    static let screenGradient = LinearGradient(colors: [surfaceSoft, background], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45))

    static let cardRadius: CGFloat = 24
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

// MARK: - Type

/// Outfit (variable, wght 100–900) for everything, Playfair Display Italic for one accent word in big headings.
/// CoreText exposes the variable fonts' named instances under their own names; look those up once.
enum BrandFont {
    private static let outfitNames: [String: String] = {
        let registered = UIFont.fontNames(forFamilyName: "Outfit")
        var names: [String: String] = [:]
        for style in ["Regular", "Medium", "SemiBold", "Bold"] {
            names[style] = registered.first { $0.hasSuffix("_" + style) || $0.hasSuffix("-" + style) } ?? "Outfit-\(style)"
        }
        return names
    }()

    static let playfairItalic: String = {
        let registered = UIFont.fontNames(forFamilyName: "Playfair Display")
        return registered.first { $0.hasSuffix("-Medium") || $0.hasSuffix("_Medium") || $0.contains("MediumItalic") }
            ?? "PlayfairDisplay-Italic"
    }()

    static func outfitName(_ weight: Font.Weight) -> String {
        let style: String
        switch weight {
        case .bold, .heavy, .black: style = "Bold"
        case .semibold: style = "SemiBold"
        case .medium: style = "Medium"
        default: style = "Regular"
        }
        return outfitNames[style] ?? "Outfit-Regular"
    }

    static func uiFont(_ size: CGFloat, _ weight: Font.Weight, textStyle: UIFont.TextStyle) -> UIFont {
        let base = UIFont(name: outfitName(weight), size: size) ?? .systemFont(ofSize: size)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: base)
    }
}

extension Font {
    /// Outfit at `size`, scaled with Dynamic Type like `style`.
    static func outfit(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(BrandFont.outfitName(weight), size: size, relativeTo: style)
    }

    /// Playfair Display Medium Italic, for the accent word.
    static func playfair(_ size: CGFloat, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .custom(BrandFont.playfairItalic, size: size, relativeTo: style)
    }

    /// Fixed size, for text drawn inside artwork.
    static func outfitFixed(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .custom(BrandFont.outfitName(weight), fixedSize: size)
    }

    static let brandLargeTitle = outfit(34, .bold, relativeTo: .largeTitle)
    static let brandTitle = outfit(28, .bold, relativeTo: .title)
    static let brandTitle2 = outfit(22, .semibold, relativeTo: .title2)
    static let brandTitle3 = outfit(20, .semibold, relativeTo: .title3)
    static let brandHeadline = outfit(17, .semibold, relativeTo: .headline)
    static let brandBody = outfit(17, .regular, relativeTo: .body)
    static let brandCallout = outfit(16, .regular, relativeTo: .callout)
    static let brandSubheadline = outfit(15, .regular, relativeTo: .subheadline)
    static let brandFootnote = outfit(13, .regular, relativeTo: .footnote)
    static let brandCaption = outfit(12, .regular, relativeTo: .caption)
}

/// UIKit bars (navigation titles, back buttons, tab labels) in Outfit.
enum BrandAppearance {
    static func apply() {
        let ink = UIColor(named: "Ink") ?? .label
        let navigation = UINavigationBar.appearance()
        navigation.titleTextAttributes = [.font: BrandFont.uiFont(17, .semibold, textStyle: .headline), .foregroundColor: ink]
        navigation.largeTitleTextAttributes = [.font: BrandFont.uiFont(34, .bold, textStyle: .largeTitle), .foregroundColor: ink]
        let barButton = BrandFont.uiFont(17, .medium, textStyle: .body)
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: barButton], for: state)
        }
        let tab = BrandFont.uiFont(10, .medium, textStyle: .caption2)
        UITabBarItem.appearance().setTitleTextAttributes([.font: tab], for: .normal)
        UITabBarItem.appearance().setTitleTextAttributes([.font: tab], for: .selected)
        let segment = BrandFont.uiFont(13, .medium, textStyle: .footnote)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: segment], for: .normal)
    }
}

// MARK: - Polish formatting

/// The app is Polish only, so dates and numbers are formatted for Poland whatever the phone's region is.
enum PL {
    static let locale = Locale(identifier: "pl_PL")

    /// 1 noc, 2 noce, 5 nocy, 22 noce.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        if n == 1 { return one }
        let tens = n % 10, hundreds = n % 100
        return (2...4).contains(tens) && !(12...14).contains(hundreds) ? few : many
    }

    static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        "\(int(n)) \(plural(n, one, few, many))"
    }

    static func int(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
    static func int(_ x: Double) -> String { int(Int(x.rounded())) }

    static func decimal(_ x: Double, _ digits: Int = 1) -> String {
        x.formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }

    static func signed(_ x: Double, _ digits: Int = 1) -> String {
        x.formatted(.number.precision(.fractionLength(digits)).sign(strategy: .always()).locale(locale))
    }

    static func percent(_ fraction: Double) -> String { "\(int(fraction * 100))%" }

    static func km(_ meters: Double) -> String { decimal(meters / 1000, 2) }

    /// "7 godz. 5 min", or "48 min" under an hour.
    static func hoursMinutes(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let h = total / 60, m = total % 60
        return h > 0 ? "\(h) godz. \(m) min" : "\(m) min"
    }

    /// "7 godzin 5 minut", for VoiceOver.
    static func spokenDuration(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let h = total / 60, m = total % 60
        let hours = count(h, "godzina", "godziny", "godzin")
        let mins = count(m, "minuta", "minuty", "minut")
        return h > 0 ? "\(hours) \(mins)" : mins
    }

    /// "07:05"
    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// Outfit has no "₂", so "SpO₂" gets a small, lowered Outfit "2" instead of a thin fallback glyph.
    static func subscripts(_ text: String, size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) -> AttributedString {
        var result = AttributedString()
        for part in text.split(separator: "₂", omittingEmptySubsequences: false).enumerated() {
            if part.offset > 0 {
                var two = AttributedString("2")
                two.font = .outfit(size * 0.7, weight, relativeTo: style)
                two.baselineOffset = -size * 0.15
                result += two
            }
            var run = AttributedString(String(part.element))
            run.font = .outfit(size, weight, relativeTo: style)
            result += run
        }
        return result
    }

    /// "wtorek, 3 listopada"
    static func dayTitle(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide))
    }

    /// "wt., 3 lis, 07:05"
    static func shortDateTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// "3 lis 2026, 07:05"
    static func dateTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    /// "wtorek, 3 listopada 2026 07:05"
    static func longDateTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).day().month(.wide).year().hour().minute())
    }
}

// MARK: - Building blocks

/// Small uppercase, letter-spaced label above headings.
struct Eyebrow: View {
    var text: String
    var color: Color = Brand.pinkText

    init(_ text: String, color: Color = Brand.pinkText) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased(with: PL.locale))
            .font(.outfit(12, .semibold, relativeTo: .caption))
            .tracking(1.6)
            .foregroundStyle(color)
    }
}

/// A heading with one accent word in Playfair Display Italic, like `<h1>…<em>…</em></h1>` on the club's site.
struct BrandHeading: View {
    var lead: String
    var accent: String
    var trail: String = ""
    var size: CGFloat = 32
    var color: Color = Brand.ink
    var accentColor: Color = Brand.orangeText

    var body: some View {
        Text(attributed)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var attributed: AttributedString {
        var lead = AttributedString(self.lead.isEmpty ? "" : self.lead + " ")
        lead.font = .outfit(size, .bold, relativeTo: .largeTitle)
        lead.foregroundColor = color
        var accent = AttributedString(self.accent)
        accent.font = .playfair(size * 1.06, relativeTo: .largeTitle)
        accent.foregroundColor = accentColor
        var trail = AttributedString(self.trail.isEmpty ? "" : " " + self.trail)
        trail.font = .outfit(size, .bold, relativeTo: .largeTitle)
        trail.foregroundColor = color
        return lead + accent + trail
    }
}

/// Eyebrow plus big heading at the top of each tab.
struct ScreenHeader<Trailing: View>: View {
    var eyebrow: String
    var lead: String
    var accent: String
    var trail: String = ""
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Eyebrow("✦ " + eyebrow)
                BrandHeading(lead: lead, accent: accent, trail: trail)
            }
            Spacer(minLength: 0)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(eyebrow: String, lead: String, accent: String, trail: String = "") {
        self.init(eyebrow: eyebrow, lead: lead, accent: accent, trail: trail) { EmptyView() }
    }
}

/// Rounded card with a 1 pt line border and a soft shadow.
struct Card<Content: View>: View {
    var title: String?
    var eyebrow: String?
    var background: Color
    var content: Content

    init(title: String? = nil, eyebrow: String? = nil, background: Color = Brand.surface, @ViewBuilder content: () -> Content) {
        self.title = title
        self.eyebrow = eyebrow
        self.background = background
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if eyebrow != nil || title != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let eyebrow { Eyebrow(eyebrow) }
                    if let title {
                        Text(title)
                            .font(.brandTitle3)
                            .foregroundStyle(Brand.ink)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            content
        }
        .foregroundStyle(Brand.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .brandCard(background)
    }
}

extension View {
    func brandCard(_ background: Color = Brand.surface, radius: CGFloat = Brand.cardRadius) -> some View {
        self
            .background(background, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Brand.line, lineWidth: 1))
            .shadow(color: Brand.shadowTint.opacity(0.07), radius: 16, y: 6)
    }

    /// Brand background for a scrolling tab screen, with the navigation bar hidden (the screen has its own header)
    /// and a strip behind the status bar so content doesn't run under the clock.
    func brandScreen() -> some View {
        self
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    Brand.background
                    Brand.screenGradient.frame(height: 520)
                }
                .ignoresSafeArea()
            }
            .statusBarScrim(Brand.surfaceSoft)
            .toolbar(.hidden, for: .navigationBar)
    }

    /// A strip behind the status bar, for screens without a navigation bar.
    func statusBarScrim(_ color: Color) -> some View {
        overlay(alignment: .top) {
            color.ignoresSafeArea(edges: .top).frame(height: 0)
        }
    }

    /// Lavender page behind a Form or List.
    func brandForm() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Brand.grouped.ignoresSafeArea())
            .font(.brandBody)
    }
}

/// Pill buttons: primary is pink with ink text and a pink glow, secondary is ink with white text, soft is lavender.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, soft }
    var kind: Kind = .primary
    var large = false
    var fill = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(large ? .outfit(20, .semibold, relativeTo: .title3) : .outfit(16, .semibold, relativeTo: .callout))
            .foregroundStyle(foreground)
            .multilineTextAlignment(.center)
            .padding(.horizontal, large ? 28 : 20)
            .padding(.vertical, large ? 16 : 11)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: large ? 62 : 46)
            .background(background, in: Capsule())
            .overlay {
                if kind == .soft { Capsule().strokeBorder(Brand.line, lineWidth: 1) }
            }
            .shadow(color: kind == .primary && isEnabled ? Brand.gradientPink.opacity(0.75) : .clear, radius: 14, y: 6)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Brand.inkFixed
        case .secondary: return Brand.onSecondary
        case .soft: return Brand.ink
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return Brand.pink
        case .secondary: return Brand.secondaryFill
        case .soft: return Brand.surfaceSoft
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static func pill(_ kind: PillButtonStyle.Kind = .primary, large: Bool = false, fill: Bool = true) -> PillButtonStyle {
        PillButtonStyle(kind: kind, large: large, fill: fill)
    }
}

/// An SF Symbol in a rounded, tinted square.
struct IconSquare: View {
    var systemName: String
    var tint: Color = Brand.purpleText
    var background: Color = Brand.panelLilac
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Highlight chip (yellow by default) with ink text.
struct Chip: View {
    var text: String
    var color: Color = Brand.yellow
    var textColor: Color = Brand.inkFixed

    var body: some View {
        Text(text)
            .font(.outfit(12, .semibold, relativeTo: .caption))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(textColor)
            .background(color, in: Capsule())
    }
}

/// A short status line with a spinner, e.g. while band data downloads.
struct StatusPill: View {
    var text: String
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().tint(Brand.purpleText)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.outfit(15, .semibold, relativeTo: .subheadline))
                if let detail {
                    Text(detail).font(.brandCaption).foregroundStyle(Brand.ink2)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Brand.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Brand.panelLilac, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A row of text with an icon square, for tips and explanations.
struct IconRow: View {
    var systemName: String
    var text: String
    var tint: Color = Brand.purpleText
    var background: Color = Brand.panelLilac

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconSquare(systemName: systemName, tint: tint, background: background, size: 34)
            Text(text)
                .font(.brandSubheadline)
                .foregroundStyle(Brand.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }
}

/// Tiles side by side, stacked at accessibility text sizes so nothing is cut off.
struct TileRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout { content }
    }
}

extension DynamicTypeSize {
    /// Two tile columns, or one at accessibility text sizes.
    func tileColumns(spacing: CGFloat = 12) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: spacing), count: isAccessibilitySize ? 1 : 2)
    }
}

/// Form section header in the eyebrow style.
struct SectionEyebrow: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Eyebrow(text).textCase(nil)
    }
}
