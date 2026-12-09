import Accelerate
import Foundation

/// mlx-audio's Cohere front end (`CohereAudioFrontend`, mlx-audio 0.6.10) on the CPU: the windows of a recording and
/// their log-mel features. Its waveform normalization only makes the samples float32 mono, which they already are.
public enum Frontend {
    public static let sampleRate = 16_000
    /// The encoder's fixed input: 35 s of 10 ms frames.
    public static let frames = 3500
    public static let bins = 128
    static let hop = 160
    static let fftSize = 512

    /// mlx-audio's cuts of a recording into windows: at most 35 s, each cut at the quietest 1600-sample stretch
    /// (lowest mean square) of the last 5 s, the first of equals. A recording shorter than one frame (160 samples) has
    /// none; a window after a cut has at least 3201 samples.
    public static func windows(_ samples: [Float]) -> [Range<Int>] {
        guard samples.count >= hop else { return [] }
        var windows: [Range<Int>] = []
        var position = 0
        samples.withUnsafeBufferPointer { samples in
            while position < samples.count {
                var end = min(position + 35 * sampleRate, samples.count)
                if end < samples.count {
                    var quietest = Float.infinity
                    var cut = end - 5 * sampleRate
                    for start in stride(from: end - 5 * sampleRate, to: end - 1600, by: 1600) {
                        var energy: Float = 0
                        vDSP_measqv(samples.baseAddress! + start, 1, &energy, 1600)
                        if energy < quietest {
                            quietest = energy
                            cut = start
                        }
                    }
                    end = cut
                }
                windows.append(position..<end)
                position = end
            }
        }
        return windows
    }

    /// One window's features: frame-major `frames` x `bins` log-mel, normalized per bin over the valid frames and zero
    /// from `frames` on, and the number of valid frames (one per 160 samples). A window holds at most 35 s.
    public static func features(_ samples: ArraySlice<Float>) -> (values: [Float], frames: Int) {
        let count = samples.count
        precondition(count <= frames * hop, "a window holds at most 35 s")
        let valid = count / hop
        var values = [Float](repeating: 0, count: frames * bins)
        guard valid > 0 else { return (values, 0) }

        var x = Array(samples)
        let noise = ditherNoise(count)
        for i in 0..<count { x[i] = x[i] + Float(1e-5) * noise[i] }
        for i in stride(from: count - 1, to: 0, by: -1) { x[i] = x[i] - Float(0.97) * x[i - 1] }

        // Power spectra of the frames centered every 160 samples (zero padding at the ends), 257 bins each.
        let fftBins = fftSize / 2 + 1
        var power = [Float](repeating: 0, count: valid * fftBins)
        guard let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD) else {
            fatalError("vDSP has no 512-point real DFT")
        }
        defer { vDSP_DFT_DestroySetup(setup) }
        var evens = [Float](repeating: 0, count: fftSize / 2), odds = evens
        var real = evens, imaginary = evens
        for frame in 0..<valid {
            let offset = frame * hop - fftSize / 2
            for j in 0..<fftSize / 2 {
                let even = offset + 2 * j, odd = even + 1
                evens[j] = even >= 0 && even < count ? x[even] * window[2 * j] : 0
                odds[j] = odd >= 0 && odd < count ? x[odd] * window[2 * j + 1] : 0
            }
            vDSP_DFT_Execute(setup, evens, odds, &real, &imaginary)
            // vDSP's real DFT gives twice the transform, the last bin's real part in the first imaginary one.
            let row = frame * fftBins
            power[row] = real[0] * real[0] / 4
            power[row + fftSize / 2] = imaginary[0] * imaginary[0] / 4
            for k in 1..<fftSize / 2 { power[row + k] = (real[k] * real[k] + imaginary[k] * imaginary[k]) / 4 }
        }

        for frame in 0..<valid {
            for bin in 0..<bins {
                var sum: Float = 0
                for (k, weight) in zip(filterStarts[bin]..., filterWeights[bin]) {
                    sum += weight * power[frame * fftBins + k]
                }
                values[frame * bins + bin] = sum + Float(pow(2.0, -24.0))
            }
        }
        var n = Int32(valid * bins)
        vvlogf(&values, values, &n)

        for bin in 0..<bins {
            var sum = 0.0
            for frame in 0..<valid { sum += Double(values[frame * bins + bin]) }
            let mean = sum / Double(valid)
            var squares = 0.0
            for frame in 0..<valid {
                let difference = Double(values[frame * bins + bin]) - mean
                squares += difference * difference
            }
            let deviation = valid > 1 ? (squares / Double(valid - 1)).squareRoot() : 0
            let scale = Float(1 / (deviation + 1e-5))
            for frame in 0..<valid { values[frame * bins + bin] = (values[frame * bins + bin] - Float(mean)) * scale }
        }
        return (values, valid)
    }

    /// A symmetric 400-sample Hann window in the middle of 512.
    static let window: [Float] = {
        let hann = (0..<400).map { Float(0.5 * (1 - cos(2 * Double.pi * Double($0) / 399))) }
        return [Float](repeating: 0, count: 56) + hann + [Float](repeating: 0, count: 56)
    }()

    /// The 128 triangular filters over the 257 FFT bins, Slaney mel scale and Slaney norm: each filter's first bin and
    /// its nonzero weights.
    static let (filterStarts, filterWeights): ([Int], [[Float]]) = {
        let spacing = 200.0 / 3, minLogMel = 1000 / spacing, logStep = log(6.4) / 27
        let maxMel = minLogMel + log(8000.0 / 1000) / logStep
        let points = (0..<bins + 2).map { i -> Double in
            let mel = maxMel * Double(i) / Double(bins + 1)
            return mel >= minLogMel ? 1000 * exp(logStep * (mel - minLogMel)) : spacing * mel
        }
        var starts: [Int] = [], weights: [[Float]] = []
        for m in 0..<bins {
            let norm = 2 / (points[m + 2] - points[m])
            let row = (0...fftSize / 2).map { k -> Float in
                let frequency = 8000 * Double(k) / Double(fftSize / 2)
                let down = (frequency - points[m]) / (points[m + 1] - points[m])
                let up = (points[m + 2] - frequency) / (points[m + 2] - points[m + 1])
                return Float(max(0, min(down, up)) * norm)
            }
            let first = row.firstIndex { $0 > 0 } ?? 0
            let last = row.lastIndex { $0 > 0 } ?? 0
            starts.append(first)
            weights.append(Array(row[first...last]))
        }
        return (starts, weights)
    }()

    /// mlx-audio's dither noise: `mx.random.normal((count,), key=mx.random.key(count))`, op for op as MLX computes it
    /// (threefry bits, a uniform in (-1, 1), erfinv times √2).
    static func ditherNoise(_ count: Int) -> [Float] {
        let key0 = UInt32(truncatingIfNeeded: UInt64(count) >> 32), key1 = UInt32(truncatingIfNeeded: count)
        let key2 = key0 ^ key1 ^ 0x1BD1_1BDA
        func mix(_ a: inout UInt32, _ b: inout UInt32, _ rotation: UInt32) {
            a = a &+ b
            b = (b << rotation) | (b >> (32 - rotation))
            b ^= a
        }
        func threefry(_ first: Int, _ second: Int) -> (UInt32, UInt32) {
            var a = UInt32(truncatingIfNeeded: first) &+ key0, b = UInt32(truncatingIfNeeded: second) &+ key1
            mix(&a, &b, 13); mix(&a, &b, 15); mix(&a, &b, 26); mix(&a, &b, 6)
            a = a &+ key1; b = b &+ key2 &+ 1
            mix(&a, &b, 17); mix(&a, &b, 29); mix(&a, &b, 16); mix(&a, &b, 24)
            a = a &+ key2; b = b &+ key0 &+ 2
            mix(&a, &b, 13); mix(&a, &b, 15); mix(&a, &b, 26); mix(&a, &b, 6)
            a = a &+ key0; b = b &+ key1 &+ 3
            mix(&a, &b, 17); mix(&a, &b, 29); mix(&a, &b, 16); mix(&a, &b, 24)
            a = a &+ key1; b = b &+ key2 &+ 4
            mix(&a, &b, 13); mix(&a, &b, 15); mix(&a, &b, 26); mix(&a, &b, 6)
            a = a &+ key2; b = b &+ key0 &+ 5
            return (a, b)
        }
        // MLX's layout of the bits: counter (j, j + half) fills both halves; an odd count's middle element comes from
        // counter (half, 0).
        var bits = [UInt32](repeating: 0, count: count)
        let half = count / 2, odd = count % 2
        for j in 0..<half { (bits[j], bits[j + half + odd]) = threefry(j, j + half + odd) }
        if odd == 1 { bits[half] = threefry(half, 0).0 }

        let low = Float(-1).nextUp
        let range = 1 - low
        let below = Float(1).nextDown
        let root2 = Float(2.0.squareRoot())
        return bits.map { bit in
            let uniform = range * min(Float(bit) / Float(UInt32.max), below) + low
            let t = log(Float(1).addingProduct(uniform, -uniform))
            var p: Float
            if abs(t) > 6.125 {
                p = 3.03697567e-10
                p = Float(2.93243101e-8).addingProduct(p, t)
                p = Float(1.22150334e-6).addingProduct(p, t)
                p = Float(2.84108955e-5).addingProduct(p, t)
                p = Float(3.93552968e-4).addingProduct(p, t)
                p = Float(3.02698812e-3).addingProduct(p, t)
                p = Float(4.83185798e-3).addingProduct(p, t)
                p = Float(-2.64646143e-1).addingProduct(p, t)
                p = Float(8.40016484e-1).addingProduct(p, t)
            } else {
                p = 5.43877832e-9
                p = Float(1.43285448e-7).addingProduct(p, t)
                p = Float(1.22774793e-6).addingProduct(p, t)
                p = Float(1.12963626e-7).addingProduct(p, t)
                p = Float(-5.61530760e-5).addingProduct(p, t)
                p = Float(-1.47697632e-4).addingProduct(p, t)
                p = Float(2.31468678e-3).addingProduct(p, t)
                p = Float(1.15392581e-2).addingProduct(p, t)
                p = Float(-2.32015476e-1).addingProduct(p, t)
                p = Float(8.86226892e-1).addingProduct(p, t)
            }
            return root2 * (uniform * p)
        }
    }
}
