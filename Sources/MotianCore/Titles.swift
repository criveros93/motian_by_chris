import AppKit
import Metal

/// Dibuja los textos una sola vez y los guarda como textura.
final class TitleImage: @unchecked Sendable {
    let texture: MTLTexture
    let size: CGSize        // en píxeles del lienzo

    private init(texture: MTLTexture, size: CGSize) {
        self.texture = texture
        self.size = size
    }

    private struct Key: Hashable {
        let text: String, style: TitleStyle, color: RGB, size: Double, width: CGFloat, height: CGFloat
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [Key: TitleImage] = [:]

    static func make(_ title: Title, canvas: CGSize) -> TitleImage? {
        let key = Key(text: title.text, style: title.style, color: title.color, size: title.size,
                      width: canvas.width, height: canvas.height)
        if let hit = lock.withLock({ cache[key] }) { return hit }
        guard let image = draw(title, canvas: canvas) else { return nil }
        lock.withLock {
            if cache.count > 24 { cache.removeAll() }
            cache[key] = image
        }
        return image
    }

    private static func attributes(_ title: Title, unit: CGFloat) -> (String, [NSAttributedString.Key: Any]) {
        let s = CGFloat(title.size) * unit
        let color = NSColor(srgbRed: title.color.r, green: title.color.g, blue: title.color.b, alpha: 1)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 14 * unit
        shadow.shadowOffset = NSSize(width: 0, height: -3 * unit)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var text = title.text
        var a: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: paragraph, .shadow: shadow]
        func named(_ name: String, _ size: CGFloat) -> NSFont { NSFont(name: name, size: size) ?? .systemFont(ofSize: size) }
        switch title.style {
        case .clean: a[.font] = NSFont.systemFont(ofSize: 84 * s, weight: .semibold)
        case .cinema:
            text = text.uppercased()
            a[.font] = NSFont.systemFont(ofSize: 58 * s, weight: .light)
            a[.kern] = 18 * s
        case .impact:
            text = text.uppercased()
            a[.font] = NSFont.systemFont(ofSize: 124 * s, weight: .black)
            a[.kern] = -2 * s
        case .subtitle:
            a[.font] = NSFont.systemFont(ofSize: 50 * s, weight: .medium)
            a[.shadow] = nil
        case .neon:
            a[.font] = named("AvenirNext-Bold", 92 * s)
            shadow.shadowColor = color
            shadow.shadowBlurRadius = 34 * s
            shadow.shadowOffset = .zero
            a[.foregroundColor] = color.blended(withFraction: 0.65, of: .white) ?? color
        case .elegant: a[.font] = named("Didot-Italic", 92 * s)
        case .typewriter: a[.font] = named("AmericanTypewriter", 64 * s)
        case .retro:
            a[.font] = named("Futura-CondensedExtraBold", 112 * s)
            shadow.shadowColor = NSColor(srgbRed: 0.93, green: 0.27, blue: 0.45, alpha: 1)
            shadow.shadowBlurRadius = 0
            shadow.shadowOffset = NSSize(width: 7 * s, height: -7 * s)
        }
        return (text, a)
    }

    private static func draw(_ title: Title, canvas: CGSize) -> TitleImage? {
        guard !title.text.isEmpty, let device = try? Renderer.shared.get().queue.device else { return nil }
        let unit = min(canvas.width, canvas.height) / 1080
        let (text, attributes) = attributes(title, unit: unit)
        let string = NSAttributedString(string: text, attributes: attributes)
        let limit = NSSize(width: canvas.width * 0.92, height: .greatestFiniteMagnitude)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let box = string.boundingRect(with: limit, options: options)
        let pad = 60 * unit * max(1, CGFloat(title.size))
        let w = min(Int(ceil(box.width + pad * 2)), 8192), h = min(Int(ceil(box.height + pad * 2)), 8192)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        let area = NSRect(x: pad, y: pad, width: ceil(box.width), height: ceil(box.height))
        if title.style == .subtitle {
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: area.insetBy(dx: -26 * unit, dy: -12 * unit), xRadius: 14 * unit, yRadius: 14 * unit).fill()
        }
        string.draw(with: area, options: options)

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d), let data = context.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        return TitleImage(texture: texture, size: CGSize(width: w, height: h))
    }
}

/// Un texto listo para componer.
struct TitleSpec {
    let title: Title
    let image: TitleImage

    /// Posición, tamaño y opacidad en el instante `t`; nil si no se ve.
    func state(at t: Ticks, canvas: CGSize) -> (place: SIMD4<Float>, alpha: Float)? {
        guard t >= title.at, t < title.at + title.duration else { return nil }
        let ramp = min(0.4, Double(title.duration) / Double(ticksPerSecond) / 2)
        let since = Double(t - title.at) / Double(ticksPerSecond)
        let left = Double(title.at + title.duration - t) / Double(ticksPerSecond)
        func ease(_ v: Double) -> Double { let x = min(max(v, 0), 1); return 1 - pow(1 - x, 3) }
        var alpha = 1.0, dy = 0.0, scale = 1.0
        if title.animation != .none {
            let enter = ease(since / ramp)
            alpha = min(enter, ease(left / ramp))
            if title.animation == .rise { dy = (1 - enter) * 0.05 * canvas.height }
            if title.animation == .pop { scale = 0.6 + 0.4 * enter }
        }
        return (SIMD4(Float(title.x * canvas.width), Float(title.y * canvas.height + dy),
                      Float(image.size.width * scale), Float(image.size.height * scale)), Float(alpha))
    }
}
