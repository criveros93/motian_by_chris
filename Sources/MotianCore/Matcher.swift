import Accelerate
import CoreVideo

/// Sigue un recuadro cualquiera comparando su dibujo cuadro a cuadro: con el que se eligió (para no desviarse)
/// y con el más reciente (para aceptar que cambie poco a poco).
final class Matcher {
    private static let n = 24                       // lado del dibujo que se compara
    private struct Gray { var w: Int, h: Int, v: [Float] }

    private let step: Double                        // pixeles del original por cada uno de los reducidos
    private let first: [Float]
    private var recent: [Float]
    private var x: Double, y: Double                // centro, en pixeles reducidos
    private(set) var scale = 1.0
    private var vx = 0.0, vy = 0.0
    private(set) var missing = 0
    private(set) var isGone = false                 // salió de la imagen, o pasó demasiado sin verse

    /// `side`: lado del recuadro en pixeles; `center`: 0...1 con origen arriba. Nulo si ahí no hay dibujo que seguir.
    init?(_ image: CVPixelBuffer, center: CGPoint, side: CGFloat) {
        step = max(1, Double(side) / Double(Self.n))
        guard let g = Self.gray(image, step) else { return nil }
        x = center.x * Double(g.w)
        y = center.y * Double(g.h)
        guard let t = Self.normal(Self.patch(g, x, y, 1), least: 0.012) else { return nil }
        first = t
        recent = t
    }

    /// Nuevo centro (0...1), o nulo si en este cuadro no se reconoce.
    func next(_ image: CVPixelBuffer) -> CGPoint? {
        guard !isGone, let g = Self.gray(image, step) else { return nil }
        let n = Self.n, m = min(max(Int((Double(n) * scale).rounded()), 10), 72)
        let mix = Self.normal(zip(first, recent).map { missing > 0 ? $0 * 0.8 + $1 * 0.2 : ($0 + $1) / 2 }, least: 0) ?? first
        // 1. Búsqueda pixel a pixel alrededor de donde se espera.
        let template = Self.normal(Self.resize(mix, m), least: 0) ?? [Float](repeating: 0, count: m * m)
        let px = x + vx, py = y + vy, reach = Double(n) * 0.6 * min(1 + Double(missing) * 0.08, 2.5)
        let x0 = max(0, Int(px - reach) - m / 2), x1 = min(g.w - m, Int(px + reach) - m / 2)
        let y0 = max(0, Int(py - reach) - m / 2), y1 = min(g.h - m, Int(py + reach) - m / 2)
        guard x0 <= x1, y0 <= y1 else { isGone = true; return nil }
        var best = (score: -Float.infinity, x: 0, y: 0)
        g.v.withUnsafeBufferPointer { v in template.withUnsafeBufferPointer { t in
            for j in y0...y1 { for i in x0...x1 {
                var dot: Float = 0, sum: Float = 0, squares: Float = 0
                for r in 0..<m {
                    let row = v.baseAddress! + (j + r) * g.w + i
                    var a: Float = 0, b: Float = 0, c: Float = 0
                    vDSP_dotpr(row, 1, t.baseAddress! + r * m, 1, &a, vDSP_Length(m))
                    vDSP_sve(row, 1, &b, vDSP_Length(m))
                    vDSP_svesq(row, 1, &c, vDSP_Length(m))
                    dot += a; sum += b; squares += c
                }
                let spread = squares - sum * sum / Float(m * m)
                guard spread > 1e-4 else { continue }
                // Entre parecidos, el más cercano a lo esperado.
                let off = hypot(Double(i + m / 2) - px, Double(j + m / 2) - py) / Double(n)
                let score = dot / spread.squareRoot() - Float(0.06 * off)
                if score > best.score { best = (score, i, j) }
            } }
        } }
        // 2. Ajuste fino de posición y tamaño.
        var at = (x: Double(best.x) + Double(m) / 2, y: Double(best.y) + Double(m) / 2, s: scale), top = -Float.infinity
        func score(_ x: Double, _ y: Double, _ s: Double) -> Float {
            guard let p = Self.normal(Self.patch(g, x, y, s), least: 0.004) else { return -1 }
            var d: Float = 0
            vDSP_dotpr(p, 1, mix, 1, &d, vDSP_Length(p.count))
            return d
        }
        top = score(at.x, at.y, at.s)
        for d in [0.5, 0.25, 0.12] {
            for _ in 0..<3 {
                let from = at
                for (dx, dy, ds) in [(d, 0, 0), (-d, 0, 0), (0, d, 0), (0, -d, 0), (0, 0, 0.03 * d), (0, 0, -0.03 * d)] {
                    let s = min(max(from.s * (1 + ds), 0.3), 4), v = score(from.x + dx, from.y + dy, s)
                    if v > top { top = v; at = (from.x + dx, from.y + dy, s) }
                }
                if at == from { break }
            }
        }
        // El parecido con lo elegido al principio evita terminar siguiendo otra cosa.
        var own: Float = 0
        if let p = Self.normal(Self.patch(g, at.x, at.y, at.s), least: 0.004) { vDSP_dotpr(p, 1, first, 1, &own, vDSP_Length(p.count)) }
        guard top > (missing > 0 ? 0.8 : 0.6), own > (missing > 0 ? 0.7 : 0.35) else {
            missing += 1
            // Se perdió junto a la orilla: ya no está en la imagen.
            let edge = Double(m) * 0.75
            isGone = missing > 45 || px < edge || py < edge || px > Double(g.w) - edge || py > Double(g.h) - edge
            vx *= 0.8; vy *= 0.8
            return nil
        }
        if missing == 0 {
            vx = vx * 0.4 + (at.x - x) * 0.6
            vy = vy * 0.4 + (at.y - y) * 0.6
        } else { (vx, vy) = (0, 0) }
        (x, y, scale, missing) = (at.x, at.y, at.s, 0)
        if top > 0.7, let now = Self.normal(Self.patch(g, x, y, scale), least: 0.004) {
            recent = zip(recent, now).map { $0 * 0.85 + $1 * 0.15 }
        }
        return CGPoint(x: x / Double(g.w), y: y / Double(g.h))
    }

    /// Imagen en grises (0...1), reducida.
    private static func gray(_ image: CVPixelBuffer, _ step: Double) -> Gray? {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let sw = max(n, Int(Double(w) / step)), sh = max(n, Int(Double(h) / step))
        var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(image), height: vImagePixelCount(h), width: vImagePixelCount(w),
                                   rowBytes: CVPixelBufferGetBytesPerRow(image))
        var full = [UInt8](repeating: 0, count: w * h), small = [UInt8](repeating: 0, count: sw * sh), out = [Float](repeating: 0, count: sw * sh)
        let ok = full.withUnsafeMutableBytes { f in small.withUnsafeMutableBytes { s in out.withUnsafeMutableBytes { o in
            var a = vImage_Buffer(data: f.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            var b = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(sh), width: vImagePixelCount(sw), rowBytes: sw)
            var c = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(sh), width: vImagePixelCount(sw), rowBytes: sw * 4)
            let weights: [Int16] = [18, 183, 54, 0]     // B, G, R, A de 256
            return vImageMatrixMultiply_ARGB8888ToPlanar8(&source, &a, weights, 256, nil, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                && vImageScale_Planar8(&a, &b, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
                && vImageConvert_Planar8toPlanarF(&b, &c, 1, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        } } }
        return ok ? Gray(w: sw, h: sh, v: out) : nil
    }

    /// Cuadro de n×n alrededor de un punto, `scale` veces más grande en la imagen.
    private static func patch(_ g: Gray, _ x: Double, _ y: Double, _ scale: Double) -> [Float] {
        let half = Double(n - 1) / 2
        return sample(g, n) { (x - 0.5 + (Double($0) - half) * scale, y - 0.5 + (Double($1) - half) * scale) }
    }

    private static func resize(_ t: [Float], _ m: Int) -> [Float] {
        let k = Double(n) / Double(m)
        return m == n ? t : sample(Gray(w: n, h: n, v: t), m) { ((Double($0) + 0.5) * k - 0.5, (Double($1) + 0.5) * k - 0.5) }
    }

    private static func sample(_ g: Gray, _ m: Int, _ place: (Int, Int) -> (Double, Double)) -> [Float] {
        var out = [Float](repeating: 0, count: m * m)
        g.v.withUnsafeBufferPointer { v in
            for j in 0..<m { for i in 0..<m {
                let (px, py) = place(i, j), cx = min(max(px, 0), Double(g.w - 1)), cy = min(max(py, 0), Double(g.h - 1))
                let ix = min(Int(cx), g.w - 2), iy = min(Int(cy), g.h - 2), fx = Float(cx - Double(ix)), fy = Float(cy - Double(iy)), o = iy * g.w + ix
                out[j * m + i] = (v[o] * (1 - fx) + v[o + 1] * fx) * (1 - fy) + (v[o + g.w] * (1 - fx) + v[o + g.w + 1] * fx) * fy
            } }
        }
        return out
    }

    /// Sin su promedio y con longitud 1. Nulo si la variación es menor que `least`.
    private static func normal(_ p: [Float], least: Float) -> [Float]? {
        var mean: Float = 0, size: Float = 0
        vDSP_meanv(p, 1, &mean, vDSP_Length(p.count))
        var out = vDSP.add(-mean, p)
        vDSP_svesq(out, 1, &size, vDSP_Length(p.count))
        size = size.squareRoot()
        guard size > max(least * Float(p.count).squareRoot(), 1e-6) else { return nil }
        out = vDSP.divide(out, size)
        return out
    }
}
