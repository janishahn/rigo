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

/// A recording on its way to a transcript: its waveform in faint pencil as far as it has been read, inked as far as
/// the words are, and in the speakers' colours once they are known, wiping in from the left. Minute marks below.
struct RecordingProgress: View {
    /// The recording's loudness, nil while the window reads it.
    let levels: [Float]?
    let duration: TimeInterval
    /// How much of the recording the transcription has read.
    let read: Double
    /// How far the words are.
    let inked: Double
    /// Who speaks when, once the speakers are known.
    let spans: [SpeakerSpan]
    @State private var wiped: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 48

    var body: some View {
        // Nothing while the recording is read: a flat placeholder would be drawn at full height.
        let levels = levels ?? []
        VStack(spacing: Space.xs) {
            ZStack(alignment: .topLeading) {
                PencilWaveform(
                    levels: levels, duration: duration, progress: inked, ink: Color.primary.opacity(0.8), height: Self.height,
                    read: read)
                    .opacity(spans.isEmpty ? 1 : 1 - wiped)
                if !spans.isEmpty {
                    PencilWaveform(levels: levels, spans: spans, duration: duration, progress: 1, height: Self.height, read: read)
                        .mask(alignment: .leading) {
                            GeometryReader { size in Rectangle().frame(width: size.size.width * wiped) }
                        }
                }
            }
            .frame(height: Self.height)
            MinuteTicks(duration: duration)
        }
        .accessibilityHidden(true)
        .onChange(of: spans.isEmpty) { _, empty in
            // The speakers' colours wipe in from the left when they become known here, not on a page opened after.
            guard !empty, !reduceMotion else { return }
            wiped = 0
            withAnimation(.easeOut(duration: 0.6)) { wiped = 1 }
        }
    }
}

/// The transcript to be, as a small page: a line for each stretch of the recording, as long as there is speech in it,
/// in paragraphs that break where the recording is quietest. The lines are drawn as far as the words are; the stroke
/// beside each paragraph takes the colour of whoever speaks most in it once the speakers are known, wiping in from
/// the top; the words to check are dotted under their lines.
struct PageOutline: View {
    /// The recording's loudness, nil while the window reads it.
    let levels: [Float]?
    let duration: TimeInterval
    let inked: Double
    let spans: [SpeakerSpan]
    /// The times and kinds of the words to check, once they are known.
    let marks: [(time: TimeInterval, kind: Mark.Kind)]?
    @State private var wiped: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let lines = 14
    static let paragraphs = 6
    static let lineHeight: CGFloat = 4
    static let pitch: CGFloat = 9
    static let paragraphGap: CGFloat = 7
    static let inset: CGFloat = 14
    static let barWidth: CGFloat = 2.5
    static let height = inset * 2 + CGFloat(lines - 1) * pitch + lineHeight + CGFloat(paragraphs - 1) * paragraphGap

    /// Each line's length as a share of the width, from how much of its stretch is loud, and the first line of each
    /// paragraph: the start, and the boundaries between lines where the recording is quietest.
    static func layout(_ levels: [Float]) -> (lengths: [CGFloat], starts: [Int]) {
        // Nothing until the recording's loudness is known.
        guard levels.count >= lines else { return (Array(repeating: 0, count: lines), [0]) }
        let bound = { (i: Int) in levels.count * i / lines }
        let lengths = (0..<lines).map { i -> CGFloat in
            let part = levels[bound(i)..<bound(i + 1)]
            let loud = part.filter { $0 > 0.1 }.count
            // No line where nobody speaks.
            return loud == 0 ? 0 : 0.4 + 0.55 * CGFloat(loud) / CGFloat(part.count)
        }
        let reach = max(1, levels.count / (lines * 4))
        let quiet = (1..<lines).map { b in
            let part = levels[max(0, bound(b) - reach)..<min(levels.count, bound(b) + reach)]
            return (b, part.reduce(0, +) / Float(part.count))
        }
        // At least two lines in each paragraph, so a few quiet boundaries close together do not make one-line ones.
        var starts = [0]
        for (b, _) in quiet.sorted(by: { $0.1 < $1.1 })
        where starts.count < paragraphs && b <= lines - 2 && starts.allSatisfy({ abs($0 - b) >= 2 }) {
            starts.append(b)
        }
        return (lengths, starts.sorted())
    }

    var body: some View {
        let (lengths, starts) = Self.layout(levels ?? [])
        let ends = starts.dropFirst() + [Self.lines]
        let top = { (line: Int) in
            Self.inset + CGFloat(line) * Self.pitch + CGFloat(starts.filter { $0 <= line }.count - 1) * Self.paragraphGap
        }
        let drawn = { (line: Int) in min(1, max(0, inked * Double(Self.lines) - Double(line))) }
        GeometryReader { size in
            let left = Self.inset + Self.barWidth + Space.s
            let room = max(0, size.size.width - left - Self.inset)
            let length = { (line: Int) in room * lengths[line] }
            let paragraphs = Array(zip(starts, ends))
            let bars = { (styles: [AnyShapeStyle]) in
                ZStack(alignment: .topLeading) {
                    ForEach(paragraphs.indices, id: \.self) { p in
                        let (start, end) = paragraphs[p]
                        Capsule()
                            .fill(styles[p])
                            .frame(width: Self.barWidth, height: top(end - 1) - top(start) + Self.lineHeight)
                            .padding(.leading, Self.inset)
                            .padding(.top, top(start))
                            .opacity(drawn(start) > 0 && lengths[start..<end].contains { $0 > 0 } ? 1 : 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            ZStack(alignment: .topLeading) {
                bars(paragraphs.map { _ in AnyShapeStyle(.quaternary) })
                    .opacity(spans.isEmpty ? 1 : 1 - wiped)
                if !spans.isEmpty {
                    bars(paragraphs.map { color(from: $0.0, to: $0.1).map { AnyShapeStyle($0.opacity(0.6)) } ?? AnyShapeStyle(.quaternary) })
                        .mask(alignment: .top) { Rectangle().frame(height: Self.height * wiped) }
                }
                ForEach(0..<Self.lines, id: \.self) { line in
                    Capsule()
                        .fill(.tertiary)
                        .frame(width: length(line) * drawn(line), height: Self.lineHeight)
                        .offset(x: left, y: top(line))
                }
                Canvas { context, _ in
                    guard duration > 0 else { return }
                    for (time, kind) in marks ?? [] {
                        let at = min(Double(Self.lines) - 0.001, max(0, time / duration * Double(Self.lines)))
                        let line = Int(at)
                        guard lengths[line] > 0 else { continue }
                        let x = left + length(line) * (at - Double(line))
                        let y = top(line) + Self.lineHeight + 2
                        context.stroke(
                            Path { $0.move(to: CGPoint(x: x, y: y)); $0.addLine(to: CGPoint(x: x + 8, y: y)) },
                            with: .color(Color(nsColor: Palette.ink(kind))),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.1, 2.5]))
                    }
                }
                .opacity(marks == nil ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: marks == nil)
            }
        }
        .frame(height: Self.height)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .onChange(of: spans.isEmpty) { _, empty in
            guard !empty, !reduceMotion else { return }
            wiped = 0
            withAnimation(.easeOut(duration: 0.6)) { wiped = 1 }
        }
    }

    /// The colour of whoever speaks most in the lines from `start` to `end`, all their turns there counted; nil where
    /// nobody speaks.
    private func color(from start: Int, to end: Int) -> Color? {
        let from = duration * Double(start) / Double(Self.lines), to = duration * Double(end) / Double(Self.lines)
        var speaking: [Color: TimeInterval] = [:]
        for span in spans where min(span.end, to) > max(span.start, from) {
            speaking[span.color, default: 0] += min(span.end, to) - max(span.start, from)
        }
        return speaking.max { $0.value < $1.value }?.key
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
/// speaker's turn. The part before `progress` is drawn in full, the rest faintly, and nothing after `read`.
struct PencilWaveform: View {
    let levels: [Float]
    var spans: [SpeakerSpan] = []
    let duration: TimeInterval
    let progress: Double
    var ink = Color(nsColor: .tertiaryLabelColor)
    var height: CGFloat = 32
    /// How much of the recording has been read: no strokes after it.
    var read = 1.0
    @Environment(\.colorScheme) private var colorScheme

    static let pitch: CGFloat = 3.5

    var body: some View {
        Canvas { context, size in
            let strokes = Self.strokes(levels: levels, spans: spans, duration: duration, size: size, ink: ink)
            let x = size.width * CGFloat(progress)
            let later = colorScheme == .dark ? 0.45 : 0.38
            context.clip(to: Path(CGRect(x: -2, y: 0, width: size.width * CGFloat(read) + 2, height: size.height)))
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

/// A symbol that draws itself when it appears, unless `draws` is false: for what was done before it was shown. With
/// Reduce Motion it stands still.
struct DrawnSymbol: View {
    let name: String
    @State private var drawn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(name: String, draws: Bool = true) {
        self.name = name
        _drawn = State(initialValue: !draws)
    }

    var body: some View {
        Image(systemName: name)
            .symbolEffect(.drawOn, isActive: !drawn && !reduceMotion)
            .task { drawn = true }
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
