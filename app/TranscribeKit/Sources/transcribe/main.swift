import Foundation
import TranscribeKit

/// Transcribes a recording with the app's pipeline and writes the transcript document, which the app opens. With
/// `--terms`, a JSON array of dictionary terms, the transcript has the judge's matches; with `--second-opinion`, as in
/// the app, Apple's words where Parakeet left German and what Apple heard differently; with `--arbitrate` as well, the
/// judge's margin for each difference. The benchmark runs it as the systems `app`, `app+judge`, `app+second` and
/// `app+arbitrate`.
var args = Array(CommandLine.arguments.dropFirst())
var terms: [String] = []
if let flag = args.firstIndex(of: "--terms"), flag + 1 < args.count {
    terms = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[flag + 1])))
    args.removeSubrange(flag...flag + 1)
}
let secondOpinion = args.contains("--second-opinion"), arbitrate = args.contains("--arbitrate")
args.removeAll { $0 == "--second-opinion" || $0 == "--arbitrate" }
guard args.count == 2, !args.contains("--terms") else {
    print("usage: transcribe <audio> <out.transcript> [--terms <terms.json>] [--second-opinion [--arbitrate]]")
    exit(2)
}
let audio = URL(fileURLWithPath: args[0])
let transcript = try await Pipeline.transcribe(
    audio, terms: terms, secondOpinion: secondOpinion, arbitrate: arbitrate) { _ in }
let encoder = JSONEncoder()
encoder.outputFormatting = .sortedKeys
try encoder.encode(transcript).write(to: URL(fileURLWithPath: args[1]))
