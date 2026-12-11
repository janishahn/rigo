@preconcurrency import AVFoundation
import SoundAnalysis

public enum Laughter {
    static let classes: Set<String> = ["laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"]
    static let threshold = 0.4

    public static func laughs(in audio: URL) throws -> [Transcript.Laugh] {
        let file = try AVAudioFile(forReading: audio)
        let analyzer = SNAudioStreamAnalyzer(format: file.processingFormat)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)!
        while true {
            try Task.checkCancellation()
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
