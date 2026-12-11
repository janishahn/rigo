import Foundation
import TranscribeKit

var args = Array(CommandLine.arguments.dropFirst())
var terms: [String] = []
if let flag = args.firstIndex(of: "--terms"), flag + 1 < args.count {
    terms = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[flag + 1])))
    args.removeSubrange(flag...flag + 1)
}
let cleanup = args.contains("--cleanup")
let smooth = args.contains("--smooth")
args.removeAll { ["--cleanup", "--smooth"].contains($0) }
guard args.count == 2, !args.contains("--terms") else {
    print("usage: transcribe <audio> <out.transcript> [--terms <terms.json>] [--cleanup] [--smooth]")
    exit(2)
}
OldName.moveFolder()
let audio = URL(fileURLWithPath: args[0])
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing a recording")
defer { ProcessInfo.processInfo.endActivity(activity) }
var transcript = try await Pipeline.transcribe(audio, terms: terms, cleanup: cleanup) { _ in }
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
