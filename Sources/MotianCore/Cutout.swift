import CoreGraphics
import Foundation

/// Vuelve transparente un color (pantalla verde o azul).
public struct ChromaKey: Codable, Equatable, Sendable {
    public var color = RGB(0.1, 0.75, 0.25)
    public var strength: Double = 0.45
    public var softness: Double = 0.2
    public var spill: Double = 0.8          // quita el reflejo del color sobre la persona
    public init(color: RGB = RGB(0.1, 0.75, 0.25)) { self.color = color }

    /// Busca el verde o azul que domina en los bordes de la imagen.
    public static func detect(in image: CGImage) -> RGB? {
        let n = 64
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let space = image.colorSpace, let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sums = [SIMD4<Double>](repeating: .zero, count: 2), seen = 0
        for y in 0..<n { for x in 0..<n where min(x, y, n - 1 - x) < 10 {
            seen += 1
            let i = (y * n + x) * 4, r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            if g > 0.2, g > r * 1.35, g > b * 1.25 { sums[0] += SIMD4(r, g, b, 1) }
            else if b > 0.2, b > r * 1.5, b > g * 1.25 { sums[1] += SIMD4(r, g, b, 1) }
        } }
        let best = sums[0].w >= sums[1].w ? sums[0] : sums[1]
        return best.w > Double(seen) * 0.25 ? RGB(best.x / best.w, best.y / best.w, best.z / best.w) : nil
    }
}

public struct Mask: Codable, Equatable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Identifiable, Sendable {
        case ellipse, rectangle, line
        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .ellipse: "Circle"
            case .rectangle: "Rectangle"
            case .line: "Line"
            }
        }
    }
    public var shape = Shape.ellipse
    public var x: Double = 0.5, y: Double = 0.5         // centro, 0...1
    public var width: Double = 0.6, height: Double = 0.6
    public var rotation: Double = 0
    public var feather: Double = 0.1
    public var invert = false
    /// Verdadero: dentro van los efectos y el color; fuera, la imagen natural. Falso: recorta la imagen.
    public var onlyLook = false
    public init(shape: Shape = .ellipse) { self.shape = shape }
}

/// Lo que se ve detrás de la imagen.
public struct Backdrop: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case black, color, blur, video
        public var id: String { rawValue }
        public var name: String {
            switch self {
            case .black: "None"
            case .color: "Color"
            case .blur: "Blurred"
            case .video: "Video"
            }
        }
    }
    public var kind = Kind.black
    public var color = RGB(1, 1, 1)
    public var mediaID: UUID?
    public init(kind: Kind = .black, color: RGB = RGB(1, 1, 1), mediaID: UUID? = nil) {
        self.kind = kind; self.color = color; self.mediaID = mediaID
    }
}

/// Datos extra de cada capa; mismo orden que `Extra` en el shader.
struct ExtraUniform {
    var place0 = SIMD4<Float>(1, 0, 0, 0), place1 = SIMD4<Float>(0, 1, 0, 0)
    var key = SIMD4<Float>(), keyTune = SIMD4<Float>()          // color, activo; fuerza, suavidad, reflejo
    var mask = SIMD4<Float>(), maskTune = SIMD4<Float>()        // centro, tamaño; forma, borde, giro, invertir
    var lutMin = SIMD4<Float>(), lutMax = SIMD4<Float>(1, 1, 1, 0)      // mínimo, lado; máximo, mezcla
    var flags = SIMD4<Float>(0, 1, 0, 0)        // alfa (0 opaco, 1 imagen, 2 solo máscara), opacidad, curvas, LUT sobre Log

    var matte0 = SIMD4<Float>(), matte1 = SIMD4<Float>()        // píxel del original -> silueta; w: umbrales (0,0 = sin silueta, >1 = invertida)

    init(place: CGAffineTransform = .identity) {
        place0 = SIMD4(Float(place.a), Float(place.c), Float(place.tx), 0)
        place1 = SIMD4(Float(place.b), Float(place.d), Float(place.ty), 0)
    }
    mutating func set(_ k: ChromaKey) {
        key = SIMD4(Float(k.color.r), Float(k.color.g), Float(k.color.b), 1)
        keyTune = SIMD4(Float(k.strength), Float(k.softness), Float(k.spill), 0)
    }
    mutating func set(_ c: Cutout, _ layer: LayerSpec) {
        let m = layer.orientedToSource.inverted().concatenating(CGAffineTransform(scaleX: 1 / layer.mediaSize.width, y: 1 / layer.mediaSize.height))
        let middle = 0.5 - 0.4 * c.shift, half = 0.03 + 0.45 * c.softness
        let low = Float(max(0.01, middle - half)), high = Float(min(0.99, middle + half))
        matte0 = SIMD4(Float(m.a), Float(m.c), Float(m.tx), c.invert ? high : low)
        matte1 = SIMD4(Float(m.b), Float(m.d), Float(m.ty), c.invert ? low : high)
    }
    mutating func set(_ m: Mask, canvas: CGSize) {
        let w = Float(canvas.width), h = Float(canvas.height)
        mask = SIMD4(Float(m.x) * w, Float(m.y) * h, max(Float(m.width) * w, 2), max(Float(m.height) * h, 2))
        let shape: Float = m.shape == .ellipse ? 1 : m.shape == .rectangle ? 2 : 3
        maskTune = SIMD4(shape, Float(m.feather) * min(w, h) * 0.5 + 0.75, Float(m.rotation) * .pi / 180, m.invert ? 1 : 0)
    }
}
