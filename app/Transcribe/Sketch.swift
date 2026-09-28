import AVFoundation
import SwiftUI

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

/// The loudness of a recording in `count` slices from 0 to 1, for drawing its waveform.
enum Levels {
    static func load(_ url: URL, count: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let slice = max(1, Int(file.length) / count)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(slice))!
        var decibels: [Float] = []
        while decibels.count < count, file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(slice))
            let channel = buffer.floatChannelData![0]
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += channel[i] * channel[i] }
            decibels.append(10 * log10(max(sum / Float(max(1, buffer.frameLength)), 1e-12)))
        }
        // Speech is about equally loud slice by slice, so the scale runs from the quieter slices to the loudest,
        // which makes pauses and loud passages visible.
        let sorted = decibels.sorted()
        guard let loudest = sorted.last else { return [] }
        let quiet = sorted[sorted.count / 10]
        return decibels.map { max(0.06, min(1, 0.2 + 0.8 * ($0 - quiet) / max(loudest - quiet, 1))) }
    }
}

/// A recording's waveform as a row of pencil strokes. The part before `progress` is drawn in `ink`, the rest faintly.
struct SketchedWaveform: View {
    let levels: [Float]
    var progress: Double = 1
    var ink: Color = .accentColor

    var body: some View {
        Canvas { context, size in
            let count = max(levels.count, 1)
            let step = size.width / CGFloat(count)
            let middle = size.height / 2
            for (i, level) in levels.enumerated() {
                let x = (CGFloat(i) + 0.5) * step + Sketch.wobble(i) * step * 0.15
                let height = max(2, CGFloat(level) * (size.height - 4)) * (1 + Sketch.wobble(i &+ 7) * 0.08)
                let top = CGPoint(x: x + Sketch.wobble(i &+ 13) * 0.6, y: middle - height / 2)
                let bottom = CGPoint(x: x - Sketch.wobble(i &+ 17) * 0.6, y: middle + height / 2)
                let line = Sketch.stroke(through: [top, bottom], seed: i, bend: 0.8)
                let done = Double(i) / Double(count) < progress
                context.stroke(
                    line, with: .color(done ? ink : Color.secondary.opacity(0.35)),
                    style: StrokeStyle(lineWidth: max(1.2, step * 0.5), lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A tick that draws itself when it appears.
struct SketchedCheck: View {
    @State private var drawn: CGFloat = 0

    struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height
            return Sketch.stroke(
                through: [
                    CGPoint(x: rect.minX + w * 0.12, y: rect.minY + h * 0.55),
                    CGPoint(x: rect.minX + w * 0.42, y: rect.minY + h * 0.84),
                    CGPoint(x: rect.minX + w * 0.9, y: rect.minY + h * 0.14),
                ],
                seed: 3, bend: w * 0.06)
        }
    }

    var body: some View {
        Tick()
            .trim(from: 0, to: drawn)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .onAppear { withAnimation(.easeOut(duration: 0.35)) { drawn = 1 } }
    }
}

/// A pencil circle: going round while `active`, a faint finished circle otherwise.
struct SketchedCircle: View {
    var active: Bool
    @State private var turn = false

    var body: some View {
        Canvas { context, size in
            let r = min(size.width, size.height) / 2 - 1.5
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let points = (0...24).map { k -> CGPoint in
                let a = Double(k) / 24 * 2 * .pi - .pi / 2
                let rr = r * (1 + Sketch.wobble(k % 24) * 0.05)
                return CGPoint(x: center.x + rr * cos(a), y: center.y + rr * sin(a))
            }
            let circle = Sketch.stroke(through: points, seed: 11, bend: 0.4)
            context.stroke(active ? circle.trimmedPath(from: 0, to: 0.72) : circle,
                           with: .color(active ? .accentColor : Color.secondary.opacity(0.45)),
                           style: StrokeStyle(lineWidth: active ? 2 : 1.3, lineCap: .round))
        }
        .rotationEffect(.degrees(active && turn ? 360 : 0))
        .animation(active ? .linear(duration: 1.1).repeatForever(autoreverses: false) : .default, value: turn)
        .onAppear { turn = true }
    }
}

/// A rounded rectangle traced by hand with a dashed pen, for a drop target.
struct SketchedOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 16
        var points: [CGPoint] = []
        func side(from a: CGPoint, to b: CGPoint) {
            let n = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 40))
            for k in 0..<n {
                let t = CGFloat(k) / CGFloat(n)
                points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        side(from: CGPoint(x: rect.minX + r, y: rect.minY), to: CGPoint(x: rect.maxX - r, y: rect.minY))
        side(from: CGPoint(x: rect.maxX, y: rect.minY + r), to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        side(from: CGPoint(x: rect.maxX - r, y: rect.maxY), to: CGPoint(x: rect.minX + r, y: rect.maxY))
        side(from: CGPoint(x: rect.minX, y: rect.maxY - r), to: CGPoint(x: rect.minX, y: rect.minY + r))
        points.append(CGPoint(x: rect.minX + r, y: rect.minY))
        return Sketch.stroke(through: points, seed: 29, bend: 3)
    }
}
