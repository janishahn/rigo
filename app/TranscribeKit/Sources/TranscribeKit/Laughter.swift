@preconcurrency import AVFoundation
import SoundAnalysis

/// Laughter in a recording, as Apple's sound classifier on the Mac hears it (SoundAnalysis, version 1). It hears that
/// someone laughs, not who, and neither does the speaker model, which leaves laughter out of the turns: the laughs
/// it finds have no speakers. On the interview test set, it finds 5 of the 6 laughs the transcripts note, and 3 more;
/// it takes about 2 s for 12 minutes on an M3.
public enum Laughter {
    /// The classifier's kinds of laughter.
    static let classes: Set<String> = ["laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"]
    /// The confidence from which a second of audio counts as laughter. Speech without laughter stays below 0.3; a
    /// threshold of 0.5 misses two of the noted laughs.
    static let threshold = 0.4

    /// The laughs in the recording: seconds that sound like laughter, those that overlap joined. Cancelling the
    /// calling task stops it within a piece of the recording.
    public static func laughs(in audio: URL) throws -> [Transcript.Laugh] {
        let file = try AVAudioFile(forReading: audio)
        let analyzer = SNAudioStreamAnalyzer(format: file.processingFormat)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        // One-second windows a half second apart: the default three seconds blur a short laugh into the speech
        // around it.
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)!
        while true {
            try Task.checkCancellation()
            // AVAudioFile's length is an estimate for AAC and MP3, so reading the last frames can fail.
            let position = file.framePosition
            do { try file.read(into: buffer) } catch { break }
            guard buffer.frameLength > 0 else { break }
            analyzer.analyze(buffer, atAudioFramePosition: position)
        }
        analyzer.completeAnalysis()
        return observer.laughs
    }

    final class Observer: NSObject, SNResultsObserving {
        var laughs: [Transcript.Laugh] = []

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult,
                result.classifications.contains(where: { classes.contains($0.identifier) && $0.confidence >= threshold })
            else { return }
            // Rounded to 10 ms, as the speakers' turns are.
            let start = (result.timeRange.start.seconds * 100).rounded() / 100
            let end = (result.timeRange.end.seconds * 100).rounded() / 100
            if let last = laughs.last, start <= last.end {
                laughs[laughs.count - 1].end = max(last.end, end)
            } else {
                laughs.append(Transcript.Laugh(start: start, end: end))
            }
        }
    }
}
