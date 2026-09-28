import Foundation
import TranscribeKit

/// Transcribes a recording with the app's pipeline and writes the transcript document, which the app opens. The
/// benchmark runs it as the system `app`.
let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: transcribe <audio> <out.transcript>")
    exit(2)
}
let transcript = try await Pipeline.transcribe(URL(fileURLWithPath: args[1])) { _ in }
let encoder = JSONEncoder()
encoder.outputFormatting = .sortedKeys
try encoder.encode(transcript).write(to: URL(fileURLWithPath: args[2]))
