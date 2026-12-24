import Foundation
import Metal
import MetalPerformanceShadersGraph
import DuvetCore

/// Runs the RE-USE network (NVIDIA NemotronLabs RE-USE, OpenMDW-1.1) on the
/// GPU, one window at a time, as a single submission.
///
/// - The convolutional encoder and the two decoders are MPSGraph graphs.
/// - The 30 bidirectional Mamba blocks in between keep the features in
///   token order (`[T'·F', channels]`). Every projection acts on each token
///   alone, so it is one half-precision matrix multiply over all tokens
///   (small MPSGraph graphs). Only the causal convolution and the selective
///   scan need sequence order: Metal kernels, compiled from source when the
///   engine starts, walk the tokens along time or frequency, forwards or
///   backwards, through strides. The scan state and the residual path stay
///   in single precision.
final class ReuseEngine: @unchecked Sendable {
    enum EngineError: LocalizedError {
        case noGPU
        case missingWeight(String)
        case kernel(String)

        var errorDescription: String? {
            switch self {
            case .noGPU: "This Mac has no usable GPU for the Deep style."
            case .missingWeight(let name): "The Deep model is incomplete (\(name))."
            case .kernel(let message): "The Deep model couldn't start: \(message)"
            }
        }
    }

    static let hidden = 64, inner = 256, state = 16, blocks = 30
    /// x_proj output: dt rank 4, then B and C (16 each).
    static let dbc = 4 + 2 * state
    /// The scan output and the projection sum before LayerNorm can outgrow
    /// half precision (the sum reaches ~1.4e5 on speech), so they're carried
    /// at 1/64 scale; LayerNorm, done in single precision, scales back.
    static let postScale: Float = 64

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let gdevice: MPSGraphDevice
    private let raw: [String: SafeTensors.Tensor]
    private let pipelines: [String: MTLComputePipelineState]
    private var stages: [String: StageWeights] = [:]
    private var shapes: [Int: Shape] = [:]
    private let lock = NSLock()

    init(weightsURL: URL) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw EngineError.noGPU }
        self.device = device
        self.queue = queue
        gdevice = MPSGraphDevice(mtlDevice: device)
        raw = try SafeTensors.parse(Data(contentsOf: weightsURL, options: .mappedIfSafe))
        do {
            let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
            var p: [String: MTLComputePipelineState] = [:]
            for name in ["conv_silu", "selective_scan", "layer_norm"] {
                guard let fn = library.makeFunction(name: name) else { throw EngineError.kernel("no \(name)") }
                p[name] = try device.makeComputePipelineState(function: fn)
            }
            pipelines = p
        } catch let error as EngineError {
            throw error
        } catch {
            throw EngineError.kernel(error.localizedDescription)
        }
        for b in 0..<Self.blocks {
            for axis in ["time", "freq"] {
                let prefix = "TSMamba.\(b).\(axis)_mamba."
                stages[prefix] = try stageWeights(prefix)
            }
        }
    }

    /// magnitude (log1p) and phase, `frames × bins`. Returns the same layout.
    func run(magnitude: [Float], phase: [Float], frames: Int, bins: Int) throws -> (magnitude: [Float], phase: [Float])
    {
        lock.lock()
        defer { lock.unlock() }
        let s = try shape(frames: frames, bins: bins)

        // Input [1, 2, T+2, F+2]: magnitude and phase, zero-padded at the end.
        let T = frames, F = bins, W = F + 2
        memset(s.input.contents(), 0, s.input.length)
        let input = s.input.contents().bindMemory(to: Float.self, capacity: 2 * (T + 2) * W)
        for t in 0..<T {
            for f in 0..<F {
                input[t * W + f] = magnitude[t * F + f]
                input[(T + 2) * W + t * W + f] = phase[t * F + f]
            }
        }

        let cb = MPSCommandBuffer(from: queue)

        encode(s.encoder, cb, inputs: [s.inputData], results: [s.xData[0], s.xhData[0]])

        var cur = 0
        for b in 0..<Self.blocks {
            for time in [true, false] {
                let prefix = "TSMamba.\(b).\(time ? "time" : "freq")_mamba."
                try encodeMamba(cb, s, stages[prefix]!, time: time, from: cur)
                cur = 1 - cur
            }
        }
        encode(s.decoder, cb, inputs: [s.xData[cur]], results: [s.ampData, s.phaData])
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw EngineError.kernel(error.localizedDescription) }
        return (read(s.amp), read(s.pha))
    }

    // MARK: Mamba blocks

    /// One MambaBlock's weights. Matrices are half precision, laid out
    /// [in, out] for the multiplies; per-channel values stay single precision.
    private struct StageWeights {
        let inProj: MPSGraphTensorData                // [64, 1024]: x_f z_f x_b z_b
        let xProj: MPSGraphTensorData                 // [2, 256, 36]
        let outProj: MPSGraphTensorData               // [2, 256, 64]
        let proj: MPSGraphTensorData                  // [2, 64, 64]: output_proj split by direction
        let conv: MTLBuffer, convBias: MTLBuffer      // [2][256][4], [2][256]
        let dtProj: MTLBuffer, dtBias: MTLBuffer      // [2][256][4], [2][256]
        let a: MTLBuffer, d: MTLBuffer                // [2][256][16] (A = −exp(A_log)), [2][256]
        let projBias: MTLBuffer, norm: MTLBuffer, normBias: MTLBuffer
    }

    private func values(_ name: String) throws -> [Float] {
        guard let t = raw[name] else { throw EngineError.missingWeight(name) }
        return t.values
    }

    private func gpu(_ values: [Float]) throws -> MTLBuffer {
        guard let b = device.makeBuffer(bytes: values, length: values.count * 4, options: .storageModeShared) else { throw EngineError.noGPU }
        return b
    }

    /// `values` as half precision, shaped `shape`.
    private func half(_ values: [Float], _ shape: [Int]) throws -> MPSGraphTensorData {
        let h = values.map { Float16($0) }
        guard let b = device.makeBuffer(bytes: h, length: h.count * 2, options: .storageModeShared) else { throw EngineError.noGPU }
        return MPSGraphTensorData(b, shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
    }

    /// Row-major `rows × cols` → `cols × rows`.
    private func transposed(_ v: [Float], rows: Int, cols: Int) -> [Float] {
        var out = [Float](repeating: 0, count: v.count)
        for r in 0..<rows { for c in 0..<cols { out[c * rows + r] = v[r * cols + c] } }
        return out
    }

    private func stageWeights(_ prefix: String) throws -> StageWeights {
        let H = Self.hidden, D = Self.inner, E = Self.dbc
        let dirs = [prefix + "forward_blocks.", prefix + "backward_blocks."]
        func both(_ name: String, _ transform: (Float) -> Float = { $0 }) throws -> MTLBuffer {
            try gpu((try values(dirs[0] + name) + values(dirs[1] + name)).map(transform))
        }
        // in_proj [512, 64] per direction → [64, 1024].
        let inF = try values(dirs[0] + "in_proj.weight"), inB = try values(dirs[1] + "in_proj.weight")
        let inProj = transposed(inF + inB, rows: 4 * D, cols: H)
        let xProj = try dirs.flatMap { transposed(try values($0 + "x_proj.weight"), rows: E, cols: D) }
        let outProj = try dirs.flatMap { transposed(try values($0 + "out_proj.weight"), rows: H, cols: D) }
        // output_proj [64, 128]: columns 0..<64 act on the forward half.
        let p = try values(prefix + "output_proj.weight")
        var proj = [Float](repeating: 0, count: 2 * H * H)
        for dir in 0..<2 { for o in 0..<H { for i in 0..<H { proj[(dir * H + i) * H + o] = p[o * 2 * H + dir * H + i] } } }
        return StageWeights(
            inProj: try half(inProj, [H, 4 * D]),
            xProj: try half(xProj, [2, D, E]),
            outProj: try half(outProj, [2, D, H]),
            proj: try half(proj, [2, H, H]),
            conv: try both("conv1d.weight"), convBias: try both("conv1d.bias"),
            dtProj: try both("dt_proj.weight"), dtBias: try both("dt_proj.bias"),
            a: try both("A_log") { -exp($0) }, d: try both("D"),
            projBias: try gpu(values(prefix + "output_proj.bias")),
            norm: try gpu(values(prefix + "norm.weight")), normBias: try gpu(values(prefix + "norm.bias")))
    }

    private struct Stage { var n: UInt32; var l: UInt32; var sn: UInt32; var sl: UInt32 }

    /// One MambaBlock (forward and backward Mamba, projection, LayerNorm) plus
    /// the TFMamba residual, along time or frequency. Reads features `from`,
    /// writes the other pair.
    private func encodeMamba(_ cb: MPSCommandBuffer, _ s: Shape, _ w: StageWeights, time: Bool, from cur: Int) throws {
        let (tq, fq) = (s.tq, s.fq)
        // Token index of position l in sequence n is n·sn + l·sl.
        var st = time ? Stage(n: UInt32(fq), l: UInt32(tq), sn: 1, sl: UInt32(fq))
                      : Stage(n: UInt32(tq), l: UInt32(fq), sn: UInt32(fq), sl: 1)
        let nl = s.tokens, D = Self.inner, H = Self.hidden

        encode(s.inProj, cb, inputs: [s.xhData[cur], w.inProj], results: [s.xzData])

        guard let e1 = cb.makeComputeCommandEncoder() else { throw EngineError.noGPU }
        e1.setComputePipelineState(pipelines["conv_silu"]!)
        e1.setBuffer(s.xz, offset: 0, index: 0)
        e1.setBuffer(w.conv, offset: 0, index: 1)
        e1.setBuffer(w.convBias, offset: 0, index: 2)
        e1.setBuffer(s.xa, offset: 0, index: 3)
        e1.setBytes(&st, length: MemoryLayout<Stage>.size, index: 4)
        dispatch(e1, "conv_silu", width: D, height: nl, depth: 2)
        e1.endEncoding()

        encode(s.xProj, cb, inputs: [s.xaData, w.xProj], results: [s.dbcData])

        guard let e2 = cb.makeComputeCommandEncoder() else { throw EngineError.noGPU }
        e2.setComputePipelineState(pipelines["selective_scan"]!)
        e2.setBuffer(s.xa, offset: 0, index: 0)
        e2.setBuffer(s.dbc, offset: 0, index: 1)
        e2.setBuffer(s.xz, offset: 0, index: 2)
        e2.setBuffer(w.dtProj, offset: 0, index: 3)
        e2.setBuffer(w.dtBias, offset: 0, index: 4)
        e2.setBuffer(w.a, offset: 0, index: 5)
        e2.setBuffer(w.d, offset: 0, index: 6)
        e2.setBuffer(s.y, offset: 0, index: 7)
        e2.setBytes(&st, length: MemoryLayout<Stage>.size, index: 8)
        var count = UInt32(nl)
        e2.setBytes(&count, length: 4, index: 9)
        dispatch(e2, "selective_scan", width: D, height: Int(st.n), depth: 2)
        e2.endEncoding()

        encode(s.post, cb, inputs: [s.yData, w.outProj, s.xhData[cur], w.proj], results: [s.oData])

        guard let e3 = cb.makeComputeCommandEncoder() else { throw EngineError.noGPU }
        e3.setComputePipelineState(pipelines["layer_norm"]!)
        e3.setBuffer(s.o, offset: 0, index: 0)
        e3.setBuffer(w.projBias, offset: 0, index: 1)
        e3.setBuffer(w.norm, offset: 0, index: 2)
        e3.setBuffer(w.normBias, offset: 0, index: 3)
        e3.setBuffer(s.x[cur], offset: 0, index: 4)
        e3.setBuffer(s.x[1 - cur], offset: 0, index: 5)
        e3.setBuffer(s.xh[1 - cur], offset: 0, index: 6)
        e3.dispatchThreadgroups(MTLSize(width: nl, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: H, height: 1, depth: 1))
        e3.endEncoding()
    }

    private func dispatch(_ e: MTLComputeCommandEncoder, _ name: String, width: Int, height: Int, depth: Int) {
        let p = pipelines[name]!
        let w = min(p.threadExecutionWidth, width)
        let h = max(1, min(p.maxTotalThreadsPerThreadgroup / w, 4))
        e.dispatchThreads(MTLSize(width: width, height: height, depth: depth), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;
    #define POST_SCALE \(postScale)f
    // n sequences of length l; position p of sequence n is token n·sn + p·sl.
    // Direction 1 (backward) walks each sequence from its end.
    struct Stage { uint n; uint l; uint sn; uint sl; };

    inline uint token_at(constant Stage& st, uint n, uint p, uint dir) {
        return n * st.sn + (dir ? st.l - 1 - p : p) * st.sl;
    }

    // Causal depthwise conv (kernel 4) + bias along the processing order, then
    // SiLU. xz: [NL][1024] (x_f, z_f, x_b, z_b); xa: [2][NL][256].
    kernel void conv_silu(device const half* xz [[buffer(0)]], device const float* w [[buffer(1)]],
                          device const float* b [[buffer(2)]], device half* xa [[buffer(3)]],
                          constant Stage& st [[buffer(4)]], uint3 gid [[thread_position_in_grid]]) {
        uint d = gid.x, i = gid.y, dir = gid.z;
        uint nl = st.n * st.l;
        if (d >= 256 || i >= nl) return;
        uint n = i / st.l, p = i % st.l;
        uint wd = dir * 256 + d;
        float acc = b[wd];
        for (uint k = 0; k < 4; k++) {
            int q = int(p) + int(k) - 3;
            if (q >= 0) acc += w[wd * 4 + k] * float(xz[token_at(st, n, uint(q), dir) * 1024 + dir * 512 + d]);
        }
        xa[(dir * nl + token_at(st, n, p, dir)) * 256 + d] = half(acc / (1.0f + exp(-acc)));
    }

    // One thread per (sequence, channel, direction): dt = softplus(dt_proj(r)),
    // h_t = exp(dt·A)·h_(t-1) + dt·B_t·x_t, y_t = (C_t·h_t + D·x_t)·silu(z_t).
    // dbc: [2][NL][36] (r4 B16 C16); y: [2][NL][256], at 1/POST_SCALE.
    kernel void selective_scan(device const half* xa [[buffer(0)]], device const half* dbc [[buffer(1)]],
                               device const half* xz [[buffer(2)]], device const float* dtw [[buffer(3)]],
                               device const float* dtb [[buffer(4)]], device const float* A [[buffer(5)]],
                               device const float* Dp [[buffer(6)]], device half* y [[buffer(7)]],
                               constant Stage& st [[buffer(8)]], constant uint& NL [[buffer(9)]],
                               uint3 gid [[thread_position_in_grid]]) {
        uint d = gid.x, n = gid.y, dir = gid.z;
        if (d >= 256 || n >= st.n) return;
        uint wd = dir * 256 + d;
        float a[16], h[16];
        for (uint s = 0; s < 16; s++) { a[s] = A[wd * 16 + s]; h[s] = 0.0f; }
        float4 dw = *((device const float4*)(dtw + wd * 4));
        float bias = dtb[wd], skip = Dp[wd];
        for (uint p = 0; p < st.l; p++) {
            uint tok = token_at(st, n, p, dir);
            device const half* r = dbc + (dir * NL + tok) * 36;
            float4 rv = float4(*((device const half4*)r));
            float v = bias + dot(rv, dw);
            float dtv = max(v, 0.0f) + log(1.0f + exp(-fabs(v)));
            uint xi = (dir * NL + tok) * 256 + d;
            float xv = float(xa[xi]);
            float dx = dtv * xv, acc = 0.0f;
            device const half4* b4 = (device const half4*)(r + 4);
            device const half4* c4 = (device const half4*)(r + 20);
            for (uint q = 0; q < 4; q++) {
                float4 bq = float4(b4[q]), cq = float4(c4[q]);
                for (uint k = 0; k < 4; k++) {
                    uint s = q * 4 + k;
                    h[s] = exp(dtv * a[s]) * h[s] + dx * bq[k];
                    acc += h[s] * cq[k];
                }
            }
            float zv = float(xz[tok * 1024 + dir * 512 + 256 + d]);
            y[xi] = half((acc + xv * skip) * (zv / (1.0f + exp(-zv))) * (1.0f / POST_SCALE));
        }
    }

    // LayerNorm(o + bias) + the TFMamba residual, in single precision, plus a
    // half copy for the next block's in_proj. One threadgroup of 64 per token.
    kernel void layer_norm(device const half* o [[buffer(0)]], device const float* bias [[buffer(1)]],
                           device const float* g [[buffer(2)]], device const float* beta [[buffer(3)]],
                           device const float* X [[buffer(4)]], device float* Xo [[buffer(5)]],
                           device half* Xh [[buffer(6)]],
                           uint c [[thread_position_in_threadgroup]], uint tok [[threadgroup_position_in_grid]]) {
        threadgroup float v[64];
        float val = float(o[tok * 64 + c]) * POST_SCALE + bias[c];
        v[c] = val;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        float mean = 0.0f;
        for (uint i = 0; i < 64; i++) mean += v[i];
        mean /= 64.0f;
        float var = 0.0f;
        for (uint i = 0; i < 64; i++) { float e = v[i] - mean; var += e * e; }
        var /= 64.0f;
        float r = (val - mean) * rsqrt(var + 1e-5f) * g[c] + beta[c] + X[tok * 64 + c];
        Xo[tok * 64 + c] = r;
        Xh[tok * 64 + c] = half(r);
    }
    """

    // MARK: Graphs

    private struct Compiled {
        let exe: MPSGraphExecutable
        let feeds: [MPSGraphTensor]
        let targets: [MPSGraphTensor]
    }

    private func compile(_ g: MPSGraph, feeds: [(MPSGraphTensor, [Int], MPSDataType)], targets: [MPSGraphTensor]) -> Compiled {
        var shaped: [MPSGraphTensor: MPSGraphShapedType] = [:]
        for (t, s, type) in feeds { shaped[t] = MPSGraphShapedType(shape: s.map { NSNumber(value: $0) }, dataType: type) }
        let exe = g.compile(with: gdevice, feeds: shaped, targetTensors: targets, targetOperations: nil, compilationDescriptor: nil)
        return Compiled(exe: exe, feeds: feeds.map(\.0), targets: targets)
    }

    private func encode(_ c: Compiled, _ cb: MPSCommandBuffer, inputs: [MPSGraphTensorData], results: [MPSGraphTensorData]) {
        // The executable orders its feeds and targets its own way.
        let ins = c.exe.feedTensors!.map { t in inputs[c.feeds.firstIndex(of: t)!] }
        let outs = c.exe.targetTensors!.map { t in results[c.targets.firstIndex(of: t)!] }
        c.exe.encode(to: cb, inputs: ins, results: outs, executionDescriptor: nil)
    }

    private func read(_ buffer: MTLBuffer) -> [Float] {
        let n = buffer.length / 4
        return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: Float.self, capacity: n), count: n))
    }

    /// Everything that depends on the window's size.
    private struct Shape {
        var tq = 0, fq = 0, tokens = 0
        var encoder: Compiled!, decoder: Compiled!, inProj: Compiled!, xProj: Compiled!, post: Compiled!
        var input: MTLBuffer!, inputData: MPSGraphTensorData!
        var x: [MTLBuffer] = [], xData: [MPSGraphTensorData] = []      // [NL, 64] float
        var xh: [MTLBuffer] = [], xhData: [MPSGraphTensorData] = []    // [NL, 64] half
        var xz: MTLBuffer!, xzData: MPSGraphTensorData!                // [NL, 1024] half
        var xa: MTLBuffer!, xaData: MPSGraphTensorData!                // [2, NL, 256] half
        var dbc: MTLBuffer!, dbcData: MPSGraphTensorData!              // [2, NL, 36] half
        var y: MTLBuffer!, yData: MPSGraphTensorData!                  // [2, NL, 256] half, at 1/postScale
        var o: MTLBuffer!, oData: MPSGraphTensorData!                  // [NL, 64] half, at 1/postScale
        var amp: MTLBuffer!, pha: MTLBuffer!, ampData: MPSGraphTensorData!, phaData: MPSGraphTensorData!
    }

    private func buffer(_ bytes: Int, shared: Bool = false) throws -> MTLBuffer {
        guard let b = device.makeBuffer(length: max(bytes, 4), options: shared ? .storageModeShared : .storageModePrivate) else { throw EngineError.noGPU }
        return b
    }

    private func tensor(_ shape: [Int], _ type: MPSDataType, shared: Bool = false) throws -> (MTLBuffer, MPSGraphTensorData) {
        let b = try buffer(shape.reduce(1, *) * (type == .float32 ? 4 : 2), shared: shared)
        return (b, MPSGraphTensorData(b, shape: shape.map { NSNumber(value: $0) }, dataType: type))
    }

    private func shape(frames T: Int, bins F: Int) throws -> Shape {
        if let s = shapes[T * 100_000 + F] { return s }
        var s = Shape()
        let tq = (T + 2 - 1) / 4 + 1, fq = (F + 2 - 3) / 2 + 1, nl = tq * fq
        let H = Self.hidden, D = Self.inner, E = Self.dbc
        (s.tq, s.fq, s.tokens) = (tq, fq, nl)

        let eg = MPSGraph()
        let ein = eg.placeholder(shape: [1, 2, n(T + 2), n(F + 2)], dataType: .float32, name: nil)
        var e = try convBlock(eg, ein, "dense_encoder.dense_conv_1.")
        e = try denseBlock(eg, e, "dense_encoder.dense_block.")
        e = try convBlock(eg, e, "dense_encoder.dense_conv_2.", stride: (4, 2))
        let eout = eg.transpose(eg.reshape(e, shape: [n(H), n(tq), n(fq)], name: nil), permutation: [1, 2, 0], name: nil)
        let eflat = eg.reshape(eout, shape: [n(nl), n(H)], name: nil)
        s.encoder = compile(eg, feeds: [(ein, [1, 2, T + 2, F + 2], .float32)],
                            targets: [eflat, eg.cast(eflat, to: .float16, name: "half")])

        let dg = MPSGraph()
        let din = dg.placeholder(shape: [n(nl), n(H)], dataType: .float32, name: nil)
        let dx = dg.reshape(dg.transpose(dg.reshape(din, shape: [n(tq), n(fq), n(H)], name: nil), permutation: [2, 0, 1], name: nil),
                            shape: [1, n(H), n(tq), n(fq)], name: nil)
        let mag = try decoder(dg, dx, "mask_decoder.", phase: false, T: T, F: F)
        let pha = try decoder(dg, dx, "phase_decoder.", phase: true, T: T, F: F)
        s.decoder = compile(dg, feeds: [(din, [nl, H], .float32)], targets: [mag, pha])

        // xz = x · in_proj
        let ig = MPSGraph()
        let ix = ig.placeholder(shape: [n(nl), n(H)], dataType: .float16, name: nil)
        let iw = ig.placeholder(shape: [n(H), n(4 * D)], dataType: .float16, name: nil)
        s.inProj = compile(ig, feeds: [(ix, [nl, H], .float16), (iw, [H, 4 * D], .float16)],
                           targets: [ig.matrixMultiplication(primary: ix, secondary: iw, name: nil)])
        // dbc = xa · x_proj, per direction
        let xg = MPSGraph()
        let xx = xg.placeholder(shape: [2, n(nl), n(D)], dataType: .float16, name: nil)
        let xw = xg.placeholder(shape: [2, n(D), n(E)], dataType: .float16, name: nil)
        s.xProj = compile(xg, feeds: [(xx, [2, nl, D], .float16), (xw, [2, D, E], .float16)],
                          targets: [xg.matrixMultiplication(primary: xx, secondary: xw, name: nil)])
        // o = Σ_dir (y_dir · out_proj_dir + x) · output_proj_dir
        let pg = MPSGraph()
        let py = pg.placeholder(shape: [2, n(nl), n(D)], dataType: .float16, name: nil)
        let pw = pg.placeholder(shape: [2, n(D), n(H)], dataType: .float16, name: nil)
        let px = pg.placeholder(shape: [n(nl), n(H)], dataType: .float16, name: nil)
        let pp = pg.placeholder(shape: [2, n(H), n(H)], dataType: .float16, name: nil)
        let branch = pg.addition(pg.matrixMultiplication(primary: py, secondary: pw, name: nil),
                                 pg.reshape(pg.multiplication(px, pg.constant(Double(1 / Self.postScale), dataType: .float16), name: nil),
                                            shape: [1, n(nl), n(H)], name: nil), name: nil)
        let both = pg.matrixMultiplication(primary: branch, secondary: pp, name: nil)
        let po = pg.reshape(pg.reductionSum(with: both, axis: 0, name: nil), shape: [n(nl), n(H)], name: nil)
        s.post = compile(pg, feeds: [(py, [2, nl, D], .float16), (pw, [2, D, H], .float16), (px, [nl, H], .float16), (pp, [2, H, H], .float16)],
                         targets: [po])

        (s.input, s.inputData) = try tensor([1, 2, T + 2, F + 2], .float32, shared: true)
        for _ in 0..<2 {
            let (b, d) = try tensor([nl, H], .float32, shared: true)
            s.x.append(b); s.xData.append(d)
            let (bh, dh) = try tensor([nl, H], .float16)
            s.xh.append(bh); s.xhData.append(dh)
        }
        (s.xz, s.xzData) = try tensor([nl, 4 * D], .float16)
        (s.xa, s.xaData) = try tensor([2, nl, D], .float16)
        (s.dbc, s.dbcData) = try tensor([2, nl, E], .float16)
        (s.y, s.yData) = try tensor([2, nl, D], .float16)
        (s.o, s.oData) = try tensor([nl, H], .float16)
        (s.amp, s.ampData) = try tensor([T, F], .float32, shared: true)
        (s.pha, s.phaData) = try tensor([T, F], .float32, shared: true)
        // Hundreds of MB each: keep the longest, which all but short sounds
        // use, and the latest.
        while shapes.count >= 2, let shortest = shapes.keys.min() { shapes[shortest] = nil }
        shapes[T * 100_000 + F] = s
        return s
    }

    private func n(_ v: Int) -> NSNumber { NSNumber(value: v) }

    private func constant(_ g: MPSGraph, _ name: String, shape: [Int]? = nil) throws -> MPSGraphTensor {
        guard let t = raw[name] else { throw EngineError.missingWeight(name) }
        let data = t.values.withUnsafeBufferPointer { Data(buffer: $0) }
        return g.constant(data, shape: (shape ?? t.shape).map { NSNumber(value: $0) }, dataType: .float32)
    }

    /// Conv2d + InstanceNorm2d(affine) + PReLU, NCHW. stride/pad are (height, width).
    private func convBlock(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String, stride: (Int, Int) = (1, 1),
                           dilation: Int = 1, pad: (Int, Int) = (0, 0)) throws -> MPSGraphTensor {
        var y = try conv(g, x, p + "0.", stride: stride, dilation: dilation, pad: pad)
        y = try instanceNorm(g, y, p + "1.")
        return try prelu(g, y, p + "2.")
    }

    private func conv(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String, stride: (Int, Int) = (1, 1), dilation: Int = 1,
                      pad: (Int, Int) = (0, 0)) throws -> MPSGraphTensor {
        guard let desc = MPSGraphConvolution2DOpDescriptor(
            strideInX: stride.1, strideInY: stride.0, dilationRateInX: 1, dilationRateInY: dilation, groups: 1,
            paddingLeft: pad.1, paddingRight: pad.1, paddingTop: pad.0, paddingBottom: pad.0,
            paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW) else { throw EngineError.kernel("conv") }
        guard let wt = raw[p + "weight"] else { throw EngineError.missingWeight(p + "weight") }
        let y = g.convolution2D(x, weights: try constant(g, p + "weight"), descriptor: desc, name: nil)
        return g.addition(y, try constant(g, p + "bias", shape: [1, wt.shape[0], 1, 1]), name: nil)
    }

    private func instanceNorm(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String) throws -> MPSGraphTensor {
        guard let c = raw[p + "weight"]?.shape[0] else { throw EngineError.missingWeight(p + "weight") }
        // Width, then height: MPSGraph's mean over both axes at once comes
        // out wrong for planes this big (5 s windows); rows are equal length,
        // so the two-step mean is the same.
        func planeMean(_ t: MPSGraphTensor) -> MPSGraphTensor {
            g.mean(of: g.mean(of: t, axes: [3], name: nil), axes: [2], name: nil)
        }
        let mean = planeMean(x)
        let centered = g.subtraction(x, mean, name: nil)
        let variance = planeMean(g.square(with: centered, name: nil))
        let inv = g.reciprocalSquareRoot(g.addition(variance, g.constant(1e-5, dataType: .float32), name: nil), name: nil)
        let w = try constant(g, p + "weight", shape: [1, c, 1, 1]), b = try constant(g, p + "bias", shape: [1, c, 1, 1])
        return g.addition(g.multiplication(g.multiplication(centered, inv, name: nil), w, name: nil), b, name: nil)
    }

    private func prelu(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String) throws -> MPSGraphTensor {
        guard let c = raw[p + "weight"]?.shape[0] else { throw EngineError.missingWeight(p + "weight") }
        let a = try constant(g, p + "weight", shape: [1, c, 1, 1])
        let zero = g.constant(0, dataType: .float32)
        return g.addition(g.maximum(x, zero, name: nil), g.multiplication(a, g.minimum(x, zero, name: nil), name: nil), name: nil)
    }

    private func denseBlock(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String) throws -> MPSGraphTensor {
        var skip = x, out = x
        for i in 0..<4 {
            let d = 1 << i
            out = try convBlock(g, skip, p + "dense_block.\(i).", dilation: d, pad: (d, 1))
            if i < 3 { skip = g.concatTensors([out, skip], dimension: 1, name: nil) }
        }
        return out
    }

    /// SPConvTranspose2d (pad width by 1, conv (1,3), shuffle the r
    /// sub-channels into the width) + InstanceNorm + PReLU. x: [1, C, H, W].
    private func upConv(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String, r: Int, h: Int, w: Int) throws -> MPSGraphTensor {
        let padded = g.padTensor(x, with: .zero, leftPadding: [0, 0, 0, 1], rightPadding: [0, 0, 0, 1], constantValue: 0, name: nil)
        let y = try conv(g, padded, p + "0.conv.")
        let c = Self.hidden
        let t = g.transpose(g.reshape(y, shape: [1, n(r), n(c), n(h), n(w)], name: nil), permutation: [0, 2, 3, 4, 1], name: nil)
        var out = g.reshape(t, shape: [1, n(c), n(h), n(w * r)], name: nil)
        out = try instanceNorm(g, out, p + "1.")
        return try prelu(g, out, p + "2.")
    }

    private func decoder(_ g: MPSGraph, _ x: MPSGraphTensor, _ p: String, phase: Bool, T: Int, F: Int) throws -> MPSGraphTensor {
        let tq = (T + 2 - 1) / 4 + 1, fq = (F + 2 - 3) / 2 + 1
        var y = try denseBlock(g, x, p + "dense_block.")
        y = try upConv(g, y, p + "up_conv1.", r: 2, h: tq, w: fq)                 // [1,64,T',2F']
        y = g.transpose(y, permutation: [0, 1, 3, 2], name: nil)                  // [1,64,2F',T']
        y = try upConv(g, y, p + "up_conv2.", r: 4, h: 2 * fq, w: tq)             // [1,64,2F',4T']
        y = g.transpose(y, permutation: [0, 1, 3, 2], name: nil)                  // [1,64,4T',2F']
        let out: MPSGraphTensor
        if phase {
            let re = try conv(g, y, p + "phase_conv_r."), im = try conv(g, y, p + "phase_conv_i.")
            out = g.atan2(withPrimaryTensor: im, secondaryTensor: re, name: nil)
        } else {
            out = try conv(g, y, p + "final_conv.")
        }
        let cut = g.sliceTensor(g.sliceTensor(out, dimension: 2, start: 0, length: T, name: nil), dimension: 3, start: 0, length: F, name: nil)
        return g.reshape(cut, shape: [n(T), n(F)], name: nil)
    }
}
