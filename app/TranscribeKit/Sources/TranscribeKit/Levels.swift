import AVFoundation

/// The loudness of a recording, from 0 to 1, in slices of about 50 ms (fewer for long recordings), for drawing its
/// waveform. Linear loudness, not decibels, so words and pauses stand apart. Over all channels, as an interview recorded
/// with a microphone per person has each voice on its own channel.
public enum Levels {
    public static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let count = min(4000, max(1, Int(Double(file.length) / format.sampleRate / 0.05)))
        let slice = max(1, Int(file.length) / count)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(slice))!
        var levels: [Float] = []
        while levels.count < count, file.framePosition < file.length {
            // AVAudioFile's length is an estimate for AAC and MP3, so reading the last frames can fail.
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(slice)) } catch { break }
            var sum: Float = 0
            for c in 0..<Int(format.channelCount) {
                let channel = buffer.floatChannelData![c]
                for i in 0..<Int(buffer.frameLength) { sum += channel[i] * channel[i] }
            }
            levels.append((sum / Float(max(1, buffer.frameLength * format.channelCount))).squareRoot())
        }
        guard !levels.isEmpty else { return [] }
        // Scaled to the loud end of speech, so one shout does not flatten the rest.
        let loud = levels.sorted()[min(levels.count - 1, levels.count * 98 / 100)]
        return levels.map { min(1, $0 / max(loud, 1e-6)) }
    }
}
