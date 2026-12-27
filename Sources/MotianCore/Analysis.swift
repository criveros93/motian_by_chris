import Accelerate
import AVFoundation
import Vision

/// Lo que se sabe de un video, medido cada medio segundo aproximadamente. Todo se calcula en el Mac.
public struct Analysis: Sendable {
    public struct Sample: Equatable, Sendable {
        public var time: Ticks              // en el original
        public var dark: Float = 0          // percentiles de luminosidad en pantalla, 0...1
        public var middle: Float = 0.4
        public var bright: Float = 1
        public var red: Float = 0.4, green: Float = 0.4, blue: Float = 0.4
        public var color: Float = 0.2       // saturación media
        public var sharpness: Float = 1
        public var motion: Float = 0        // diferencia con la muestra anterior
        public var subject: CGRect?         // 0...1, origen arriba a la izquierda
        public var isLiving = false         // cara, persona o animal

        public init(time: Ticks) { self.time = time }
    }

    public var samples: [Sample]
    public init(samples: [Sample]) { self.samples = samples }

    public func samples(from start: Ticks, length: Ticks) -> [Sample] {
        let inside = samples.filter { $0.time >= start && $0.time < start + length }
        if !inside.isEmpty { return inside }
        return samples.min { abs($0.time - start) < abs($1.time - start) }.map { [$0] } ?? []
    }

    public static func run(_ media: Media, progress: @escaping @Sendable (Double) -> Void) async throws -> Analysis {
        var project = Project()
        let ref = media.reference()
        project.media = [ref]
        guard project.insert(mediaID: ref.id, sourceFPS: media.fps) != nil else { return Analysis(samples: []) }
        let render = try Render(project: project, library: Library(media: [ref.id: media]))
        let gen = AVAssetImageGenerator(asset: render.composition)
        gen.videoComposition = render.video
        gen.maximumSize = CGSize(width: 512, height: 512)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let step = max(ticksPerSecond / 2, project.duration / 240)
        let count = max(1, Int(project.duration / step))
        let times = (0..<count).map { CMTime(ticks: Ticks($0) * step + min(step, project.duration) / 2) }
        var samples: [Sample] = [], last: [Float]?
        for await result in gen.images(for: times) {
            try Task.checkCancellation()
            guard case .success(let requested, let image, _) = result else { continue }
            var sample = Sample(time: requested.ticks)
            let gray = measure(image, into: &sample)
            if let last, last.count == gray.count, !gray.isEmpty {
                var d = [Float](repeating: 0, count: gray.count)
                vDSP.subtract(gray, last, result: &d)
                sample.motion = vDSP.meanMagnitude(d)
            }
            last = gray
            findSubject(image, into: &sample)
            samples.append(sample)
            progress(Double(samples.count) / Double(count))
        }
        guard !samples.isEmpty else { throw MotianError.message("Couldn't analyze “\(media.url.lastPathComponent)”") }
        return Analysis(samples: samples)
    }

    private static func measure(_ image: CGImage, into sample: inout Sample) -> [Float] {
        let w = 256, h = max(1, 256 * image.height / image.width)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.itur_709)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        var gray = [Float](repeating: 0, count: w * h), bins = [Int](repeating: 0, count: 256)
        var r: Float = 0, g: Float = 0, b: Float = 0, n: Float = 0, chroma: Float = 0
        pixels.withUnsafeBufferPointer { p in
            for i in 0..<(w * h) {
                let pr = Float(p[i * 4]) / 255, pg = Float(p[i * 4 + 1]) / 255, pb = Float(p[i * 4 + 2]) / 255
                let l = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
                gray[i] = l
                bins[Int(l * 255)] += 1
                chroma += max(pr, pg, pb) - min(pr, pg, pb)
                if l > 0.1 && l < 0.9 { r += pr; g += pg; b += pb; n += 1 }
            }
        }
        func percentile(_ q: Float) -> Float {
            var left = Int(q * Float(w * h))
            for (i, c) in bins.enumerated() { left -= c; if left <= 0 { return Float(i) / 255 } }
            return 1
        }
        sample.dark = percentile(0.03)
        sample.middle = percentile(0.5)
        sample.bright = percentile(0.97)
        if n > 0 { (sample.red, sample.green, sample.blue) = (r / n, g / n, b / n) }
        sample.color = chroma / Float(w * h)
        var edges: Float = 0
        if w > 2 && h > 2 {
            gray.withUnsafeBufferPointer { p in
                for y in 1..<(h - 1) {
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        edges += abs(4 * p[i] - p[i - 1] - p[i + 1] - p[i - w] - p[i + w])
                    }
                }
            }
        }
        sample.sharpness = edges / Float(w * h)
        return gray
    }

    private static func findSubject(_ image: CGImage, into sample: inout Sample) {
        let faces = VNDetectFaceRectanglesRequest(), people = VNDetectHumanRectanglesRequest()
        let animals = VNRecognizeAnimalsRequest(), salient = VNGenerateAttentionBasedSaliencyImageRequest()
        people.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image)
        for request in [faces, people, animals, salient] as [VNRequest] { try? handler.perform([request]) }
        func biggest(_ found: [VNDetectedObjectObservation]?) -> CGRect? {
            found?.filter { $0.confidence > 0.4 }.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
        }
        let living = biggest(faces.results) ?? biggest(animals.results) ?? biggest(people.results)
        let box = living ?? (salient.results?.first as? VNSaliencyImageObservation)?.salientObjects?.first?.boundingBox
        sample.isLiving = living != nil
        sample.subject = box.map { CGRect(x: $0.minX, y: 1 - $0.maxY, width: $0.width, height: $0.height) }
    }

    // MARK: Mejora automática

    /// Corrección suave: acerca la imagen a una exposición y contraste normales sin borrar su ambiente.
    public func enhancement(from start: Ticks, length: Ticks) -> (exposure: Float, temperature: Float, contrast: Float, saturation: Float) {
        let s = samples(from: start, length: length)
        guard !s.isEmpty else { return (0, 0, 0, 0) }
        func median(_ path: KeyPath<Sample, Float>) -> Float { let v = s.map { $0[keyPath: path] }.sorted(); return v[v.count / 2] }
        let middle = max(median(\.middle), 0.02), bright = median(\.bright), dark = median(\.dark)
        var exposure = min(max(log2(0.43 / middle) * 2.2 * 0.45, -1), 1.2)
        if exposure > 0 && bright > 0.85 { exposure *= max(0.25, (1.05 - bright) / 0.2) }     // no quemar el cielo
        let contrast = min(max(log2(0.78 / max(bright - dark, 0.1)) * 0.5, -0.12), 0.35)
        // Solo una parte de la dominante: un atardecer debe seguir siendo cálido.
        let cast = log2(max(median(\.blue), 0.02) / max(median(\.red), 0.02))
        let temperature = min(max(cast * 2.2 / 0.7 * 0.2, -0.18), 0.18)
        let saturation = min(max((0.2 - median(\.color)) * 1.2, 0), 0.2)
        func neat(_ v: Float) -> Float { abs(v) < 0.03 ? 0 : (v * 100).rounded() / 100 }
        return (neat(exposure), neat(temperature), neat(contrast), neat(saturation))
    }

    // MARK: Seguimiento

    /// Recorrido suave del sujeto, para encuadrar sin saltos.
    public func focusPath() -> [FocusPoint] {
        var points: [(t: Ticks, x: Double, y: Double)] = []
        for s in samples {
            if let b = s.subject {
                points.append((s.time, b.midX, b.midY))
            } else if let last = points.last {
                points.append((s.time, last.x, last.y))
            }
        }
        guard let first = points.first else { return [] }
        // Ida y vuelta: suaviza sin retrasarse respecto al sujeto.
        for range in [Array(points.indices), points.indices.reversed()] {
            var (x, y) = range.first == 0 ? (first.x, first.y) : (points.last!.x, points.last!.y)
            for i in range {
                x += (points[i].x - x) * 0.45
                y += (points[i].y - y) * 0.45
                points[i].x = x
                points[i].y = y
            }
        }
        return points.map { FocusPoint(t: $0.t, x: ($0.x * 1000).rounded() / 1000, y: ($0.y * 1000).rounded() / 1000) }
    }
}

/// Centro de interés en un instante del original.
public struct FocusPoint: Codable, Equatable, Sendable {
    public var t: Ticks
    public var x: Double, y: Double

    static func at(_ t: Ticks, in path: [FocusPoint]) -> CGPoint {
        guard let first = path.first, let last = path.last else { return CGPoint(x: 0.5, y: 0.5) }
        if t <= first.t { return CGPoint(x: first.x, y: first.y) }
        if t >= last.t { return CGPoint(x: last.x, y: last.y) }
        let i = path.firstIndex { $0.t > t }!, a = path[i - 1], b = path[i]
        var k = Double(t - a.t) / Double(b.t - a.t)
        k = k * k * (3 - 2 * k)
        return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
    }
}

/// Lee audio como números, a la frecuencia pedida y en mono.
func readMono(_ asset: AVAsset, _ track: AVAssetTrack, rate: Int) throws -> [Float] {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the audio") }
    var result: [Float] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let data = try sample.dataBuffer?.dataBytes() else { continue }
        data.withUnsafeBytes { result.append(contentsOf: $0.bindMemory(to: Float.self)) }
    }
    if reader.status == .failed { throw reader.error ?? MotianError.message("The audio is damaged") }
    return result
}

public enum Beats {
    static let rate = 11_025, hop = 128, window = 512

    public static func find(_ song: Song) async throws -> Rhythm {
        // Se abre de nuevo: al releer un mismo AVAsset, un MP3 sale algo distinto cada vez y movía algunos pulsos.
        let asset = AVURLAsset(url: song.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return Rhythm() }
        return try await Task.detached(priority: .userInitiated) { analyze(try readMono(asset, track, rate: rate)) }.value
    }

    /// Pulsos regulares; vacío si no hay un ritmo claro.
    static func detect(_ audio: [Float]) -> [Ticks] {
        let r = analyze(audio)
        return r.isSteady ? r.beats : []
    }

    static func analyze(_ audio: [Float]) -> Rhythm {
        let fps = Double(rate) / Double(hop)
        let count = (audio.count - window) / hop
        guard count > Int(fps * 4), let dft = try? vDSP.DiscreteFourierTransform(
            count: window, direction: .forward, transformType: .complexComplex, ofType: Float.self) else { return Rhythm() }
        // 1. Fuerza de los ataques: cuánto crece cada frecuencia respecto al instante anterior.
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: window, isHalfWindow: false)
        let zeros = [Float](repeating: 0, count: window)
        var last = [Float](repeating: 0, count: window / 2), onset = [Float](repeating: 0, count: count), bass = onset
        for i in 0..<count {
            let frame = vDSP.multiply(audio[(i * hop)..<(i * hop + window)], hann)
            let f = dft.transform(real: frame, imaginary: zeros)
            var flux: Float = 0
            for k in 1..<(window / 2) {
                let m = log1p(20 * hypot(f.real[k], f.imaginary[k]))
                if i > 0 { flux += max(0, m - last[k]) }
                if i > 0, k < 8 { bass[i] += max(0, m - last[k]) }      // bombo y bajo: marcan el compás
                last[k] = m
            }
            onset[i] = flux
        }
        let radius = Int(fps / 2)
        var sum: [Float] = [0]
        for v in onset { sum.append(sum.last! + v) }
        onset = onset.indices.map { i in
            let a = max(0, i - radius), b = min(count, i + radius + 1)
            return max(0, onset[i] - (sum[b] - sum[a]) / Float(b - a))
        }
        // Sumas en orden fijo y valores redondeados: así un empate no se decide por el último decimal.
        let deviation = (onset.reduce(0) { $0 + $1 * $1 } / Float(count)).squareRoot()
        guard deviation > 0.5 else { return Rhythm() }        // silencio o sonido continuo
        onset = onset.map { ($0 / deviation * 1024).rounded() / 1024 }
        bass = bass.map { ($0 * 256).rounded() / 256 }
        /// Resume los golpes elegidos: su fuerza y cuánto suena la música desde cada uno.
        func rhythm(_ hits: [Int], steady: Bool) -> Rhythm {
            let strength = hits.map { i in
                let near = max(0, i - 2)..<min(count, i + 3)
                return onset[near].max()! + 2 * bass[near].max()!
            }
            let level = hits.indices.map { n -> Float in
                let a = hits[n] * hop, b = n + 1 < hits.count ? hits[n + 1] * hop : min(audio.count, a + rate / 2)
                return b > a ? vDSP.rootMeanSquare(audio[a..<b]) : 0
            }
            // El ataque se nota cuando entra a la ventana: se compensa.
            let ticksPerSample = Double(ticksPerSecond) / Double(rate)
            let times = hits.map { Ticks(Double($0 * hop + window * 3 / 4) * ticksPerSample) }
            return Rhythm(beats: times, strength: strength, level: level, isSteady: steady)
        }
        /// Sin pulso regular: los golpes que más sobresalen, a un tercio de segundo o más entre sí.
        func accents() -> Rhythm {
            let gap = Int(fps / 3)
            let hits = (0..<count).filter { i in
                onset[i] > 2 && onset[i] == onset[max(0, i - gap)..<min(count, i + gap + 1)].max()!
            }
            return rhythm(hits, steady: false)
        }
        // 2. Tempo: la separación en que los ataques más se repiten, prefiriendo cerca de 120 por minuto.
        let lags = Int(fps * 60 / 190)...Int(fps * 60 / 65)
        func similarity(_ lag: Int) -> Float {
            onset.withUnsafeBufferPointer { o in
                var sum: Float = 0
                for i in 0..<(count - lag) { sum += o[i] * o[i + lag] }
                return sum / Float(count - lag)
            }
        }
        let scores = lags.map { lag -> Float in
            let octaves = log2(Double(lag) / (fps * 0.5))
            return similarity(lag) * Float(exp(-0.5 * pow(octaves / 0.9, 2)))
        }
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        // Con decimales (vértice de la parábola): con enteros, un tempo intermedio cambiaba de valor por un redondeo.
        var period = Double(lags.lowerBound + best)
        if best > 0, best + 1 < scores.count {
            let (l, m, r) = (scores[best - 1], scores[best], scores[best + 1]), bend = l - 2 * m + r
            if bend < 0 { period += Double(min(max((l - r) / (2 * bend), -0.5), 0.5)) }
        }
        guard similarity(lags.lowerBound + best) > 0.12 else { return accents() }
        // 3. Pulsos: el camino que une ataques fuertes con separación regular.
        var score = onset, from = [Int](repeating: -1, count: count)
        for i in Int(period / 2)..<count {
            var top: Float = 0, pick = -1
            for j in max(0, i - Int(period * 2))...(i - Int(period / 2)) {
                let penalty = Float(pow(log(Double(i - j) / period), 2)) * 60
                if score[j] - penalty > top { top = score[j] - penalty; pick = j }
            }
            score[i] += top
            from[i] = pick
        }
        var i = (max(0, count - Int(period) - 1)..<count).max { score[$0] < score[$1] }!
        var beats: [Int] = []
        while i >= 0 { beats.append(i); i = from[i] }
        return rhythm(beats.reversed(), steady: true)
    }
}

public enum Silence {
    /// Tramos con sonido claro del audio de un video, en tiempo del original.
    public static func speech(in media: Media, from start: Ticks, length: Ticks) async throws -> [Range<Ticks>] {
        guard let audio = media.audio else { return [] }
        return try await Task.detached(priority: .userInitiated) {
            let rate = 8000
            let all = try readMono(media.asset, audio.track, rate: rate)
            let shift = (media.videoStart - audio.range.start).ticks      // el audio puede empezar antes o después
            let from = Int((start + shift) * Ticks(rate) / ticksPerSecond)
            let count = Int(length * Ticks(rate) / ticksPerSecond)
            let a = min(max(0, from), all.count), b = min(max(a, from + count), all.count)
            let lead = Ticks(a - from) * ticksPerSecond / Ticks(rate)
            return loud(Array(all[a..<b]), rate: rate).map { r in
                (start + max(0, r.lowerBound + lead))..<(start + min(length, r.upperBound + lead))
            }.filter { !$0.isEmpty }
        }.value
    }

    static func loud(_ audio: [Float], rate: Int) -> [Range<Ticks>] {
        let hop = rate / 50
        let levels = stride(from: 0, to: audio.count - hop, by: hop).map { vDSP.rootMeanSquare(audio[$0..<($0 + hop)]) }
        guard levels.count > 10 else { return [] }
        let sorted = levels.sorted(), floor = sorted[sorted.count / 10], top = sorted[sorted.count * 95 / 100]
        guard top > 0.004, top > floor * 3 else { return [] }       // sin diferencia clara entre voz y fondo
        let threshold = max(floor * 2, top * 0.12, 0.002)
        func ticks(_ i: Int) -> Ticks { Ticks(i) * ticksPerSecond / 50 }
        var ranges: [Range<Int>] = []
        for (i, v) in levels.enumerated() where v > threshold {
            if let last = ranges.last, i - last.upperBound < 30 { ranges[ranges.count - 1] = last.lowerBound..<(i + 1) }     // pausas de menos de 0.6 s
            else { ranges.append(i..<(i + 1)) }
        }
        return ranges.filter { $0.count >= 5 }.map { max(0, ticks($0.lowerBound - 7))..<ticks(min(levels.count, $0.upperBound + 10)) }
    }
}
