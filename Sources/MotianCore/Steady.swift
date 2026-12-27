import AVFoundation
import Vision

/// Cómo se movió la cámara en un tramo, cuadro a cuadro.
public struct SteadyPath: Codable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var t: Ticks
        public var x: Float, y: Float, angle: Float     // acumulado: anchos, altos y radianes del original
    }
    public var size: CGSize
    public var steps: [Step]
    /// Corrección ya calculada para una intensidad (no se guarda).
    private var fixes: [SIMD3<Float>] = []
    private var zoom: Float = 1

    enum CodingKeys: CodingKey { case size, steps }

    init(size: CGSize, steps: [Step]) { self.size = size; self.steps = steps }

    /// Verdadero si la cámara ya se mueve de forma pareja: estabilizar solo recortaría la imagen.
    public var isAlreadySteady: Bool {
        guard steps.count > 3 else { return true }
        var sum: Float = 0
        for i in 2..<steps.count {
            let (a, b, c) = (steps[i - 2], steps[i - 1], steps[i])
            sum += abs(c.x - 2 * b.x + a.x) + abs(c.y - 2 * b.y + a.y) + abs(c.angle - 2 * b.angle + a.angle)
        }
        return sum / Float(steps.count) < 0.0012
    }

    /// Suaviza el recorrido y reserva un margen de zoom para tapar los bordes.
    func tuned(_ clip: TimelineClip) -> SteadyPath {
        guard steps.count > 2, clip.steadiness > 0 else { return self }
        let inside = steps.indices.filter { steps[$0].t >= clip.start - ticksPerSecond && steps[$0].t <= clip.start + clip.duration + ticksPerSecond }
        guard let lo = inside.first, let hi = inside.last, hi > lo else { return self }
        let used = Array(steps[lo...hi])
        let perSecond = Double(used.count) / max(Double(used.last!.t - used[0].t) / Double(ticksPerSecond), 0.01)
        let raw = used.map { SIMD3($0.x, $0.y, $0.angle) }
        func fixes(_ sigma: Float) -> [SIMD3<Float>] {
            let reach = max(1, Int(sigma * 2.5)), weights = (0...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
            return raw.indices.map { i in
                // Ventana simétrica que se encoge en los extremos: así un movimiento parejo no se desvía.
                let r = min(reach, i, raw.count - 1 - i)
                var sum = raw[i] * weights[0], total = weights[0]
                if r > 0 { for k in 1...r { sum += (raw[i - k] + raw[i + k]) * weights[k]; total += 2 * weights[k] } }
                return sum / total - raw[i]
            }
        }
        let ratio = Float(max(size.width / size.height, size.height / size.width))
        func need(_ f: SIMD3<Float>) -> Float { 2 * max(abs(f.x), abs(f.y)) + abs(sin(f.z)) * ratio }
        let limit = Float(0.05 + 0.2 * clip.steadiness)
        // Si la cámara se desplaza mucho se suaviza menos: topar con el borde dejaría pasar el temblor.
        var sigma = Float(max(perSecond * (0.1 + 1.1 * clip.steadiness), 1)), fix = fixes(sigma)
        while (fix.map(need).max() ?? 0) > limit, sigma > 1.5 {
            sigma *= 0.75
            fix = fixes(sigma)
        }
        let margin = min(fix.map(need).max() ?? 0, limit)
        for i in fix.indices { let n = need(fix[i]); if n > margin { fix[i] *= margin / n } }
        var result = self
        result.steps = used
        result.fixes = fix
        result.zoom = 1 + margin * 1.12 + 0.005
        return result
    }

    /// En pixeles del original: de la imagen estable a la real.
    func correction(at t: Ticks, between: Bool) -> CGAffineTransform {
        guard !fixes.isEmpty else { return .identity }
        var lo = 0, hi = steps.count - 1
        let t = between ? t : t + 40      // tolerancia de redondeo
        while lo < hi { let m = (lo + hi + 1) / 2; if steps[m].t <= t { lo = m } else { hi = m - 1 } }
        var f = fixes[lo]
        if between, lo + 1 < steps.count, steps[lo + 1].t > steps[lo].t {
            let k = min(max(Float(t - steps[lo].t) / Float(steps[lo + 1].t - steps[lo].t), 0), 1)
            f += (fixes[lo + 1] - f) * k
        }
        let c = CGPoint(x: size.width / 2, y: size.height / 2), s = 1 / CGFloat(zoom)
        return CGAffineTransform(translationX: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(rotationAngle: -CGFloat(f.z)))
            .concatenating(CGAffineTransform(translationX: c.x - CGFloat(f.x) * size.width, y: c.y - CGFloat(f.y) * size.height))
    }

    // MARK: Análisis

    public static func analyze(_ span: Span, media: Media, progress: @escaping @Sendable (Double) -> Void) async throws -> SteadyPath {
        let file = cacheFile("estable", span, media, "json")
        if let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(SteadyPath.self, from: data) { return known }
        let size = try await media.video.load(.naturalSize)
        let k = min(1, 640 / max(size.width, size.height))
        let w = Int(size.width * k / 2) * 2, h = Int(size.height * k / 2) * 2
        let reader = try AVAssetReader(asset: media.asset)
        reader.timeRange = CMTimeRange(start: media.videoStart + CMTime(ticks: span.start), duration: CMTime(ticks: span.duration))
        let output = AVAssetReaderTrackOutput(track: media.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let steps = try await onOwnThread { stop in
        guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the video") }
        var steps: [Step] = [], last: CVPixelBuffer?
        while let sample = output.copyNextSampleBuffer() {
            try stop.check()
            guard let image = sample.imageBuffer else { continue }
            let t = (sample.presentationTimeStamp - media.videoStart).ticks
            var step = steps.last ?? Step(t: t, x: 0, y: 0, angle: 0)
            step.t = t
            if let last, let move = autoreleasepool(invoking: { Self.move(from: last, to: image) }) {
                step.x += move.x
                step.y += move.y
                step.angle += move.z
            }
            steps.append(step)
            last = image
            progress(min(1, Double(t - span.start) / Double(max(span.duration, 1))))
        }
        if reader.status == .failed { throw reader.error ?? MotianError.message("Couldn't read the video") }
        return steps
        }
        guard steps.count > 2 else { throw MotianError.message("This clip is too short to stabilize") }
        let path = SteadyPath(size: size, steps: steps)
        try? JSONEncoder().encode(path).write(to: file, options: .atomic)
        return path
    }

    /// Cuánto se desplazó el contenido entre dos cuadros (y hacia abajo), y cuánto giró.
    static func move(from a: CVPixelBuffer, to b: CVPixelBuffer) -> SIMD3<Float>? {
        let request = VNHomographicImageRegistrationRequest(targetedCVPixelBuffer: a, options: [:])
        guard (try? VNImageRequestHandler(cvPixelBuffer: b, options: [:]).perform([request])) != nil,
              let m = request.results?.first?.warpTransform else { return nil }
        let w = Float(CVPixelBufferGetWidth(b)), h = Float(CVPixelBufferGetHeight(b))
        func apply(_ x: Float, _ y: Float) -> SIMD2<Float> { let p = m * SIMD3(x, y, 1); return SIMD2(p.x, p.y) / p.z }
        let c = apply(w / 2, h / 2), right = apply(w * 0.75, h / 2) - c
        let shift = c - SIMD2(w / 2, h / 2), angle = atan2(right.y, right.x)
        // Un salto así es un cambio de escena o un error, no un temblor.
        guard abs(shift.x) < w * 0.15, abs(shift.y) < h * 0.15, abs(angle) < 0.2 else { return nil }
        return SIMD3(shift.x / w, -shift.y / h, -angle)
    }
}
