import AVFoundation

public enum Levels {
    public static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let count = min(4000, max(1, Int(Double(file.length) / format.sampleRate / 0.05)))
        let slice = max(1, Int(file.length) / count)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(slice))!
        var levels: [Float] = []
        while levels.count < count, file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(slice)) } catch { break }
            var sum: Float = 0
            for c in 0..<Int(format.channelCount) {
                let channel = buffer.floatChannelData![c]
                for i in 0..<Int(buffer.frameLength) { sum += channel[i] * channel[i] }
            }
            levels.append((sum / Float(max(1, buffer.frameLength * format.channelCount))).squareRoot())
        }
        guard !levels.isEmpty else { return [] }
        let loud = levels.sorted()[min(levels.count - 1, levels.count * 98 / 100)]
        return levels.map { min(1, $0 / max(loud, 1e-6)) }
    }
}
