import CoreVideo
import CoreGraphics
import Foundation
import Metal

/// Carpeta propia de la app para lo que debe durar (LUT, videos en reversa).
public enum Support {
    public nonisolated(unsafe) static var root: URL = {
        // En pruebas todo queda junto al autoguardado de prueba.
        if let path = ProcessInfo.processInfo.environment["MOTIAN_AUTOSAVE"] {
            return URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("MotianSupport")
        }
        return URL.applicationSupportDirectory.appendingPathComponent("Motian")
    }()
    public static func folder(_ name: String) -> URL {
        let url = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: Curvas

public struct CurvePoint: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct Curves: Codable, Equatable, Sendable {
    public static let flat = [CurvePoint(0, 0), CurvePoint(1, 1)]
    public var all = flat, red = flat, green = flat, blue = flat
    public init(all: [CurvePoint] = flat, red: [CurvePoint] = flat, green: [CurvePoint] = flat, blue: [CurvePoint] = flat) {
        self.all = all; self.red = red; self.green = green; self.blue = blue
    }

    public static let presets: [(name: String, curves: Curves)] = [
        ("Contrast", Curves(all: [.init(0, 0), .init(0.25, 0.18), .init(0.75, 0.83), .init(1, 1)])),
        ("Matte", Curves(all: [.init(0, 0.1), .init(0.3, 0.28), .init(0.75, 0.78), .init(1, 0.94)])),
        ("Bright", Curves(all: [.init(0, 0), .init(0.4, 0.52), .init(1, 1)])),
        ("Moody", Curves(all: [.init(0, 0), .init(0.35, 0.22), .init(0.8, 0.74), .init(1, 0.96)])),
        ("Cross", Curves(red: [.init(0, 0), .init(0.3, 0.22), .init(0.7, 0.8), .init(1, 1)],
                         blue: [.init(0, 0.12), .init(1, 0.86)])),
        ("Warm Film", Curves(all: [.init(0, 0.05), .init(0.5, 0.52), .init(1, 0.97)],
                             red: [.init(0, 0), .init(0.5, 0.55), .init(1, 1)], blue: [.init(0, 0.04), .init(0.5, 0.45), .init(1, 0.93)])),
    ]

    /// Curva suave que pasa por los puntos sin rebotes (cúbica monótona).
    public static func value(_ x: Double, _ p: [CurvePoint]) -> Double {
        guard let first = p.first, let last = p.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let n = p.count
        let d = (0..<(n - 1)).map { (p[$0 + 1].y - p[$0].y) / max(p[$0 + 1].x - p[$0].x, 1e-6) }
        func slope(_ i: Int) -> Double {
            if i == 0 { return d[0] }
            if i == n - 1 { return d[n - 2] }
            return d[i - 1] * d[i] <= 0 ? 0 : 2 * d[i - 1] * d[i] / (d[i - 1] + d[i])
        }
        let i = p.lastIndex { $0.x <= x }!, h = p[i + 1].x - p[i].x, t = (x - p[i].x) / h
        let t2 = t * t, t3 = t2 * t
        let start = (2 * t3 - 3 * t2 + 1) * p[i].y + (t3 - 2 * t2 + t) * h * slope(i)
        let end = (3 * t2 - 2 * t3) * p[i + 1].y + (t3 - t2) * h * slope(i + 1)
        return min(max(start + end, 0), 1)
    }

    var table: [SIMD4<Float>] {
        (0..<256).map { i in
            let m = Self.value(Double(i) / 255, all)
            return SIMD4(Float(Self.value(m, red)), Float(Self.value(m, green)), Float(Self.value(m, blue)), 1)
        }
    }
}

// MARK: LUT

public struct LUTRef: Codable, Equatable, Sendable {
    public var file: String
    public var intensity: Double = 1
    public var fromLog = false      // el LUT espera imagen Apple Log, no una ya corregida
    public var name: String { (file as NSString).deletingPathExtension }
    public init(file: String, fromLog: Bool = false) { self.file = file; self.fromLog = fromLog }
}

/// Tabla de color .cube, el formato común a todos los editores.
public struct LUT: Sendable {
    public let size: Int
    let low: SIMD3<Float>, high: SIMD3<Float>
    let values: [SIMD3<Float>]      // el rojo avanza primero

    public init(text: String) throws {
        var size3 = 0, size1 = 0, low = SIMD3<Float>(repeating: 0), high = SIMD3<Float>(repeating: 1), rows: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let head = parts.first, !head.hasPrefix("#") else { continue }
            let numbers = parts.compactMap { Float($0) }
            switch head {
            case "LUT_3D_SIZE": size3 = Int(numbers.first ?? 0)
            case "LUT_1D_SIZE": size1 = Int(numbers.first ?? 0)
            case "DOMAIN_MIN": if numbers.count == 3 { low = SIMD3(numbers[0], numbers[1], numbers[2]) }
            case "DOMAIN_MAX": if numbers.count == 3 { high = SIMD3(numbers[0], numbers[1], numbers[2]) }
            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                if numbers.count == 2 { low = SIMD3(repeating: numbers[0]); high = SIMD3(repeating: numbers[1]) }
            default: if numbers.count == 3, parts.count == 3 { rows.append(SIMD3(numbers[0], numbers[1], numbers[2])) }
            }
        }
        let bad = MotianError.message("This .cube file isn't valid")
        guard all(low .< high), rows.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw bad }
        self.low = low
        self.high = high
        if (2...129).contains(size3), rows.count == size3 * size3 * size3 {
            size = size3
            values = rows
        } else if (2...65536).contains(size1), rows.count == size1 {
            // Una curva por canal: se pasa a cubo para usar un solo camino.
            func pick(_ i: Int, _ c: Int) -> Float {
                let p = Float(i) / 32 * Float(size1 - 1), a = Int(p), b = min(a + 1, size1 - 1)
                return rows[a][c] + (rows[b][c] - rows[a][c]) * (p - Float(a))
            }
            size = 33
            values = (0..<(33 * 33 * 33)).map { SIMD3(pick($0 % 33, 0), pick($0 / 33 % 33, 1), pick($0 / 1089, 2)) }
        } else { throw bad }
    }

    // MARK: Archivos

    /// Copia el LUT a la carpeta de la app, para que siga ahí aunque se borre el original.
    public static func install(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { throw MotianError.message("This .cube file isn't valid") }
        _ = try LUT(text: text)
        let folder = Support.folder("LUTs"), base = url.deletingPathExtension().lastPathComponent
        var name = "\(base).cube", n = 2
        while let old = try? Data(contentsOf: folder.appendingPathComponent(name)), old != data {
            name = "\(base) \(n).cube"
            n += 1
        }
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }

    public static func installed() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Support.folder("LUTs").path)) ?? []
        return files.filter { $0.lowercased().hasSuffix(".cube") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func exists(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: Support.folder("LUTs").appendingPathComponent(file).path)
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var loaded: [String: LUTTexture] = [:]

    static func texture(_ file: String) -> LUTTexture? {
        if let hit = lock.withLock({ loaded[file] }) { return hit }
        let url = Support.folder("LUTs").appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let lut = try? LUT(text: text), let device = try? Renderer.shared.get().queue.device,
              let made = LUTTexture(lut, device) else { return nil }
        lock.withLock { loaded[file] = made }
        return made
    }
}

struct LUTTexture: @unchecked Sendable {
    let texture: MTLTexture
    let low: SIMD3<Float>, high: SIMD3<Float>
    let size: Int

    init?(_ lut: LUT, _ device: MTLDevice) {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        (d.width, d.height, d.depth) = (lut.size, lut.size, lut.size)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let half = lut.values.map { SIMD4<Float16>(Float16($0.x), Float16($0.y), Float16($0.z), 1) }
        half.withUnsafeBytes {
            t.replace(region: MTLRegionMake3D(0, 0, 0, lut.size, lut.size, lut.size), mipmapLevel: 0, slice: 0,
                      withBytes: $0.baseAddress!, bytesPerRow: lut.size * 8, bytesPerImage: lut.size * lut.size * 8)
        }
        (texture, low, high, size) = (t, lut.low, lut.high, lut.size)
    }
}

// MARK: Monitores

public enum ScopeKind: String, CaseIterable, Identifiable, Sendable {
    case waveform = "Waveform", parade = "RGB Parade", vectorscope = "Vectorscope", histogram = "Histogram"
    public var id: String { rawValue }
}

/// Mide un cuadro ya terminado para juzgar luz y color sin depender de la pantalla.
public struct ScopeFrame: Sendable {
    let width: Int, height: Int
    let pixels: [SIMD3<Float>]

    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        (width, height) = (min(w, 240), min(h, 160))
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(width * height)
        for y in 0..<height {
            let line = (base + (y * h / height) * row).assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<width {
                let p = line[x * w / width]
                out.append(SIMD3(Float(p.x), Float(p.y), Float(p.z)))
            }
        }
        pixels = out
    }

    public func image(_ kind: ScopeKind) -> CGImage? {
        let w = kind == .vectorscope ? 160 : 240, h = kind == .vectorscope ? 160 : 128
        var hits = [SIMD3<Float>](repeating: .zero, count: w * h)
        func add(_ x: Int, _ y: Int, _ v: SIMD3<Float>) {
            if x >= 0, x < w, y >= 0, y < h { hits[(h - 1 - y) * w + x] += v }
        }
        func level(_ v: Float) -> Int { Int(min(max(v, 0), 1) * Float(h - 1)) }
        let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        switch kind {
        case .waveform:
            for (i, p) in pixels.enumerated() { add(i % width * w / width, level((p * luma).sum()), SIMD3(0.5, 1, 0.9)) }
        case .parade:
            for (i, p) in pixels.enumerated() {
                let x = i % width * (w / 3 - 2) / width
                add(x, level(p.x), SIMD3(1, 0.25, 0.25))
                add(x + w / 3, level(p.y), SIMD3(0.25, 1, 0.35))
                add(x + 2 * w / 3, level(p.z), SIMD3(0.35, 0.5, 1))
            }
        case .vectorscope:
            for p in pixels {
                let y = (p * luma).sum(), cb = (p.z - y) / 1.8556, cr = (p.x - y) / 1.5748
                add(w / 2 + Int(cb * Float(w) * 0.95), h / 2 + Int(cr * Float(h) * 0.95), p * 0.8 + 0.2)
            }
        case .histogram:
            var bins = [SIMD3<Float>](repeating: .zero, count: w)
            for p in pixels { for c in 0..<3 { bins[Int(min(max(p[c], 0), 1) * Float(w - 1))][c] += 1 } }
            // El pico de negros o blancos puros no debe aplastar el resto.
            let top = max(1, bins[1..<(w - 1)].map { $0.max() }.max() ?? 1)
            for x in 0..<w { for c in 0..<3 {
                for y in 0..<Int(min(bins[x][c] / top, 1) * Float(h - 1)) { hits[(h - 1 - y) * w + x][c] = 1 }
            } }
        }
        let gain: Float = kind == .histogram ? 0.75 : kind == .vectorscope ? 0.35 : 0.22
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for (i, v) in hits.enumerated() { for c in 0..<3 { bytes[i * 4 + c] = UInt8(min(v[c] * gain, 1) * 255) } }
        return bytes.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }
}
