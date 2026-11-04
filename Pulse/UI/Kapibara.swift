import SwiftUI

/// Kapibara Barbara, the MAGIC club's capybara, drawn from the simple side-view capybara on the club's site
/// (a 140 × 110 drawing facing right), with a few moods. Bobs gently unless Reduce Motion is on.
struct Kapibara: View {
    enum Mood: String, CaseIterable {
        /// A yuzu on her head, like the famous capybara photos.
        case chill
        /// Lying down, eyes closed, "z z".
        case sleepy
        /// Headband, mid-stride, motion lines.
        case running
        /// Happy eyes, a medal and ✦ sparkles.
        case proud
        /// Under a blanket with a warm drink: low readiness or the illness flag.
        case resting
    }

    var mood: Mood = .chill
    /// Lighter accents for the dark night card.
    var onDark = false
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = animated && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { timeline in
            let t = moving ? timeline.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                KapibaraArt(mood: mood, onDark: onDark, t: t).draw(in: context, size: size)
            }
        }
        .aspectRatio(KapibaraArt.canvas.width / KapibaraArt.canvas.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(mood.accessibilityLabel)
    }
}

extension Kapibara.Mood {
    var accessibilityLabel: String {
        switch self {
        case .chill: return "Kapibara Barbara z pomarańczą na głowie"
        case .sleepy: return "Kapibara Barbara śpi"
        case .running: return "Kapibara Barbara biegnie"
        case .proud: return "Kapibara Barbara z medalem"
        case .resting: return "Kapibara Barbara odpoczywa pod kocykiem"
        }
    }

    /// Barbara's mood for a night: proud when well rested, under a blanket when low or when the illness flag is up.
    static func forReadiness(_ score: Int?, illness: Bool = false) -> Kapibara.Mood {
        if illness { return .resting }
        guard let score else { return .chill }
        return score >= 67 ? .proud : (score >= 34 ? .chill : .resting)
    }
}

/// The drawing itself. Coordinates are the site's SVG units; the canvas adds a margin for the extras.
struct KapibaraArt {
    static let canvas = CGSize(width: 164, height: 124)
    /// Where the site's 140 × 110 drawing starts inside the canvas.
    static let origin = CGPoint(x: 12, y: 12)

    var mood: Kapibara.Mood
    var onDark: Bool
    /// Seconds, for the idle animation; 0 draws the still pose.
    var t: Double

    private let fur = Color(hex: 0xC79A66)
    private let furDark = Color(hex: 0xB0834F)
    private let snout = Color(hex: 0xA9784A)
    private let eye = Color(hex: 0x4A2E1E)
    private let cheek = Color(hex: 0xF0A8C0)
    private let yuzu = Color(hex: 0xFFA800)
    private let leaf = Color(hex: 0x5DAE4B)

    private var accent: Color { onDark ? Brand.lilac : Brand.purple }
    private var lying: Bool { mood == .sleepy || mood == .resting }

    func draw(in context: GraphicsContext, size: CGSize) {
        var ctx = context
        let scale = min(size.width / Self.canvas.width, size.height / Self.canvas.height)
        ctx.translateBy(x: (size.width - Self.canvas.width * scale) / 2, y: (size.height - Self.canvas.height * scale) / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: Self.origin.x, y: Self.origin.y)

        // Ground shadow.
        ctx.fill(Path(ellipseIn: CGRect(x: 6, y: 100, width: 100, height: 8)), with: .color(.black.opacity(onDark ? 0.28 : 0.08)))

        if mood == .running { drawMotionLines(ctx) }
        if mood == .proud { drawSparkles(ctx) }

        var body = ctx
        body.translateBy(x: 0, y: bob + (lying ? 8 : 0))

        if !lying { drawLegs(body) }
        body.fill(rounded(8, 46, 92, 48, 24), with: .color(fur))
        if mood == .resting { drawBlanket(body) }
        drawHead(body)

        if mood == .chill { drawYuzu(body) }
        if mood == .proud { drawMedal(body) }
        if mood == .sleepy { drawZs(ctx) }
        if mood == .resting { drawMug(ctx) }
    }

    // MARK: Pieces

    private var bob: CGFloat {
        guard t != 0 else { return 0 }
        switch mood {
        case .running: return CGFloat(abs(sin(t * 7))) * -2.2
        case .sleepy, .resting: return CGFloat(sin(t * 1.4)) * 0.8
        default: return CGFloat(sin(t * 2.2)) * 1.4
        }
    }

    private func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, style: .circular)
    }

    private func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }

    private var headPath: Path { rounded(72, 22, 54, 42, 18) }

    private func drawLegs(_ ctx: GraphicsContext) {
        let legs: [CGPoint] = [.init(x: 22, y: 84), .init(x: 44, y: 86), .init(x: 68, y: 86), .init(x: 86, y: 84)]
        for (index, leg) in legs.enumerated() {
            guard mood == .running else {
                ctx.fill(rounded(leg.x, leg.y, 12, 18, 5), with: .color(furDark))
                continue
            }
            // Gallop: legs 0 and 2 swing one way, 1 and 3 the other. Still pose is mid-stride.
            let direction: Double = index % 2 == 0 ? 1 : -1
            let swing = t == 0 ? 0.38 * direction : 0.5 * direction * sin(t * 14)
            var leg2 = ctx
            leg2.translateBy(x: leg.x + 6, y: leg.y + 3)
            leg2.rotate(by: .radians(swing))
            leg2.fill(rounded(-6, -3, 12, 18, 5), with: .color(furDark))
        }
    }

    private func drawHead(_ ctx: GraphicsContext) {
        ctx.fill(headPath, with: .color(fur))
        ctx.fill(Path(ellipseIn: CGRect(x: 77, y: 16, width: 14, height: 12)), with: .color(furDark))
        if mood == .running {
            // Headband, clipped to the head, with its knot flying behind.
            var band = ctx
            band.clip(to: headPath)
            band.fill(Path(CGRect(x: 60, y: 27, width: 80, height: 7)), with: .color(Brand.pinkDeep))
            let flutter = t == 0 ? 0 : CGFloat(sin(t * 12)) * 2
            var knot = ctx
            knot.translateBy(x: 72, y: 30)
            knot.rotate(by: .degrees(-20 + Double(flutter) * 3))
            knot.fill(Path(ellipseIn: CGRect(x: -14, y: -3, width: 14, height: 6)), with: .color(Brand.pinkDeep))
            knot.rotate(by: .degrees(38))
            knot.fill(Path(ellipseIn: CGRect(x: -12, y: -2.5, width: 12, height: 5)), with: .color(Brand.pinkDeep))
        }
        ctx.fill(rounded(104, 38, 30, 22, 11), with: .color(snout))
        ctx.fill(circle(116, 46, 2.2), with: .color(eye))
        ctx.fill(circle(124, 46, 2.2), with: .color(eye))
        drawEye(ctx)
        ctx.fill(circle(100, 50, 4), with: .color(cheek.opacity(mood == .proud ? 0.95 : 0.7)))
    }

    private func drawEye(_ ctx: GraphicsContext) {
        let stroke = StrokeStyle(lineWidth: 1.8, lineCap: .round)
        switch mood {
        case .sleepy:
            var closed = Path()
            closed.move(to: CGPoint(x: 92.5, y: 40))
            closed.addQuadCurve(to: CGPoint(x: 99.5, y: 40), control: CGPoint(x: 96, y: 43.5))
            ctx.stroke(closed, with: .color(eye), style: stroke)
        case .proud:
            var happy = Path()
            happy.move(to: CGPoint(x: 92.5, y: 42))
            happy.addQuadCurve(to: CGPoint(x: 99.5, y: 42), control: CGPoint(x: 96, y: 35.5))
            ctx.stroke(happy, with: .color(eye), style: stroke)
        case .resting:
            // Heavy-lidded.
            ctx.fill(circle(96, 41, 3), with: .color(eye))
            ctx.fill(Path(CGRect(x: 92, y: 36.5, width: 8, height: 4.3)), with: .color(fur))
            var lid = Path()
            lid.move(to: CGPoint(x: 92.6, y: 40.8))
            lid.addLine(to: CGPoint(x: 99.4, y: 40.8))
            ctx.stroke(lid, with: .color(eye), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        case .chill, .running:
            ctx.fill(circle(96, 40, 3), with: .color(eye))
            ctx.fill(circle(97, 39, 0.9), with: .color(.white.opacity(0.8)))
        }
    }

    private func drawYuzu(_ ctx: GraphicsContext) {
        ctx.fill(circle(100, 13, 9.5), with: .color(yuzu))
        ctx.fill(circle(96.5, 9.5, 2.6), with: .color(.white.opacity(0.55)))
        var stem = Path()
        stem.move(to: CGPoint(x: 100, y: 4))
        stem.addQuadCurve(to: CGPoint(x: 102.5, y: 0.8), control: CGPoint(x: 101, y: 1.5))
        ctx.stroke(stem, with: .color(Color(hex: 0x6B4A1E)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        var leafContext = ctx
        leafContext.translateBy(x: 106, y: 2.6)
        leafContext.rotate(by: .degrees(-18))
        leafContext.fill(Path(ellipseIn: CGRect(x: -4.6, y: -2.2, width: 9.2, height: 4.4)), with: .color(leaf))
    }

    private func drawMedal(_ ctx: GraphicsContext) {
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: 79, y: 58))
        ribbon.addLine(to: CGPoint(x: 85, y: 70))
        ribbon.addLine(to: CGPoint(x: 91, y: 58))
        ctx.stroke(ribbon, with: .color(Brand.pinkDeep), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        ctx.fill(circle(85, 74, 6), with: .color(yuzu))
        ctx.fill(star(at: CGPoint(x: 85, y: 74), radius: 3.6), with: .color(.white.opacity(0.9)))
    }

    private func drawSparkles(_ ctx: GraphicsContext) {
        let sparkles: [(CGPoint, CGFloat, Color, Double)] = [
            (CGPoint(x: 62, y: 12), 7, onDark ? Brand.yellow : Brand.orange, 0),
            (CGPoint(x: 136, y: 16), 5.5, onDark ? Brand.pink : Brand.pinkDeep, 1.3),
            (CGPoint(x: 40, y: 30), 4.5, accent, 2.1),
            (CGPoint(x: 142, y: 76), 4, onDark ? Brand.yellow : Brand.orange, 0.7),
        ]
        for (center, radius, color, phase) in sparkles {
            let twinkle = t == 0 ? 1 : 0.75 + 0.25 * CGFloat(sin(t * 3 + phase))
            ctx.fill(star(at: center, radius: radius * twinkle), with: .color(color))
        }
    }

    private func drawMotionLines(_ ctx: GraphicsContext) {
        for (index, y) in [CGFloat(58), 70, 82].enumerated() {
            let shift = t == 0 ? 0 : CGFloat(sin(t * 7 + Double(index))) * 2.5
            let length: CGFloat = index == 1 ? 14 : 10
            var line = Path()
            line.move(to: CGPoint(x: 2 - length + shift, y: y))
            line.addLine(to: CGPoint(x: 2 + shift, y: y))
            ctx.stroke(line, with: .color(accent.opacity(0.8)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    private func drawZs(_ ctx: GraphicsContext) {
        let cycle = t == 0 ? 0.5 : (t * 0.45).truncatingRemainder(dividingBy: 1)
        let zs: [(CGPoint, CGFloat, Double)] = [(CGPoint(x: 120, y: 18), 11, 0), (CGPoint(x: 132, y: 4), 15, 0.5)]
        for (point, size, offset) in zs {
            let phase = (cycle + offset).truncatingRemainder(dividingBy: 1)
            let rise = t == 0 ? 0 : CGFloat(phase) * -4
            let opacity = t == 0 ? 1 : 0.35 + 0.65 * sin(phase * .pi)
            ctx.draw(
                Text("z").font(.outfitFixed(size, .bold)).foregroundColor(accent.opacity(opacity)),
                at: CGPoint(x: point.x, y: point.y + rise)
            )
        }
    }

    private func drawBlanket(_ ctx: GraphicsContext) {
        let blanket = rounded(5, 43, 98, 54, 26)
        var layer = ctx
        layer.clip(to: Path(CGRect(x: 0, y: 30, width: 74, height: 80)))
        layer.fill(blanket, with: .color(Brand.pink))
        var stripes = layer
        stripes.clip(to: blanket)
        for x in stride(from: CGFloat(14), through: 70, by: 14) {
            stripes.fill(Path(CGRect(x: x, y: 30, width: 4, height: 80)), with: .color(Brand.lilac.opacity(0.85)))
        }
        var hem = Path()
        hem.move(to: CGPoint(x: 73, y: 46))
        hem.addLine(to: CGPoint(x: 73, y: 95))
        ctx.stroke(hem, with: .color(Brand.pinkDeep.opacity(0.55)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func drawMug(_ ctx: GraphicsContext) {
        ctx.stroke(circle(128.5, 92, 3.6), with: .color(accent), lineWidth: 2)
        ctx.fill(rounded(113, 84, 15, 17, 3.5), with: .color(accent))
        ctx.fill(rounded(115, 86, 11, 3, 1.5), with: .color(.white.opacity(0.5)))
        for (index, x) in [CGFloat(117.5), 123].enumerated() {
            let sway = t == 0 ? 0 : CGFloat(sin(t * 2 + Double(index))) * 1.2
            var steam = Path()
            steam.move(to: CGPoint(x: x, y: 81))
            steam.addCurve(to: CGPoint(x: x + sway, y: 72), control1: CGPoint(x: x - 3, y: 78), control2: CGPoint(x: x + 3, y: 75))
            ctx.stroke(steam, with: .color(accent.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    /// The ✦ four-point star.
    private func star(at c: CGPoint, radius r: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - r))
        p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
        p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
        return p
    }
}
