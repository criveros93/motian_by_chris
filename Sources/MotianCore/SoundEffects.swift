import AVFoundation

/// Efectos de sonido creados por la propia app: sin archivos externos ni licencias.
public enum SoundEffect: String, CaseIterable, Identifiable, Sendable {
    case whoosh, swoosh, riser, impact, boom, pop, click, ding, success, error, shutter, glitch, heartbeat, tick, laser, sparkle
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .whoosh: "Whoosh"
        case .swoosh: "Fast Swoosh"
        case .riser: "Riser"
        case .impact: "Impact"
        case .boom: "Deep Boom"
        case .pop: "Pop"
        case .click: "Click"
        case .ding: "Ding"
        case .success: "Success"
        case .error: "Error"
        case .shutter: "Camera Shutter"
        case .glitch: "Glitch"
        case .heartbeat: "Heartbeat"
        case .tick: "Clock Tick"
        case .laser: "Laser"
        case .sparkle: "Sparkle"
        }
    }
    public var symbol: String {
        switch self {
        case .whoosh, .swoosh: "wind"
        case .riser: "arrow.up.right"
        case .impact, .boom: "burst.fill"
        case .pop: "bubble.fill"
        case .click: "cursorarrow.click"
        case .ding: "bell.fill"
        case .success: "checkmark.seal.fill"
        case .error: "xmark.octagon.fill"
        case .shutter: "camera.fill"
        case .glitch: "waveform.path"
        case .heartbeat: "heart.fill"
        case .tick: "clock.fill"
        case .laser: "bolt.fill"
        case .sparkle: "sparkles"
        }
    }

    static let rate = 44_100.0
    static var folder: URL { Support.folder("Sounds") }

    /// El archivo del sonido; se crea la primera vez.
    public func file() throws -> URL {
        let url = Self.folder.appendingPathComponent("\(name).wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let samples = render()
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw MotianError.message("Not enough memory") }
        buffer.frameLength = buffer.frameCapacity
        for (i, v) in samples.enumerated() { buffer.floatChannelData![0][i] = v }
        let temp = Self.folder.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {        // el archivo se cierra al salir de este bloque
            let out = try AVAudioFile(forWriting: temp, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate,
                                                                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            try out.write(from: buffer)
        }
        try? FileManager.default.moveItem(at: temp, to: url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw MotianError.message("Couldn't create the sound") }
        return url
    }

    /// Rehace un sonido borrado a partir de su ruta.
    public static func restore(_ path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().lastPathComponent == "Sounds" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        return try? allCases.first { $0.name == name }?.file()
    }

    /// Muestras entre -1 y 1, siempre iguales.
    func render() -> [Float] {
        let length: Double = switch self {
        case .whoosh: 0.9
        case .swoosh: 0.4
        case .riser: 2.5
        case .impact: 1.6
        case .boom: 2.6
        case .pop: 0.16
        case .click: 0.06
        case .ding: 1.8
        case .success: 1.1
        case .error: 0.6
        case .shutter: 0.35
        case .glitch: 0.6
        case .heartbeat: 1
        case .tick: 0.09
        case .laser: 0.45
        case .sparkle: 1.4
        }
        var seed: UInt64 = 42
        func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 30) - 1 }
        // Filtro de banda: da al ruido un tono que se puede mover.
        var low = 0.0, band = 0.0
        func filtered(_ v: Double, _ hz: Double, _ q: Double) -> Double {
            let f = 2 * sin(.pi * min(hz, 7000) / Self.rate)
            low += f * band
            let high = v - low - band / q
            band += f * high
            return band
        }
        var phase = 0.0
        /// Tono cuya frecuencia puede cambiar sin chasquidos.
        func tone(_ hz: Double) -> Double { phase += 2 * .pi * hz / Self.rate; return sin(phase) }
        func bell(_ t: Double, _ hz: Double, _ decay: Double) -> Double {
            guard t >= 0 else { return 0 }
            return (sin(2 * .pi * hz * t) + 0.45 * sin(2 * .pi * hz * 2.76 * t) * exp(-t * decay) + 0.2 * sin(2 * .pi * hz * 5.4 * t) * exp(-t * decay * 2))
                * exp(-t * decay) * min(t * 400, 1)
        }
        let n = Int(length * Self.rate)
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Self.rate, k = t / length
            switch self {
            case .whoosh: out[i] = filtered(noise(), 300 + 1900 * sin(.pi * pow(k, 0.8)), 1.6) * pow(sin(.pi * k), 2)
            case .swoosh: out[i] = filtered(noise(), 700 + 4200 * sin(.pi * k), 1.4) * pow(sin(.pi * pow(k, 0.7)), 2)
            case .riser: out[i] = (filtered(noise(), 200 + 5200 * k * k, 2.5) * 0.8 + 0.35 * tone(110 * pow(8, k))) * k * k * min((1 - k) * 60, 1)
            case .impact: out[i] = tone(45 + 130 * exp(-t * 22)) * exp(-t * 4.5) + filtered(noise(), 1800, 0.8) * exp(-t * 26) * 0.9
            case .boom: out[i] = tone(30 + 55 * exp(-t * 7)) * exp(-t * 1.9) * min(t * 90, 1) + filtered(noise(), 160, 1) * exp(-t * 3.2) * 0.6
            case .pop: out[i] = tone(260 + 900 * k) * pow(sin(.pi * pow(k, 0.5)), 2)
            case .click: out[i] = filtered(noise(), 3600, 2) * exp(-t * 190) + 0.6 * tone(1700) * exp(-t * 160)
            case .ding: out[i] = bell(t, 1318.5, 3)
            case .success: out[i] = bell(t, 784, 6) + bell(t - 0.12, 987.8, 6) + bell(t - 0.24, 1318.5, 4)
            case .error: out[i] = (tone(t < 0.26 ? 220 : 165) > 0 ? 1 : -1) * 0.5 * (t < 0.2 || t > 0.28 ? 1 : 0) * min((length - t) * 30, 1) * min(t * 300, 1)
            case .shutter: out[i] = filtered(noise(), 2600, 1.2) * (exp(-t * 95) + (t > 0.13 ? 0.85 * exp(-(t - 0.13) * 75) : 0))
            case .glitch:
                let step = Int(t * 34), on = (step &* 7 &+ 3) % 5 > 1
                out[i] = on ? ((step % 3 == 0 ? noise() * 0.6 : (tone(140 + Double((step &* 311) % 1900)) > 0 ? 0.6 : -0.6))) : 0
            case .heartbeat:
                func thump(_ s: Double) -> Double { s < 0 ? 0 : sin(2 * .pi * (48 * s + 1.6 * (1 - exp(-s * 26)))) * exp(-s * 15) * min(s * 200, 1) }
                out[i] = thump(t) + 0.75 * thump(t - 0.28)
            case .tick: out[i] = filtered(noise(), 2400, 6) * exp(-t * 110)
            case .laser: out[i] = tone(180 + 2600 * exp(-t * 9)) * exp(-t * 6)
            case .sparkle: out[i] = (0..<9).reduce(0) { $0 + bell(t - Double($1) * 0.075, [1568, 2093, 2637, 1976, 3136, 2349, 2793, 3520, 4186][$1], 9) * 0.6 }
            }
        }
        let top = max(out.map(abs).max() ?? 1, 0.0001)
        let edge = Int(0.004 * Self.rate)       // sin chasquido al terminar
        return out.enumerated().map { i, v in Float(v / top * 0.85 * min(Double(n - 1 - i) / Double(edge), 1)) }
    }
}
