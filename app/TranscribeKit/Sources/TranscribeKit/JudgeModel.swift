import Accelerate
import Foundation
import Synchronization

/// Parakeet Ultra's prediction network and joint in fp32 on the CPU, to score texts against encoder frames
/// exactly: log P(text | frames) summed over all TDT alignments.
struct JudgeModel: Sendable {
    static let hidden = 640
    static let encoderHidden = 1024
    static let blank = 8192
    static let outputs = 8198  // 8192 tokens, blank, 5 duration logits
    static let durations = [0, 1, 2, 3, 4]

    /// The tensors the judge needs, with their shapes, named as in Parakeet's MLX weights: 72 MB in fp32.
    static let tensors: [String: [Int]] = {
        let lstm = "decoder.prediction.dec_rnn.lstm."
        return [
            "decoder.prediction.embed.weight": [blank + 1, hidden],
            lstm + "0.Wx": [4 * hidden, hidden], lstm + "0.Wh": [4 * hidden, hidden], lstm + "0.bias": [4 * hidden],
            lstm + "1.Wx": [4 * hidden, hidden], lstm + "1.Wh": [4 * hidden, hidden], lstm + "1.bias": [4 * hidden],
            "joint.enc.weight": [hidden, encoderHidden], "joint.enc.bias": [hidden],
            "joint.pred.weight": [hidden, hidden], "joint.pred.bias": [hidden],
            "joint.joint_net.2.weight": [outputs, hidden], "joint.joint_net.2.bias": [outputs],
        ]
    }()

    let embed: [Float]  // 8193 x 640
    // Weights are stored transposed, [inputs x outputs], which Accelerate multiplies faster at these sizes.
    /// Layer 0's input and recurrent weights (640 x 2560) and bias; gates i, f, g, o. The g columns are doubled,
    /// so one sigmoid pass gives all gates: tanh(x) = 2 sigmoid(2x) - 1.
    let wx0: [Float], wh0: [Float], bias0: [Float]
    /// Layer 1's input weights stacked on its recurrent weights (1280 x 2560), for one product with
    /// [input | state], and its bias.
    let w1: [Float], bias1: [Float]
    let encW: [Float], encB: [Float]  // 1024 x 640
    let predW: [Float], predB: [Float]  // 640 x 640
    let outW: [Float], outB: [Float]  // 640 x 8198

    /// Reads the tensors from a safetensors file that has them in fp32, such as the one `JudgeFiles` writes.
    init(weights url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let file = try SafeTensors(data, url: url)
        try file.check(Self.tensors)
        func floats<R>(_ name: String, _ body: (UnsafeBufferPointer<Float>) -> R) -> R {
            data[file.range(of: name)].withUnsafeBytes { body($0.bindMemory(to: Float.self)) }
        }
        func tensor(_ name: String) -> [Float] { floats(name) { Array($0) } }
        // A [rows x columns] weight as [columns x rows], straight from the mapped file.
        func transposed(_ name: String, rows: Int) -> [Float] {
            floats(name) { w in
                [Float](unsafeUninitializedCapacity: w.count) { t, count in
                    vDSP_mtrans(w.baseAddress!, 1, t.baseAddress!, 1, vDSP_Length(w.count / rows), vDSP_Length(rows))
                    count = w.count
                }
            }
        }
        let H = Self.hidden, G = 4 * H, lstm = "decoder.prediction.dec_rnn.lstm."
        // Doubles gate g, the third quarter of each row of gates.
        func doubleG(_ w: inout [Float]) {
            for row in stride(from: 0, to: w.count, by: G) {
                for k in row + 2 * H..<row + 3 * H { w[k] *= 2 }
            }
        }
        embed = tensor("decoder.prediction.embed.weight")
        var wx0 = transposed(lstm + "0.Wx", rows: G), wh0 = transposed(lstm + "0.Wh", rows: G)
        var bias0 = tensor(lstm + "0.bias"), bias1 = tensor(lstm + "1.bias")
        var w1 = transposed(lstm + "1.Wx", rows: G)
        w1 += transposed(lstm + "1.Wh", rows: G)
        doubleG(&wx0)
        doubleG(&wh0)
        doubleG(&w1)
        doubleG(&bias0)
        doubleG(&bias1)
        (self.wx0, self.wh0, self.w1, self.bias0, self.bias1) = (wx0, wh0, w1, bias0, bias1)
        encW = transposed("joint.enc.weight", rows: H)
        encB = tensor("joint.enc.bias")
        predW = transposed("joint.pred.weight", rows: H)
        predB = tensor("joint.pred.bias")
        outW = transposed("joint.joint_net.2.weight", rows: Self.outputs)
        outB = tensor("joint.joint_net.2.bias")
    }

    /// C[m x n] = A[m x k] · B[k x n] (+ bias per column when given, or + C when accumulating).
    static func matmul(
        _ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ c: UnsafeMutablePointer<Float>,
        m: Int, n: Int, k: Int, bias: [Float]? = nil, accumulate: Bool = false
    ) {
        guard m > 0 else { return }
        if let bias {
            for row in 0..<m { (c + row * n).update(from: bias, count: n) }
        }
        cblas_sgemm(
            CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(m), Int32(n), Int32(k), 1, a, Int32(k), b,
            Int32(n), bias != nil || accumulate ? 1 : 0, c, Int32(n))
    }

    // MARK: Prediction network

    /// Prediction-network outputs of token sequences. Sequences that share a history share its states: they are
    /// nodes of a trie whose root is the output for the zero input before the first token.
    struct States {
        /// Per sequence, the node after each token count, from 0 tokens up to all.
        var path: [[Int]] = []
        /// Projected outputs [scored nodes x 640], and the row of each scored node.
        var projected: [Float] = []
        var row: [Int: Int] = [:]
    }

    /// Runs the network over each sequence and projects the outputs at token counts `from...` into the joint.
    func predict(_ sequences: [(tokens: [Int], from: Int)]) throws -> States {
        let H = Self.hidden, G = 4 * H
        var parent = [-1], token = [-1], depth = [0]
        var children: [Int: [Int: Int]] = [:]
        var states = States()
        var scored = Set<Int>()
        for s in sequences {
            var node = 0, path = [0]
            for t in s.tokens {
                if let child = children[node]?[t] {
                    node = child
                } else {
                    parent.append(node)
                    token.append(t)
                    depth.append(depth[node] + 1)
                    children[node, default: [:]][t] = parent.count - 1
                    node = parent.count - 1
                }
                path.append(node)
            }
            states.path.append(path)
            scored.formUnion(path[s.from...])
        }
        let inputGates = inputGates(Set(token))
        // Breadth first: all nodes of one depth are one batch; their parents are the batch before. Per layer, h and
        // c of the previous and the current level: row k + 1 for the node at position k of its level; row 0 is the
        // zero state before the root.
        let levels = Dictionary(grouping: parent.indices, by: { depth[$0] }).sorted { $0.key < $1.key }.map(\.value)
        let rows = levels.map(\.count).max()! + 1
        let state = UnsafeMutablePointer<Float>.allocate(capacity: 8 * rows * H)
        state.initialize(repeating: 0, count: 8 * rows * H)
        let gates = UnsafeMutablePointer<Float>.allocate(capacity: rows * G)
        let input = UnsafeMutablePointer<Float>.allocate(capacity: rows * 2 * H)
        defer {
            state.deallocate()
            gates.deallocate()
            input.deallocate()
        }
        var before = state, now = state + 4 * rows * H  // h0, c0, h1, c1 of each level
        func h(_ level: UnsafeMutablePointer<Float>, _ layer: Int) -> UnsafeMutablePointer<Float> {
            level + 2 * layer * rows * H
        }
        func c(_ level: UnsafeMutablePointer<Float>, _ layer: Int) -> UnsafeMutablePointer<Float> {
            level + (2 * layer + 1) * rows * H
        }
        var slot = [Int](repeating: 0, count: parent.count)
        var outputs: [Float] = []
        for level in levels {
            try Task.checkCancellation()
            let B = level.count
            let from = level.map { parent[$0] < 0 ? 0 : slot[parent[$0]] + 1 }  // the parent's row
            for (k, node) in level.enumerated() { slot[node] = k }
            for layer in 0..<2 {
                if layer == 0 {
                    // Input transform of the token + parent's h0 · Wh0ᵀ.
                    for (k, node) in level.enumerated() {
                        inputGates[token[node]]!.withUnsafeBufferPointer {
                            (gates + k * G).update(from: $0.baseAddress!, count: G)
                        }
                        (input + k * H).update(from: h(before, 0) + from[k] * H, count: H)
                    }
                    Self.matmul(input, wh0, gates, m: B, n: G, k: H, accumulate: true)
                } else {
                    // [new h0 | parent's h1] · [Wx1 | Wh1]ᵀ + bias.
                    for k in 0..<B {
                        (input + 2 * k * H).update(from: h(now, 0) + (k + 1) * H, count: H)
                        (input + 2 * k * H + H).update(from: h(before, 1) + from[k] * H, count: H)
                    }
                    Self.matmul(input, w1, gates, m: B, n: G, k: 2 * H, bias: bias1)
                }
                Self.sigmoid(gates, count: B * G)
                for k in 0..<B {
                    let g = gates + k * G, old = c(before, layer) + from[k] * H
                    let cell = c(now, layer) + (k + 1) * H, out = h(now, layer) + (k + 1) * H
                    for j in 0..<H { cell[j] = g[H + j] * old[j] + g[j] * (2 * g[2 * H + j] - 1) }
                    var n = Int32(H)
                    vvtanhf(out, cell, &n)
                    for j in 0..<H { out[j] *= g[3 * H + j] }
                }
            }
            for (k, node) in level.enumerated() where scored.contains(node) {
                states.row[node] = outputs.count / H
                outputs.append(contentsOf: UnsafeBufferPointer(start: h(now, 1) + (k + 1) * H, count: H))
            }
            swap(&before, &now)
        }
        states.projected = [Float](repeating: 0, count: outputs.count)
        Self.matmul(outputs, predW, &states.projected, m: outputs.count / H, n: H, k: H, bias: predB)
        return states
    }

    static func sigmoid(_ x: UnsafeMutablePointer<Float>, count: Int) {
        var n = Int32(count), one: Float = 1
        vDSP_vneg(x, 1, x, 1, vDSP_Length(count))
        vvexpf(x, x, &n)
        vDSP_vsadd(x, 1, &one, x, 1, vDSP_Length(count))
        vvrecf(x, x, &n)
    }

    /// Layer 0's input transform plus bias for each token, in one product: it depends only on the token. -1 is the
    /// zero input before the first token.
    private func inputGates(_ tokens: Set<Int>) -> [Int: [Float]] {
        let G = 4 * Self.hidden
        let words = tokens.subtracting([-1]).sorted()
        var x = [Float](repeating: 0, count: words.count * Self.hidden)
        for (k, t) in words.enumerated() {
            x.replaceSubrange(
                k * Self.hidden..<(k + 1) * Self.hidden, with: embed[t * Self.hidden..<(t + 1) * Self.hidden])
        }
        var out = [Float](repeating: 0, count: words.count * G)
        Self.matmul(x, wx0, &out, m: words.count, n: G, k: Self.hidden, bias: bias0)
        var gates = [-1: bias0]
        for (k, t) in words.enumerated() { gates[t] = Array(out[k * G..<(k + 1) * G]) }
        return gates
    }

    // MARK: Joint

    /// Log-probabilities of joint cells (frame x prediction state): blank and the 5 durations of each cell, and the
    /// label log-probabilities of the requested next tokens.
    struct Cells {
        var blank: [Float] = []
        var duration: [Float] = []  // 5 per cell
        var label: [Float] = []  // per request
    }

    /// The joint of each cell (encoder row + prediction row), token log-softmax over 8193 and duration
    /// log-softmax over 5 as NeMo's TDT loss, and for each request (cell, token) that token's log-probability.
    func joint(
        encoder: [Float], prediction: [Float], cells: [(encoder: Int, prediction: Int)],
        requests: [(cell: Int, token: Int)]
    ) throws -> Cells {
        let H = Self.hidden, V = Self.outputs, T = Self.blank + 1, batch = 1024, parts = 8
        var out = Cells(
            blank: [Float](repeating: 0, count: cells.count), duration: [Float](repeating: 0, count: 5 * cells.count),
            label: [Float](repeating: 0, count: requests.count))
        // The requests in the order of their cells, so each batch reads out a run of them.
        let byCell = requests.indices.sorted { requests[$0].cell < requests[$1].cell }
        var next = 0
        var hidden = [Float](repeating: 0, count: batch * H), logits = [Float](repeating: 0, count: batch * V)
        for start in Swift.stride(from: 0, to: cells.count, by: batch) {
            try Task.checkCancellation()
            let n = min(batch, cells.count - start)
            // hidden = relu(encoder row + prediction row), one row per cell.
            encoder.withUnsafeBufferPointer { e in
                prediction.withUnsafeBufferPointer { p in
                    hidden.withUnsafeMutableBufferPointer { h in
                        for r in 0..<n {
                            let (a, b) = cells[start + r]
                            vDSP_vadd(e.baseAddress! + a * H, 1, p.baseAddress! + b * H, 1, h.baseAddress! + r * H, 1,
                                      vDSP_Length(H))
                        }
                        var zero: Float = 0
                        vDSP_vthres(h.baseAddress!, 1, &zero, h.baseAddress!, 1, vDSP_Length(n * H))
                    }
                }
            }
            Self.matmul(hidden, outW, &logits, m: n, n: V, k: H, bias: outB)
            // The token log-softmax's normalizer of each row, which is most of the work, in parallel.
            let rows = logits
            let normalizers = Mutex([Float](repeating: 0, count: n))
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                let slice = part * n / parts..<(part + 1) * n / parts
                var scratch = [Float](repeating: 0, count: T)
                let values = rows.withUnsafeBufferPointer { x in
                    slice.map { Self.logSumExp(x.baseAddress! + $0 * V, count: T, scratch: &scratch) }
                }
                normalizers.withLock { $0.replaceSubrange(slice, with: values) }
            }
            let lse = normalizers.withLock { $0 }
            for r in 0..<n {
                let c = start + r, x = r * V
                out.blank[c] = logits[x + Self.blank] - lse[r]
                let durations = logits[x + T..<x + T + 5]
                let top = durations.max()!
                let sum = durations.reduce(0) { $0 + Foundation.exp($1 - top) }
                for d in 0..<5 { out.duration[c * 5 + d] = durations[x + T + d] - top - Foundation.log(sum) }
            }
            while next < byCell.count, requests[byCell[next]].cell < start + n {
                let q = byCell[next], r = requests[q].cell - start
                out.label[q] = logits[r * V + requests[q].token] - lse[r]
                next += 1
            }
        }
        return out
    }

    static func logSumExp(_ x: UnsafePointer<Float>, count: Int, scratch: inout [Float]) -> Float {
        var m: Float = 0
        vDSP_maxv(x, 1, &m, vDSP_Length(count))
        var neg = -m, n = Int32(count), sum: Float = 0
        vDSP_vsadd(x, 1, &neg, &scratch, 1, vDSP_Length(count))
        vvexpf(&scratch, scratch, &n)
        vDSP_sve(scratch, 1, &sum, vDSP_Length(count))
        return m + logf(sum)
    }

    // MARK: Forward

    /// log P(tokens | frames) summed over TDT alignments, as NeMo's TDT loss: a blank advances 1 or more
    /// frames, a token 0 or more, and the path ends with a blank that lands on the last frame.
    /// cell(t, u) indexes `cells`, label(t, u) the log-probability of token u+1 in state u.
    static func forward(T: Int, U: Int, cell: (Int, Int) -> Int, label: (Int, Int) -> Float, cells: Cells) -> Double {
        func blank(_ t: Int, _ u: Int) -> Double { Double(cells.blank[cell(t, u)]) }
        func duration(_ t: Int, _ u: Int, _ n: Int) -> Double { Double(cells.duration[cell(t, u) * 5 + n]) }
        func add(_ a: Double, _ b: Double) -> Double {
            if a == -.infinity { return b }
            if b == -.infinity { return a }
            return max(a, b) + log1p(exp(-abs(a - b)))
        }
        var alpha = [Double](repeating: -.infinity, count: (T + 1) * (U + 1))
        for t in 0..<T {
            if t == 0 { alpha[0] = 0 }
            for (n, d) in durations.enumerated() where d > 0 && t - d >= 0 {
                let s = t - d
                for u in 0...U {
                    alpha[t * (U + 1) + u] = add(
                        alpha[t * (U + 1) + u], alpha[s * (U + 1) + u] + blank(s, u) + duration(s, u, n))
                    if u > 0 {
                        alpha[t * (U + 1) + u] = add(
                            alpha[t * (U + 1) + u],
                            alpha[s * (U + 1) + u - 1] + Double(label(s, u - 1)) + duration(s, u - 1, n))
                    }
                }
            }
            // Tokens with duration 0 stay in frame t.
            for u in Swift.stride(from: 1, through: U, by: 1) {
                alpha[t * (U + 1) + u] = add(
                    alpha[t * (U + 1) + u],
                    alpha[t * (U + 1) + u - 1] + Double(label(t, u - 1)) + duration(t, u - 1, 0))
            }
        }
        var final = -Double.infinity
        for (n, d) in durations.enumerated() where d > 0 && T - d >= 0 {
            final = add(final, alpha[(T - d) * (U + 1) + U] + blank(T - d, U) + duration(T - d, U, n))
        }
        return final
    }
}
