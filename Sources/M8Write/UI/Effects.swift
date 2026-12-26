import M8WriteCore
import SwiftUI

/// Every colour comes from the icon: aqua light running into deep ink, with a white line on top.
enum Theme {
    nonisolated static let accent = Color(light: Color(red: 0.0, green: 0.40, blue: 0.66), dark: Color(red: 0.36, green: 0.89, blue: 0.93))
    /// Dark enough for white button labels in both appearances.
    static let button = Color(red: 0.0, green: 0.38, blue: 0.64)
    nonisolated static let removed = Color(light: Color(red: 0.78, green: 0.20, blue: 0.22), dark: Color(red: 1.0, green: 0.55, blue: 0.54))
    /// Small labels on glass, where the system's secondary colour is too faint to read.
    static let quiet = Color.primary.opacity(0.74)
    static let aqua = Color(red: 0.0, green: 0.76, blue: 0.76)
    static let rim = Color(red: 0.36, green: 0.98, blue: 0.94)
    static let ink = LinearGradient(
        stops: [
            .init(color: aqua, location: 0), .init(color: Color(red: 0.0, green: 0.36, blue: 0.62), location: 0.42),
            .init(color: Color(red: 0.0, green: 0.03, blue: 0.43), location: 1),
        ],
        startPoint: UnitPoint(x: 0, y: 0.1), endPoint: UnitPoint(x: 1, y: 0.9))
    /// One bright aqua streak that fades into ink, like the light on the rim of the lens.
    static let edge: [Color] = [
        rim, Color(red: 0.86, green: 1.0, blue: 1.0), rim, Color(red: 0.0, green: 0.62, blue: 0.92),
        Color(red: 0.05, green: 0.25, blue: 0.78), Color(red: 0.0, green: 0.55, blue: 0.86), rim,
    ]
}

nonisolated extension Color {
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

/// A thin light that travels along the edge of the glass while a model is working.
struct EdgeLight: View {
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let gradient = AngularGradient(
                colors: Theme.edge, center: .center,
                angle: .degrees(reduceMotion ? 0 : (seconds * 110).truncatingRemainder(dividingBy: 360)))
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(gradient, lineWidth: 1.5).opacity(0.9)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fades each letter in as the text streams.
struct RevealRenderer: TextRenderer {
    /// In characters, as the text grows.
    var revealed: Double
    var characters: Int
    private static let softness = 14.0

    var animatableData: Double {
        get { revealed }
        set { revealed = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // One character can take several glyphs, as in Hindi.
        let glyphs = layout.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        let step = Double(characters) / Double(max(glyphs, 1))
        var index = 0.0
        for line in layout {
            for run in line {
                if revealed - index - Double(run.count) * step >= Self.softness {
                    context.draw(run)
                    index += Double(run.count) * step
                    continue
                }
                for glyph in run {
                    let progress = min(1, max(0, (revealed - index) / Self.softness))
                    index += step
                    if progress >= 1 {
                        context.draw(glyph)
                    } else if progress > 0 {
                        var copy = context
                        copy.opacity = progress
                        copy.draw(glyph)
                    }
                }
            }
        }
    }
}

struct StreamingText: View {
    var text: String
    @State private var revealed = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Text(text)
        } else {
            Text(text)
                .textRenderer(RevealRenderer(revealed: revealed, characters: text.count))
                .onChange(of: text.count, initial: true) { _, count in
                    withAnimation(.easeOut(duration: 0.3)) { revealed = Double(count) + 14 }
                }
        }
    }
}

// MARK: - Changes

extension TextDiff {
    var attributed: AttributedString {
        var out = AttributedString()
        for (index, segment) in segments.enumerated() {
            guard segment.kind != .same else { out += AttributedString(segment.text); continue }
            let isSpace: (Character) -> Bool = { $0.isWhitespace }
            let lead = segment.text.prefix(while: isSpace)
            let core = segment.text.dropFirst(lead.count)
            let trail = String(core.reversed().prefix(while: isSpace).reversed())
            var part = AttributedString(String(core.dropLast(trail.count)))
            if segment.kind == .removed {
                part.foregroundColor = Theme.removed.opacity(0.85)
                part.strikethroughStyle = .single
            } else {
                part.foregroundColor = Theme.accent
                part.backgroundColor = Theme.accent.opacity(0.14)
            }
            out += AttributedString(String(lead)) + part + AttributedString(trail)
            let next = segments.indices.contains(index + 1) ? segments[index + 1] : nil
            if segment.kind == .removed, next?.kind == .added, trail.isEmpty, next?.text.first?.isWhitespace == false {
                out += AttributedString(" ")
            }
        }
        return out
    }
}

struct KeyHint: View {
    var keys: String
    var body: some View {
        Text(keys)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(minHeight: 18)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5, style: .continuous))
    }
}

/// The line from the icon: it waves on the left and is straight once it is inside the lens.
nonisolated struct ProofLine: Shape {
    /// Moves the wave to the right, one full wave per unit.
    var phase: CGFloat = 0
    var amplitude: CGFloat = 0.1
    var lineWidth: CGFloat = 0.05
    var wavelength: CGFloat = 0.27
    /// Where the wave starts to settle and where it is straight.
    var settles: ClosedRange<CGFloat> = 0.2...0.5

    var animatableData: CGFloat {
        get { amplitude }
        set { amplitude = newValue }
    }

    static let steps = 72

    func points(in rect: CGRect) -> [CGPoint] {
        (0...Self.steps).map { step in
            let x = CGFloat(step) / CGFloat(Self.steps)
            let settled = min(1, max(0, (x - settles.lowerBound) / (settles.upperBound - settles.lowerBound)))
            let height = amplitude * (1 - settled * settled * (3 - 2 * settled))
            return CGPoint(
                x: rect.minX + x * rect.width,
                y: rect.midY - height * rect.height * sin((x / wavelength - phase) * 2 * .pi))
        }
    }

    func path(in rect: CGRect) -> Path {
        var line = Path()
        line.addLines(points(in: rect))
        return line.strokedPath(StrokeStyle(lineWidth: lineWidth * rect.height, lineCap: .round, lineJoin: .round))
    }
}

/// The icon reduced to one colour, for the menu bar and small sizes.
nonisolated struct LogoMark: Shape {
    var phase: CGFloat = 0.5
    var amplitude: CGFloat = 0.17
    /// At 1 the line has become a check mark.
    var check: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let size = min(rect.width, rect.height)
        let square = CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        var mark = Path(ellipseIn: square.insetBy(dx: size * 0.055, dy: size * 0.055)).strokedPath(StrokeStyle(lineWidth: size * 0.09))
        let inner = square.insetBy(dx: size * 0.2, dy: 0)
        let wave = ProofLine(phase: phase, amplitude: amplitude, lineWidth: 0.1, wavelength: 0.56, settles: 0.36...0.66)
        guard check > 0 else {
            mark.addPath(wave.path(in: inner))
            return mark
        }
        let points = wave.points(in: inner).enumerated().map { step, point in
            let target = Self.checkPoint(CGFloat(step) / CGFloat(ProofLine.steps), in: square)
            return CGPoint(x: point.x + (target.x - point.x) * check, y: point.y + (target.y - point.y) * check)
        }
        var line = Path()
        line.addLines(points)
        mark.addPath(line.strokedPath(StrokeStyle(lineWidth: size * 0.1, lineCap: .round, lineJoin: .round)))
        return mark
    }

    /// A point on the check mark, by the share of its length.
    private static func checkPoint(_ share: CGFloat, in square: CGRect) -> CGPoint {
        let start = CGPoint(x: 0.3, y: 0.52), corner = CGPoint(x: 0.44, y: 0.66), end = CGPoint(x: 0.7, y: 0.36), turn: CGFloat = 1 / 3
        let (from, to, t) = share < turn ? (start, corner, share / turn) : (corner, end, (share - turn) / (1 - turn))
        return CGPoint(x: square.minX + (from.x + (to.x - from.x) * t) * square.width, y: square.minY + (from.y + (to.y - from.y) * t) * square.height)
    }
}

/// The mark at work: the wave keeps running into the lens and comes out straight. Once the work is done, it folds into a check mark.
struct StatusMark: View {
    var isDone = false
    @State private var doneAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let foldTime = 0.35

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            LogoMark(phase: reduceMotion ? 0.5 : Theme.phase(at: context.date, wavesPerSecond: 1.1), check: check(at: context.date)).fill(Theme.accent)
        }
        .onChange(of: isDone, initial: true) { _, isDone in doneAt = isDone ? .now : nil }
        .accessibilityHidden(true)
    }

    private func check(at date: Date) -> CGFloat {
        guard isDone else { return 0 }
        guard !reduceMotion else { return 1 }
        let t = min(1, max(0, date.timeIntervalSince(doneAt ?? date) / Self.foldTime)) - 1
        return 1 + t * t * t
    }
}

/// The icon itself, alive. The lens is drawn, because Liquid Glass blurs what is behind it and hides the line.
struct LivingIcon: View {
    var size: CGFloat
    @State private var amplitude: CGFloat = 0.095
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Theme.ink
            TimelineView(.animation(paused: reduceMotion)) { context in
                ProofLine(phase: reduceMotion ? 0.5 : Theme.phase(at: context.date, wavesPerSecond: 0.35), amplitude: amplitude, lineWidth: 0.048)
                    .fill(.white)
            }
            .padding(.horizontal, -size * 0.04)
            lens.frame(width: size * 0.68, height: size * 0.68)
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
        .shadow(color: Color(red: 0, green: 0.2, blue: 0.5).opacity(0.35), radius: size * 0.12, y: size * 0.06)
        .onTapGesture {
            guard !reduceMotion else { return }
            withAnimation(.spring(duration: 0.25, bounce: 0.2)) { amplitude = 0.21 } completion: {
                withAnimation(.spring(duration: 1.1, bounce: 0.45)) { amplitude = 0.095 }
            }
        }
        .accessibilityHidden(true)
    }

    private var lens: some View {
        ZStack {
            Circle().fill(
                RadialGradient(
                    stops: [.init(color: .clear, location: 0.62), .init(color: Theme.rim.opacity(0.55), location: 1)],
                    center: UnitPoint(x: 0.47, y: 0.42), startRadius: 0, endRadius: size * 0.4))
            Circle()
                .fill(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0)], startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.42, y: 0.42)))
                .mask {
                    Circle().overlay { Circle().offset(x: size * 0.05, y: size * 0.13).blendMode(.destinationOut) }.compositingGroup()
                }
                .padding(size * 0.022)
            Circle().strokeBorder(
                LinearGradient(colors: [.white, Theme.rim.opacity(0.7), .white.opacity(0.9)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: size * 0.013)
        }
        .shadow(color: Theme.rim.opacity(0.5), radius: size * 0.03)
    }
}

extension Theme {
    /// Kept between 0 and 1, so a large time value does not lose precision and make the wave stutter.
    static func phase(at date: Date, wavesPerSecond: Double) -> CGFloat {
        CGFloat((date.timeIntervalSinceReferenceDate * wavesPerSecond).truncatingRemainder(dividingBy: 1))
    }
}
