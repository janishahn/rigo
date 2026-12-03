import Foundation
import TranscribeKit

/// Transcribes a recording with the app's pipeline and writes the transcript document, which the app opens. Its
/// matches include the names it suggests; with `--terms`, a JSON array of dictionary terms, the judge's matches of
/// those too. With `--second-opinion`, as in the app, what Apple heard differently, each with the judge's margin. With
/// `--cohere`, as in the app with Cohere on, Cohere Transcribe's words where Apple heard most differently. With
/// `--cleanup`, as in the app with the cleanup on, the transcript cleaned up for reading, and with `--smooth` smoothed
/// with Gemma (`Smoother`), as in the app with the smoothing on. The benchmark runs it as the
/// systems `app`, `app+names`, `app+judge`, `app+second` and `app+cohere`.
var args = Array(CommandLine.arguments.dropFirst())
var terms: [String] = []
if let flag = args.firstIndex(of: "--terms"), flag + 1 < args.count {
    terms = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[flag + 1])))
    args.removeSubrange(flag...flag + 1)
}
let secondOpinion = args.contains("--second-opinion")
let cohere = args.contains("--cohere")
let cleanup = args.contains("--cleanup")
let smooth = args.contains("--smooth")
args.removeAll { ["--second-opinion", "--cohere", "--cleanup", "--smooth"].contains($0) }
guard args.count == 2, !args.contains("--terms") else {
    print("usage: transcribe <audio> <out.transcript> [--terms <terms.json>] [--second-opinion] [--cohere] [--cleanup] [--smooth]")
    exit(2)
}
// The models the app downloaded, in the folder of the app's earlier name until the app or this moves it.
OldName.moveFolder()
let audio = URL(fileURLWithPath: args[0])
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing a recording")
defer { ProcessInfo.processInfo.endActivity(activity) }
var transcript = try await Pipeline.transcribe(
    audio, terms: terms, cohere: cohere, secondOpinion: secondOpinion, cleanup: cleanup
) { _ in }
// A smoothing that fails leaves the transcript as cleaned up, written, and ends with why.
var smoothingFailure: (any Error)?
if smooth, transcript.language == .german {
    do { transcript.smoothing = try await Pipeline.smoothing(of: transcript) { _ in } } catch { smoothingFailure = error }
}
let encoder = JSONEncoder()
encoder.outputFormatting = .sortedKeys
try encoder.encode(transcript).write(to: URL(fileURLWithPath: args[1]))
if let smoothingFailure {
    FileHandle.standardError.write(Data("could not smooth: \(smoothingFailure.localizedDescription)\n".utf8))
    exit(1)
}
