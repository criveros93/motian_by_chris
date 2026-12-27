import Accelerate
import AVFoundation
import MediaToolbox

/// Tratamiento del sonido de un clip; en cero no cambia nada.
public struct Sound: Codable, Equatable, Sendable {
    public var gain: Float = 0          // dB, -12...24
    public var bass: Float = 0          // dB, -12...12
    public var treble: Float = 0
    public var voice: Float = 0         // claridad de voz, 0...1
    public init() {}

    /// Cuánto subir o bajar un clip para que se oiga a un volumen normal.
    public static func leveling(_ media: Media, from start: Ticks, length: Ticks) async throws -> Float? {
        guard media.audio != nil else { return nil }
        let ranges = try await Silence.speech(in: media, from: start, length: length)
        return try await Task.detached(priority: .userInitiated) {
            // En estéreo: al pasar a mono, macOS cambia el nivel.
            let all = try readStereo(media, Span(mediaID: UUID(), start: start, duration: length, factor: 1))
            var power: Float = 0, count = 0, peak: Float = 0
            // Sin voz clara se mide todo el tramo.
            for r in ranges.isEmpty ? [start..<(start + length)] : ranges {
                let a = min(max(0, Int((r.lowerBound - start) * 48_000 / ticksPerSecond) * 2), all.count)
                let b = min(max(a, Int((r.upperBound - start) * 48_000 / ticksPerSecond) * 2), all.count)
                guard b > a else { continue }
                power += vDSP.sumOfSquares(all[a..<b])
                peak = max(peak, vDSP.maximumMagnitude(all[a..<b]))
                count += b - a
            }
            guard count > 0, peak > 0.0005 else { return nil }
            let level = 10 * log10(power / Float(count))
            return min(max((-19 - level).rounded(), -12), 24)
        }.value
    }
}

/// Filtro de segundo orden (fórmulas de Robert Bristow-Johnson).
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    enum Kind { case highPass, peak, lowShelf, highShelf }

    mutating func set(_ kind: Kind, _ frequency: Double, gain dB: Double = 0, q: Double = 0.707, rate: Double) {
        let w = 2 * Double.pi * min(frequency, rate * 0.45) / rate, c = cos(w), alpha = sin(w) / (2 * q), a = pow(10, dB / 40)
        let s = 2 * a.squareRoot() * alpha
        let k: (Double, Double, Double, Double, Double, Double)
        switch kind {
        case .highPass: k = ((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
        case .peak: k = (1 + alpha * a, -2 * c, 1 - alpha * a, 1 + alpha / a, -2 * c, 1 - alpha / a)
        case .lowShelf:
            k = (a * ((a + 1) - (a - 1) * c + s), 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - s),
                 (a + 1) + (a - 1) * c + s, -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - s)
        case .highShelf:
            k = (a * ((a + 1) + (a - 1) * c + s), -2 * a * ((a - 1) + (a + 1) * c), a * ((a + 1) + (a - 1) * c - s),
                 (a + 1) - (a - 1) * c + s, 2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - s)
        }
        (b0, b1, b2) = (Float(k.0 / k.3), Float(k.1 / k.3), Float(k.2 / k.3))
        (a1, a2) = (Float(k.4 / k.3), Float(k.5 / k.3))
    }

    @inline(__always) mutating func run(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// Procesa el audio de una pista mientras suena o se exporta.
final class SoundTap {
    private struct Part { let start: Ticks, end: Ticks, sound: Sound }
    private let parts: [Part]
    private var rate: Double = 48_000
    private var filters: [[Biquad]] = []        // por canal: graves, agudos, corte bajo, presencia
    private var current = -1
    private var envelope: Float = 0, limiter: Float = 1

    init(_ parts: [(Ticks, Ticks, Sound)]) { self.parts = parts.map { Part(start: $0.0, end: $0.1, sound: $0.2) } }

    static func make(_ parts: [(Ticks, Ticks, Sound)]) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(SoundTap(parts)).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { Unmanaged<SoundTap>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { tap, _, format in
                Unmanaged<SoundTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange.zero
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr else { return }
                Unmanaged<SoundTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(UnsafeMutableAudioBufferListPointer(buffers), Int(framesOut.pointee), range)
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        if status != noErr { Unmanaged<SoundTap>.fromOpaque(callbacks.clientInfo!).release() }
        return tap
    }

    private var usable = true
    func prepare(_ format: AudioStreamBasicDescription) {
        rate = format.mSampleRate
        usable = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        filters = Array(repeating: Array(repeating: Biquad(), count: 4), count: Int(max(format.mChannelsPerFrame, 1)))
        current = -1
    }

    private func use(_ i: Int) {
        guard i != current else { return }
        current = i
        let s = parts[i].sound
        for c in filters.indices {
            filters[c] = Array(repeating: Biquad(), count: 4)
            filters[c][0].set(.lowShelf, 180, gain: Double(s.bass), rate: rate)
            filters[c][1].set(.highShelf, 5000, gain: Double(s.treble), rate: rate)
            filters[c][2].set(.highPass, 95, rate: rate)
            filters[c][3].set(.peak, 3000, gain: Double(5 * s.voice), q: 0.9, rate: rate)
        }
        envelope = 0
        limiter = 1
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, _ frames: Int, _ range: CMTimeRange) {
        guard usable, frames > 0, range.start.isNumeric else { return }
        // Cada canal: dónde empieza y cada cuánto se repite.
        var channels: [(UnsafeMutablePointer<Float>, Int)] = []
        for b in buffers {
            guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { return }
            for c in 0..<Int(b.mNumberChannels) { channels.append((data + c, Int(b.mNumberChannels))) }
        }
        guard channels.count <= filters.count else { return }
        let first = range.start.ticks
        var i = 0
        while i < frames {
            let t = first + Ticks(Double(i) / rate * Double(ticksPerSecond))
            guard let n = parts.firstIndex(where: { t < $0.end }) else { return }
            let limit = t < parts[n].start ? parts[n].start : parts[n].end
            let stop = min(frames, i + max(1, Int((Double(limit - t) / Double(ticksPerSecond) * rate).rounded(.up))))
            if t >= parts[n].start, parts[n].sound != Sound() {
                use(n)
                run(channels, i..<stop, parts[n].sound)
            }
            i = stop
        }
    }

    private func run(_ channels: [(UnsafeMutablePointer<Float>, Int)], _ range: Range<Int>, _ s: Sound) {
        let gain = pow(10, s.gain / 20), lift = pow(10, 6 * s.voice / 20)
        let up = 1 - exp(-1 / Float(rate * 0.004)), down = 1 - exp(-1 / Float(rate * 0.12)), recover = 1 - exp(-1 / Float(rate * 0.08))
        for i in range {
            var peak: Float = 0
            for (c, (data, step)) in channels.enumerated() {
                var v = data[i * step]
                if s.bass != 0 { v = filters[c][0].run(v) }
                if s.treble != 0 { v = filters[c][1].run(v) }
                if s.voice > 0 {
                    v = filters[c][2].run(v)
                    v = filters[c][3].run(v)
                }
                data[i * step] = v
                peak = max(peak, abs(v))
            }
            var level = gain
            if s.voice > 0 {        // compresor: acerca lo suave y lo fuerte
                envelope += (peak - envelope) * (peak > envelope ? up : down)
                let over = 20 * log10(max(envelope, 1e-5)) + 24
                if over > 0 { level *= pow(10, -over * 0.6 * s.voice / 20) }
                level *= lift
            }
            // Limitador: nunca satura, por mucho que se suba.
            let wanted = peak * level > 0.95 ? 0.95 / (peak * level) : 1
            limiter = wanted < limiter ? wanted : limiter + (wanted - limiter) * recover
            for (data, step) in channels { data[i * step] *= level * limiter }
        }
    }
}
