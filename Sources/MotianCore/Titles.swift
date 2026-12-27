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
        let effect: WordEffect, accent: RGB, word: Int
    }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [Key: TitleImage] = [:]

    /// `word`: la palabra que se está diciendo, si el texto las resalta.
    static func make(_ title: Title, canvas: CGSize, word: Int = 0) -> TitleImage? {
        let key = Key(text: title.text, style: title.style, color: title.color, size: title.size,
                      width: canvas.width, height: canvas.height, effect: title.effect, accent: title.accent, word: title.effect == .none ? 0 : word)
        if let hit = lock.withLock({ cache[key] }) { return hit }
        guard let image = draw(title, canvas: canvas, word: word) else { return nil }
        lock.withLock {
            if cache.count > 48 { cache.removeAll() }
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

    private static func draw(_ title: Title, canvas: CGSize, word: Int) -> TitleImage? {
        guard !title.text.isEmpty, let device = try? Renderer.shared.get().queue.device else { return nil }
        let unit = min(canvas.width, canvas.height) / 1080
        let (text, attributes) = attributes(title, unit: unit)
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        var boxed: NSRange?
        if title.effect != .none {
            let words = Title.wordRanges(text)
            guard !words.isEmpty else { return nil }
            let n = min(max(word, 0), words.count - 1)
            let accent = NSColor(srgbRed: title.accent.r, green: title.accent.g, blue: title.accent.b, alpha: 1)
            switch title.effect {
            case .none: break
            case .color: string.addAttribute(.foregroundColor, value: accent, range: words[n])
            case .fill: for w in words[...n] { string.addAttribute(.foregroundColor, value: accent, range: w) }
            case .box:
                boxed = words[n]
                let light = 0.2126 * title.accent.r + 0.7152 * title.accent.g + 0.0722 * title.accent.b
                string.addAttribute(.foregroundColor, value: light > 0.45 ? NSColor.black : .white, range: words[n])
                string.removeAttribute(.shadow, range: words[n])
            case .single: string.setAttributedString(string.attributedSubstring(from: words[n]))
            }
        }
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
        if let boxed {
            // Mismo acomodo de líneas que el dibujo, para saber dónde quedó la palabra.
            let storage = NSTextStorage(attributedString: string), layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: area.width + 0.5, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let r = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: boxed, actualCharacterRange: nil), in: container)
            let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 50)
            // La caja abraza las letras, no el interlineado.
            let tall = font.capHeight * 1.65, middle = area.maxY - r.minY - layout.defaultBaselineOffset(for: font) + font.capHeight / 2
            let pad = font.capHeight * 0.32
            NSColor(srgbRed: title.accent.r, green: title.accent.g, blue: title.accent.b, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: area.minX + r.minX - pad, y: middle - tall / 2, width: r.width + pad * 2, height: tall),
                         xRadius: tall * 0.22, yRadius: tall * 0.22).fill()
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
    let canvas: CGSize
    var follower: Follower?

    /// Posición, tamaño y opacidad en el instante `t`; nil si no se ve.
    /// La imagen se dibuja al usarla y queda guardada: un proyecto con cientos de subtítulos no los prepara todos.
    func state(at t: Ticks) -> (image: TitleImage, place: SIMD4<Float>, alpha: Float)? {
        guard t >= title.at, t < title.at + title.duration else { return nil }
        let words = title.effect == .none ? [] : title.wordTimes(), local = t - title.at
        let word = max((words.firstIndex { $0 > local } ?? words.count) - 1, 0)
        guard let image = TitleImage.make(title, canvas: canvas, word: word) else { return nil }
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
        if title.effect == .single, words.indices.contains(word) {     // cada palabra entra con un pequeño salto
            scale *= 0.75 + 0.25 * ease(Double(max(local - words[word], 0)) / Double(ticksPerSecond) / 0.12)
        }
        var x = title.x, y = title.y
        if let s = follower?.shift(at: t) {
            x += s.x
            y += s.y
            scale *= s.scale
        }
        return (image, SIMD4(Float(x * canvas.width), Float(y * canvas.height + dy),
                             Float(image.size.width * scale), Float(image.size.height * scale)), Float(alpha))
    }
}

// MARK: Palabras

extension Title {
    /// Dónde está cada palabra del texto.
    static func wordRanges(_ text: String) -> [NSRange] {
        let all = text as NSString
        var found: [NSRange] = [], at = 0
        while at < all.length {
            let start = all.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: NSRange(location: at, length: all.length - at)).location
            guard start != NSNotFound else { break }
            let gap = all.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: start, length: all.length - start)).location
            let end = gap == NSNotFound ? all.length : gap
            found.append(NSRange(location: start, length: end - start))
            at = end
        }
        return found
    }

    /// Cuándo empieza cada palabra, desde el inicio del texto. Si se corrigió el texto y ya no coinciden, se reparten según su largo.
    func wordTimes() -> [Ticks] {
        let sizes = Self.wordRanges(text).map { $0.length + 1 }
        if let words, words.count == sizes.count { return words }
        let total = max(sizes.reduce(0, +), 1)
        var sum = 0
        return sizes.map { n in defer { sum += n }; return duration * Ticks(sum) / Ticks(total) }
    }
}

extension Project {
    /// Mueve los bordes de un texto; sus palabras se quedan donde se dicen.
    public mutating func trimTitle(_ id: UUID, startBy: Ticks = 0, endBy: Ticks = 0) {
        let frame = frame
        updateTitle(id) { t in
            let d = min(max(startBy, -t.at), t.duration - frame)
            t.at += d
            t.duration += endBy - d
            t.words = t.words.map { $0.map { $0 - d } }
        }
    }
}

extension Render {
    /// Tamaño de un texto en el lienzo, para dibujar su marco.
    public static func size(of title: Title, _ project: Project, _ library: Library) -> CGSize? {
        TitleImage.make(title, canvas: canvasSize(project, library.media))?.size
    }
}
