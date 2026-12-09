// Writes the benchmark's results for sets with CohereTranscribe2 alone, for its timing and to compare the app's words
// with. Run from `bench`.
//
//   cohere2-bench nano|2b MODEL SYSTEM SET [SET ...] [--batch N] [--sequential] [--bits 8|4] [--mode verbatim|clean]
//                 [--only ID ...] [--bench DIR] [--cache-mb N] [--no-placement-check]
//
// MODEL is the model's folder as `tools/cohere-coreml` writes it and the app downloads it. Writes
// BENCH/results/SET/SYSTEM/ID.json: words (text, start, end, conf), windows, wall_s (model load not counted), duration,
// and the stages' busy seconds.
import AVFoundation
import CohereTranscribe2
import Foundation
import MLX

struct Options {
    var model = "nano"
    var system = ""
    var sets: [String] = []
    var folder = URL(fileURLWithPath: "")
    var batch = 16
    var pipelined = true
    var bits: Int?
    var mode = Engine.Mode.verbatim
    var only: Set<String> = []
    var bench = URL(fileURLWithPath: ".")
    var cacheLimitMB = 1024
    var checkingPlacement = true
}

func parse() -> Options {
    var options = Options()
    var arguments = CommandLine.arguments.dropFirst()
    var positional: [String] = []
    while let argument = arguments.popFirst() {
        switch argument {
        case "--batch": options.batch = Int(arguments.popFirst() ?? "") ?? 16
        case "--sequential": options.pipelined = false
        case "--no-placement-check": options.checkingPlacement = false
        case "--bits": options.bits = Int(arguments.popFirst() ?? "")
        case "--mode": options.mode = Engine.Mode(rawValue: arguments.popFirst() ?? "") ?? .verbatim
        case "--bench": options.bench = URL(fileURLWithPath: arguments.popFirst() ?? "")
        case "--cache-mb": options.cacheLimitMB = Int(arguments.popFirst() ?? "") ?? 1024
        case "--only":
            while let id = arguments.first, !id.hasPrefix("--") {
                options.only.insert(id)
                arguments.removeFirst()
            }
        default: positional.append(argument)
        }
    }
    guard positional.count >= 4, ["nano", "2b"].contains(positional[0]) else {
        print("usage: cohere2-bench nano|2b MODEL SYSTEM SET [SET ...] [options]")
        exit(2)
    }
    options.model = positional[0]
    options.folder = URL(fileURLWithPath: positional[1])
    options.system = positional[2]
    options.sets = Array(positional[3...])
    return options
}

/// 16 kHz samples, channels averaged.
func readAudio(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    guard file.processingFormat.sampleRate == 16_000,
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
    else { throw CocoaError(.fileReadCorruptFile) }
    try file.read(into: buffer)
    let channels = Int(buffer.format.channelCount), count = Int(buffer.frameLength)
    guard let data = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
    if channels == 1 { return Array(UnsafeBufferPointer(start: data[0], count: count)) }
    return (0..<count).map { index in
        var sum: Float = 0
        for channel in 0..<channels { sum += data[channel][index] }
        return sum / Float(channels)
    }
}

struct Row: Decodable {
    let id: String
    let audio: String
    let duration: Double
    let lang: String
}

func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

func run() async throws {
    let options = parse()
    // The freed buffers MLX keeps for reuse; the app keeps 256 MB.
    Memory.cacheLimit = options.cacheLimitMB << 20
    let files =
        options.model == "nano"
        ? Engine.EncoderFiles.nano(in: options.folder) : .twoB(in: options.folder)
    var started = ContinuousClock.now
    let transcriber = try await Engine(
        encoder: files, checkpoint: options.folder, decoderBits: options.bits,
        checkingPlacement: options.checkingPlacement)
    print(String(format: "loaded in %.1f s", seconds(ContinuousClock.now - started)))
    var total = Engine.Timings(), totalWall = 0.0, totalAudio = 0.0
    for set in options.sets {
        let folder = options.bench.appendingPathComponent("data/sets/\(set)")
        let rows = try String(contentsOf: folder.appendingPathComponent("manifest.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { try JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        let out = options.bench.appendingPathComponent("results/\(set)/\(options.system)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for row in rows where options.only.isEmpty || options.only.contains(row.id) {
            let samples = try readAudio(folder.appendingPathComponent(row.audio))
            started = ContinuousClock.now
            let transcript = try await transcriber.transcribe(
                samples, language: row.lang == "auto" ? nil : row.lang, mode: options.mode, batchSize: options.batch,
                pipelined: options.pipelined)
            let wall = seconds(ContinuousClock.now - started)
            let mlxPeak = Memory.peakMemory >> 20
            let t = transcript.timings
            let json: [String: Any] = [
                "words": transcript.words.map {
                    [
                        "text": $0.text, "start": $0.start, "end": $0.end,
                        "conf": $0.confidence.map { Double($0) as Any } ?? NSNull(),
                    ]
                },
                "windows": transcript.windows.map { [$0.start, $0.end] },
                "window_tokens": transcript.windows.map(\.tokens),
                "wall_s": wall, "duration": row.duration, "mlx_peak_mb": mlxPeak,
                "timings": [
                    "frontend": t.frontend, "encoder": t.encoder, "encoder_wait": t.encoderWait, "decoder": t.decoder,
                    "alignment": t.alignment,
                ],
            ]
            try JSONSerialization.data(withJSONObject: json).write(to: out.appendingPathComponent("\(row.id).json"))
            total.frontend += t.frontend
            total.encoder += t.encoder
            total.encoderWait += t.encoderWait
            total.decoder += t.decoder
            total.alignment += t.alignment
            totalWall += wall
            totalAudio += row.duration
            print(
                String(
                    format: "%@/%@: %.0fx real time, MLX peak %d MB, %d windows "
                        + "(front end %.2f, encoder %.2f, wait %.2f, decoder %.2f, alignment %.2f s)",
                    set, row.id, row.duration / wall, mlxPeak, transcript.windows.count, t.frontend, t.encoder,
                    t.encoderWait,
                    t.decoder, t.alignment))
        }
    }
    let hour = 3600 / totalAudio
    print(
        String(
            format: "total: %.0fx real time; per audio hour %.1f s wall: "
                + "front end %.1f, encoder %.1f (wait %.1f), decoder %.1f, alignment %.1f",
            totalAudio / totalWall, totalWall * hour, total.frontend * hour, total.encoder * hour,
            total.encoderWait * hour,
            total.decoder * hour, total.alignment * hour))
}

try await run()
