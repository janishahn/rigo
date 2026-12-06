import SwiftUI
import TranscribeKit

/// The app's colours. Controls use the system's; these are for what the design draws: the page, the speakers and
/// the marks.
enum Palette {
    /// The transcript's page: a warm off-white, a warm near-black in Dark Mode.
    static let paper = NSColor(light: 0xFAF9F6, dark: 0x1B1A18)
    /// Uncertain words and words heard differently, and nothing else.
    static let attention = NSColor(light: 0xB27A12, dark: 0xE0A83A)
    /// Speaker colours: terracotta, moss, plum, teal, rose and olive. Blue is left to the accent, so a speaker never
    /// looks like a control.
    /// As many as `Transcript.colorCount`.
    static let speakers: [NSColor] = [
        NSColor(light: 0xAB5C29, dark: 0xE0925A), NSColor(light: 0x437D59, dark: 0x7DBB8C),
        NSColor(light: 0x8A5AA0, dark: 0xB98BCD), NSColor(light: 0x2B7D7D, dark: 0x5DBABA),
        NSColor(light: 0xA85870, dark: 0xD08AA0), NSColor(light: 0x6B7632, dark: 0xAEB964),
    ]
    static let speakerColorNames = [
        String(localized: "Terracotta"), String(localized: "Moss"), String(localized: "Plum"), String(localized: "Teal"),
        String(localized: "Rose"), String(localized: "Olive"),
    ]

    /// Colours for a new transcript's speakers: the palette in order, starting with the colour farthest in hue from
    /// the system accent, so the first speaker never looks like the play button or the playhead.
    @MainActor
    static func colors(for count: Int) -> [Int?] {
        func hue(_ color: NSColor) -> CGFloat { color.usingColorSpace(.sRGB)?.hueComponent ?? 0 }
        let accent = hue(.controlAccentColor)
        let distance = { (i: Int) -> CGFloat in
            let d = abs(hue(speakers[i]) - accent)
            return min(d, 1 - d)
        }
        let first = speakers.indices.max { distance($0) < distance($1) } ?? 0
        return (0..<count).map { ($0 + first) % speakers.count }
    }

    /// A mark's ink, the same in the transcript and the Review list: words to check in amber or graphite; changes,
    /// which only Review underlines, in pencil.
    static func ink(_ kind: Mark.Kind) -> NSColor {
        switch kind {
        case .uncertain, .heard: attention
        case .suggestion: .secondaryLabelColor
        case .correction, .smoothed: NSColor.tertiaryLabelColor.withAlphaComponent(0.8)
        }
    }
}

/// Padding and stack spacing, by role (DESIGN.md, Spacing).
enum Space {
    /// Between stacked lines of one item; a list row's vertical padding.
    static let xxs: CGFloat = 2
    /// An icon and its label; a capsule's vertical padding.
    static let xs: CGFloat = 4
    /// Between controls in a row and items in a small group.
    static let s: CGFloat = 8
    /// A list row's horizontal padding, and the leading of a section label over the rows.
    static let row: CGFloat = 10
    /// Between rows of a form or steps of a list.
    static let m: CGFloat = 12
    /// The inset of a panel or popover.
    static let l: CGFloat = 16
    /// The inset of a sheet or window; between groups in it.
    static let xl: CGFloat = 20
    /// Between sections.
    static let xxl: CGFloat = 24
    /// A page's outer margin.
    static let page: CGFloat = 40
}

extension NSColor {
    /// A colour for light and dark appearances, from 0xRRGGBB values.
    convenience init(light: UInt32, dark: UInt32) {
        func color(_ rgb: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
        self.init(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? color(dark) : color(light)
        }
    }
}

/// Shapes that look drawn by hand: every line wobbles a little, the same way each time.
enum Sketch {
    /// A deterministic wobble in -1...1 for a seed.
    static func wobble(_ seed: Int) -> CGFloat {
        var x = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 31
        x &*= 0xBF58_476D_1CE4_E5B9
        x ^= x >> 29
        return CGFloat(x % 2001) / 1000 - 1
    }

    /// A smooth wobble of about ±1.5 pt along a line, the same for the same x and seed, so pieces of one line drawn
    /// separately meet exactly.
    static func drift(_ x: CGFloat, seed: Int) -> CGFloat {
        let p = CGFloat(seed) * 1.37
        return 0.8 * sin(x / 23 + p) + 0.45 * sin(x / 9.7 + p * 2.1) + 0.22 * sin(x / 4.3 + p * 3.3)
    }

    /// A pencil line from x0 to x1 around the height `middle`.
    static func line(from x0: CGFloat, to x1: CGFloat, middle: CGFloat, seed: Int) -> Path {
        Path { path in
            var x = x0
            path.move(to: CGPoint(x: x, y: middle + drift(x, seed: seed)))
            while x < x1 {
                x = min(x + 3, x1)
                path.addLine(to: CGPoint(x: x, y: middle + drift(x, seed: seed)))
            }
        }
    }

    /// A line through the points, bent slightly between them like a pen stroke.
    static func stroke(through points: [CGPoint], seed: Int, bend: CGFloat = 1.5) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for (i, point) in points.dropFirst().enumerated() {
                let previous = points[i]
                let middle = CGPoint(
                    x: (previous.x + point.x) / 2 + wobble(seed &+ i) * bend,
                    y: (previous.y + point.y) / 2 + wobble(seed &+ i &+ 101) * bend)
                path.addQuadCurve(to: point, control: middle)
            }
        }
    }
}

/// A turn of a speaker, in seconds, for drawing a recording by who speaks when.
struct SpeakerSpan: Equatable {
    var start: TimeInterval
    var end: TimeInterval
    var color: Color
}

extension Transcript {
    /// Who speaks when, in the speakers' colours: the speaker model's turns, and over them the words the user gave to
    /// another speaker. The first span at a time gives its colour, so the latest change goes first.
    var speakerSpans: [SpeakerSpan] {
        let span = { (start: TimeInterval, end: TimeInterval, speaker: Int) in
            SpeakerSpan(start: start, end: end, color: Color(nsColor: Palette.speakers[self.colorIndex(of: speaker)]))
        }
        return speakerChanges.reversed().map {
            span(words[$0.words.lowerBound].start, words[$0.words.upperBound - 1].end, $0.speaker)
        } + turns.map { span($0.start, $0.end, $0.speaker) }
    }
}

/// A recording on its way to a transcript: its waveform in pencil, inked as far as it is transcribed; underlined by
/// a second pen as far as each later step has got; in the speakers' colours once it is done. Minute marks below.
struct RecordingProgress: View {
    enum Phase: Equatable {
        case waiting
        case transcribing(Double)
        /// A step after the transcription, as far as it has got.
        case underlining(Double)
        case done([SpeakerSpan])
    }

    /// The recording's loudness, nil while it is read.
    let levels: [Float]?
    let duration: TimeInterval
    let phase: Phase
    @State private var wiped: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 48

    var body: some View {
        // Nothing while the recording is read: a flat placeholder would be drawn at full height.
        let levels = levels ?? []
        let ink = Color.primary.opacity(0.8)
        VStack(spacing: Space.xs) {
            ZStack(alignment: .topLeading) {
                switch phase {
                case .done(let spans):
                    PencilWaveform(levels: levels, duration: duration, progress: 1, ink: ink, height: Self.height)
                        .opacity(1 - wiped)
                    PencilWaveform(levels: levels, spans: spans, duration: duration, progress: 1, height: Self.height)
                        .mask(alignment: .leading) {
                            GeometryReader { size in Rectangle().frame(width: size.size.width * wiped) }
                        }
                case .transcribing(let fraction):
                    PencilWaveform(levels: levels, duration: duration, progress: fraction, ink: ink, height: Self.height)
                    Canvas { context, size in
                        let x = size.width * CGFloat(fraction)
                        let pen = Sketch.stroke(through: [CGPoint(x: x + 0.3, y: 1), CGPoint(x: x - 0.3, y: size.height - 1)], seed: 4, bend: 0.3)
                        context.stroke(pen, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                    .frame(height: Self.height)
                case .underlining(let fraction):
                    PencilWaveform(levels: levels, duration: duration, progress: 1, ink: ink, height: Self.height)
                    Canvas { context, size in
                        guard fraction > 0 else { return }
                        let pen = Sketch.line(from: 0, to: max(1, size.width * CGFloat(fraction)), middle: size.height - 1.5, seed: 7)
                        context.stroke(pen, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    }
                    .frame(height: Self.height + 6)
                case .waiting:
                    PencilWaveform(levels: levels, duration: duration, progress: 0, ink: ink, height: Self.height)
                }
            }
            .frame(height: Self.height + 6, alignment: .top)
            MinuteTicks(duration: duration)
        }
        .accessibilityHidden(true)
        .onChange(of: phase) { old, new in
            // The speakers' colours wipe in from the left when the transcription finishes here.
            guard case .done = new, !reduceMotion else { return }
            // Not again when the speakers change later.
            if case .done = old { return }
            wiped = 0
            withAnimation(.easeOut(duration: 0.6)) { wiped = 1 }
        }
    }
}

/// Minute marks under a recording, at a step that gives at most seven.
struct MinuteTicks: View {
    let duration: TimeInterval

    var body: some View {
        Canvas { context, size in
            guard duration > 0 else { return }
            let step = [15.0, 30, 60, 120, 300, 600, 900, 1800, 3600].first { duration / $0 <= 7 }
                ?? (duration / 7 / 3600).rounded(.up) * 3600
            var t = step
            while t < duration - step * 0.3 {
                let x = size.width * t / duration
                context.stroke(
                    Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: 5)) },
                    with: .color(Color(nsColor: .separatorColor)), lineWidth: 1)
                let label = Style.clock(t, duration: duration)
                context.draw(Text(label).font(.caption).monospacedDigit().foregroundStyle(.secondary), at: CGPoint(x: x, y: 14))
                t += step
            }
        }
        .frame(height: 20)
    }
}

/// A recording's loudness as pencil strokes, each in the colour of whoever speaks there, or `ink` outside every
/// speaker's turn. The part before `progress` is drawn in full, the rest faintly.
struct PencilWaveform: View {
    let levels: [Float]
    var spans: [SpeakerSpan] = []
    let duration: TimeInterval
    let progress: Double
    var ink = Color(nsColor: .tertiaryLabelColor)
    var height: CGFloat = 32
    @Environment(\.colorScheme) private var colorScheme

    static let pitch: CGFloat = 3.5

    var body: some View {
        Canvas { context, size in
            let strokes = Self.strokes(levels: levels, spans: spans, duration: duration, size: size, ink: ink)
            let x = size.width * CGFloat(progress)
            let later = colorScheme == .dark ? 0.45 : 0.38
            for (clip, opacity) in [(CGRect(x: x, y: 0, width: size.width, height: size.height), later),
                                    (CGRect(x: -2, y: 0, width: x + 2, height: size.height), 1.0)] {
                var layer = context
                layer.clip(to: Path(clip))
                layer.opacity = opacity
                for (path, color) in strokes {
                    layer.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    /// One stroke every 3.5 pt, its height the mean loudness there, leaning and bending a little, grouped by colour.
    static func strokes(levels: [Float], spans: [SpeakerSpan], duration: TimeInterval, size: CGSize, ink: Color)
        -> [(Path, Color)]
    {
        let n = Int(size.width / pitch)
        guard n > 0, !levels.isEmpty, duration > 0 else { return [] }
        let per = Double(levels.count) / Double(n)
        let means = (0..<n).map { i -> Float in
            let a = Int(Double(i) * per), b = max(a + 1, min(levels.count, Int(Double(i + 1) * per)))
            return levels[a..<b].reduce(0, +) / Float(b - a)
        }
        let loud = means.sorted()[min(n - 1, n * 99 / 100)]
        let middle = size.height / 2
        var paths: [Int: Path] = [:]
        var colors: [Color] = spans.map(\.color)
        let gap = colors.count
        colors.append(ink)
        for (i, mean) in means.enumerated() {
            let t = (Double(i) + 0.5) / Double(n) * duration
            let key = spans.firstIndex { t >= $0.start - 0.2 && t <= $0.end + 0.2 } ?? gap
            let h = max(1.2, CGFloat(pow(min(1, mean / max(loud, 1e-6)), 1.15)) * (size.height - 6))
                * (1 + Sketch.wobble(i) * 0.06)
            let x = (CGFloat(i) + 0.5) * pitch + Sketch.wobble(i &+ 500) * 0.2
            let lean = Sketch.wobble(i &+ 1000) * 0.4, bend = Sketch.wobble(i &+ 1500) * 0.45
            paths[key, default: Path()].move(to: CGPoint(x: x + lean, y: middle - h / 2))
            paths[key]!.addQuadCurve(to: CGPoint(x: x - lean, y: middle + h / 2), control: CGPoint(x: x + bend, y: middle))
        }
        return paths.map { ($0.value, colors[$0.key]) }
    }
}

/// A tick that draws itself when it appears, unless `draws` is false: for what was done before it was shown.
struct SketchedCheck: View {
    let color: Color
    @State private var drawn: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(color: Color = .secondary, draws: Bool = true) {
        self.color = color
        _drawn = State(initialValue: draws ? 0 : 1)
    }

    /// The tick of a 16 pt box, drawn in two pen movements.
    struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            let s = rect.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
            return Path { path in
                path.move(to: p(3, 9))
                path.addCurve(to: p(6.5, 12.8), control1: p(4.5, 10), control2: p(5.5, 11.5))
                path.addCurve(to: p(13, 3.4), control1: p(8, 8.8), control2: p(10.5, 5.8))
            }
        }
    }

    var body: some View {
        Tick()
            .trim(from: 0, to: reduceMotion ? 1 : drawn)
            .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            .onAppear { withAnimation(.easeOut(duration: 0.24)) { drawn = 1 } }
    }
}

/// A cross that draws itself when it appears, for a step that failed, unless `draws` is false.
struct SketchedCross: View {
    @State private var drawn: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(draws: Bool = true) {
        _drawn = State(initialValue: draws ? 0 : 1)
    }

    struct Cross: Shape {
        func path(in rect: CGRect) -> Path {
            let s = rect.width / 16
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
            return Path { path in
                path.move(to: p(4, 4))
                path.addCurve(to: p(12, 12.2), control1: p(6.8, 6.6), control2: p(9.4, 9.4))
                path.move(to: p(12, 4.2))
                path.addCurve(to: p(4, 12), control1: p(9.3, 6.8), control2: p(6.7, 9.5))
            }
        }
    }

    var body: some View {
        Cross()
            .trim(from: 0, to: reduceMotion ? 1 : drawn)
            .stroke(Color(nsColor: .systemRed), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            .onAppear { withAnimation(.easeOut(duration: 0.24)) { drawn = 1 } }
    }
}

/// A pencil circle going round, for the step in progress.
struct SketchedCircle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Turned by the clock, not by an animation, which would also animate the circle's first layout.
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let turn = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1
            Canvas { context, size in
                context.stroke(
                    Self.circle(in: size).trimmedPath(from: 0, to: 0.72), with: .color(.accentColor),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .rotationEffect(.degrees(turn * 360))
        }
    }

    /// A circle drawn by hand, from the top clockwise.
    static func circle(in size: CGSize) -> Path {
        let r = min(size.width, size.height) / 2 - 1.5
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let points = (0...24).map { k -> CGPoint in
            let a = Double(k) / 24 * 2 * .pi - .pi / 2
            let rr = r * (1 + Sketch.wobble(k % 24) * 0.05)
            return CGPoint(x: center.x + rr * cos(a), y: center.y + rr * sin(a))
        }
        return Sketch.stroke(through: points, seed: 11, bend: 0.4)
    }
}

/// The hand-drawn circle of a step that tells its progress, inked clockwise as far as it has got.
struct SketchedRing: View {
    let fraction: Double

    var body: some View {
        Canvas { context, size in
            let circle = SketchedCircle.circle(in: size)
            let style = StrokeStyle(lineWidth: 2, lineCap: .round)
            context.stroke(circle, with: .color(Color(nsColor: .quaternaryLabelColor)), style: style)
            context.stroke(circle.trimmedPath(from: 0, to: max(0.02, min(1, fraction))), with: .color(.accentColor), style: style)
        }
    }
}

/// A rounded rectangle traced by hand, for a drop target: corners and the middles of the sides a little off.
struct SketchedOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 16, inset: CGFloat = 1.5
        let (x0, y0, x1, y1) = (rect.minX + inset, rect.minY + inset, rect.maxX - inset, rect.maxY - inset)
        var k = 29
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            k += 2
            return CGPoint(x: x + Sketch.wobble(k) * 2, y: y + Sketch.wobble(k + 1) * 2)
        }
        return Path { path in
            path.move(to: p(x0 + r, y0))
            path.addQuadCurve(to: p(x1 - r, y0), control: p(rect.midX, y0))
            path.addQuadCurve(to: p(x1, y0 + r), control: p(x1, y0))
            path.addQuadCurve(to: p(x1, y1 - r), control: p(x1, rect.midY))
            path.addQuadCurve(to: p(x1 - r, y1), control: p(x1, y1))
            path.addQuadCurve(to: p(x0 + r, y1), control: p(rect.midX, y1))
            path.addQuadCurve(to: p(x0, y1 - r), control: p(x0, y1))
            path.addQuadCurve(to: p(x0, y0 + r), control: p(x0, rect.midY))
            path.addQuadCurve(to: p(x0 + r + 1, y0 + 0.5), control: p(x0, y0))
        }
    }
}
