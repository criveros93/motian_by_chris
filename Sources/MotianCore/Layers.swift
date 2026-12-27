import AVFoundation
import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

// MARK: Capas

/// Una foto o un video encima del principal. Es un clip normal con posición propia en el tiempo,
/// así que sirven las mismas herramientas de color, movimiento, velocidad y sonido.
public struct Overlay: Codable, Equatable, Identifiable, Sendable {
    public var at: Ticks
    public var clip: TimelineClip
    public var follow: Follow?          // se mueve con algo que aparece en el video
    public var id: UUID { clip.id }
    init(at: Ticks, clip: TimelineClip) { self.at = at; self.clip = clip }
}

/// Reparte elementos que pueden coincidir en el tiempo en la menor cantidad de filas, respetando su orden de adelante hacia atrás.
public func stackedRows(_ items: [Range<Ticks>]) -> [Int] {
    var rows: [Int] = []
    for (i, r) in items.enumerated() {
        let under = (0..<i).filter { items[$0].overlaps(r) }.map { rows[$0] }
        rows.append((under.max() ?? -1) + 1)
    }
    return rows
}

extension Project {
    /// Las capas ya colocadas, de abajo hacia arriba.
    public func overlayLayout() -> [Placed] {
        overlays.map { o in
            let map = o.clip.timeMap(frame: frame)
            return Placed(clip: o.clip, start: o.at, length: map.length, overlap: 0, map: map)
        }
    }
    public func overlayRows() -> [Int] { stackedRows(overlayLayout().map { $0.start..<$0.end }) }

    public var allClips: [TimelineClip] { clips + overlays.map(\.clip) }
    public func overlay(_ id: UUID) -> Overlay? { overlays.first { $0.id == id } }
    public func placed(_ id: UUID) -> Placed? { (layout() + overlayLayout()).first { $0.clip.id == id } }

    /// Proyecto con solo ese clip, desde el instante cero.
    public func solo(_ clip: TimelineClip) -> Project {
        var p = self
        var clip = clip
        clip.transition = nil
        p.replaceClips([clip])
        p.replaceOverlays([])
        (p.titles, p.music) = ([], [])
        return p
    }

    @discardableResult
    public mutating func addOverlay(mediaID: UUID, at t: Ticks, place: Place = Place()) -> UUID? {
        guard var clip = newClip(mediaID) else { return nil }
        clip.place = place
        let t = min(max(0, snap(t)), max(0, duration - frame)), room = duration - t
        // Una foto dura lo que quepa; un video, hasta que acabe el principal.
        if let hold = clip.hold { clip.hold = max(frame, min(hold, room)) }
        else if clip.duration > room, room > 0 { clip.duration = room }
        addOverlay(Overlay(at: t, clip: clip))
        return clip.id
    }

    public mutating func moveOverlay(_ id: UUID, by d: Ticks) {
        let frame = frame
        updateOverlay(id) { $0.at = max(0, ($0.at + d + frame / 2) / frame * frame) }
    }

    /// Un lugar hacia delante o hacia atrás.
    public mutating func reorderOverlay(_ id: UUID, forward: Bool) {
        var all = overlays
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        let me = all[i].at..<(all[i].at + length(all[i].clip))
        // Saltar las que no coinciden con ella: moverse entre esas no cambia nada en pantalla.
        let others = forward ? Array(all.indices.suffix(from: i + 1)) : Array(all.indices.prefix(i).reversed())
        guard let j = others.first(where: { (all[$0].at..<(all[$0].at + length(all[$0].clip))).overlaps(me) }) else { return }
        let o = all.remove(at: i)
        all.insert(o, at: j)
        replaceOverlays(all)
    }

    /// Pasa un clip del video principal a una capa, en el mismo instante o, si el video quedó más corto, antes: siempre a la vista.
    public mutating func lift(_ id: UUID) {
        guard clips.count > 1, let p = layout().first(where: { $0.clip.id == id }) else { return }
        var clip = p.clip
        clip.transition = nil
        delete(id)
        addOverlay(Overlay(at: min(p.start, max(0, duration - p.length)), clip: clip))
    }

    /// Pasa una capa al video principal, en la unión más cercana.
    public mutating func lower(_ id: UUID) {
        guard let o = overlay(id) else { return }
        let index = layout().count { $0.start + $0.length / 2 < o.at }
        delete(id)
        var clip = o.clip
        clip.place = Place()
        clip.keys = []
        insertClip(clip, at: index)
    }
}

/// Lugares listos para una capa.
public enum LayerSpot: String, CaseIterable, Identifiable, Sendable {
    case topLeft, topRight, center, bottomLeft, bottomRight, full, leftHalf, rightHalf
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .center: "Center"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        case .full: "Full Screen"
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        }
    }
    public var symbol: String {
        switch self {
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .center: "rectangle.center.inset.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .full: "rectangle.fill"
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        }
    }

    /// Posición para una imagen de tamaño `media` en ese lienzo.
    public func place(_ media: CGSize, canvas: CGSize) -> Place {
        let fit = min(canvas.width / media.width, canvas.height / media.height)
        let size = CGSize(width: media.width * fit, height: media.height * fit)     // a escala 1
        let short = min(canvas.width, canvas.height), gap = short * 0.04
        // En las esquinas ocupa como mucho un 38 % del lado de cada eje.
        let small = min(canvas.width * 0.38 / size.width, canvas.height * 0.38 / size.height)
        let dx = (canvas.width / 2 - size.width * small / 2 - gap) / canvas.width
        let dy = (canvas.height / 2 - size.height * small / 2 - gap) / canvas.height
        switch self {
        case .topLeft: return Place(x: -dx, y: -dy, scale: small)
        case .topRight: return Place(x: dx, y: -dy, scale: small)
        case .bottomLeft: return Place(x: -dx, y: dy, scale: small)
        case .bottomRight: return Place(x: dx, y: dy, scale: small)
        case .center: return Place(scale: 0.5)
        case .full: return Place()
        case .leftHalf: return Place(x: -0.25, scale: min(1, canvas.width / 2 / size.width))
        case .rightHalf: return Place(x: 0.25, scale: min(1, canvas.width / 2 / size.width))
        }
    }
}

// MARK: Fotos

extension MediaRef {
    public var isPhoto: Bool { MediaRef.isPhoto(URL(fileURLWithPath: path)) }
    public static func isPhoto(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }
    public var isSticker: Bool { path.hasPrefix(Sticker.folder.path) }
}

/// Imagen fija lista para la GPU, con transparencia y versiones reducidas para que no centellee al achicarla.
struct Photo: @unchecked Sendable {
    let texture: MTLTexture
    let size: CGSize
    let hasAlpha: Bool

    init(url: URL) throws {
        let name = url.lastPathComponent
        // Más de 4K no se aprecia en un video y gastaría memoria.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 3840]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw MotianError.message("\(name): this image can't be opened") }
        hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        size = CGSize(width: image.width, height: image.height)
        texture = try Self.upload(image)
    }

    static func upload(_ image: CGImage) throws -> MTLTexture {
        let gpu = try Renderer.shared.get(), w = image.width, h = image.height
        let failed = MotianError.message("Not enough memory for this image")
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw failed }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        guard let texture = gpu.queue.device.makeTexture(descriptor: d), let data = context.data else { throw failed }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        if texture.mipmapLevelCount > 1, let cmd = gpu.queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        return texture
    }
}

/// AVFoundation solo sabe colocar videos: cada foto viaja sobre este video vacío y el motor dibuja la imagen en su lugar.
actor Carrier {
    static let shared = Carrier()
    private var making: [URL: Task<URL, Error>] = [:]

    func url() async throws -> URL {
        let url = Support.folder("Cache").appendingPathComponent("blank.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if let task = making[url] { return try await task.value }
        let task = Task { try await Self.make(url); return url }
        making[url] = task
        defer { making[url] = nil }
        return try await task.value
    }

    private static func make(_ url: URL) async throws {
        let temp = url.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: temp) }
        let failed = MotianError.message("Couldn't prepare the photo")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? failed }
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw failed }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer)!, 0, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for f in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30)) else { throw writer.error ?? failed }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failed }
        if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: temp, to: url) }
    }
}

// MARK: Stickers

/// Emojis como imagen. El nombre del archivo guarda el dibujo: si se borra, se rehace.
public enum Sticker {
    static var folder: URL { Support.folder("Stickers") }
    public static let all: [(String, [String])] = [
        ("Faces", ["😀", "😂", "🥹", "😍", "🤩", "😎", "🥳", "😭", "😱", "🤯", "😡", "🤔", "🙄", "😴", "🤫", "🥶"]),
        ("Hands & Hearts", ["👍", "👎", "👏", "🙌", "🙏", "💪", "👉", "👈", "👆", "👇", "✌️", "👋", "❤️", "💔", "💯", "🔥"]),
        ("Party & Symbols", ["🎉", "🎂", "🎁", "🎬", "🎵", "⭐️", "✨", "⚡️", "💥", "💫", "✅", "❌", "❗️", "❓", "⚠️", "🚨"]),
        ("Animals & Nature", ["🐶", "🐱", "🐾", "🦴", "🐻", "🦄", "🦋", "🌸", "🌈", "☀️", "🌙", "❄️", "🌊", "🌴", "🍀", "🌍"]),
        ("Things", ["🚀", "✈️", "🚗", "🏠", "📍", "📷", "📱", "💡", "💰", "🏆", "⚽️", "🎮", "☕️", "🍕", "🍔", "👑"]),
    ]

    public static func file(_ emoji: String) throws -> URL {
        let name = emoji.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "-")
        let url = folder.appendingPathComponent("\(name).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let side = 640
        guard let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw MotianError.message("Couldn't make the sticker") }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.current = previous }
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont(name: "Apple Color Emoji", size: 480) ?? .systemFont(ofSize: 480)])
        let size = text.size()
        text.draw(at: NSPoint(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2))
        guard let image = c.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw MotianError.message("Couldn't make the sticker") }
        try png.write(to: url, options: .atomic)
        return url
    }

    /// Rehace un sticker borrado a partir de su ruta.
    public static func restore(_ path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().lastPathComponent == "Stickers" else { return nil }
        let scalars = url.deletingPathExtension().lastPathComponent.split(separator: "-").compactMap { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init) }
        guard !scalars.isEmpty else { return nil }
        return try? file(String(String.UnicodeScalarView(scalars)))
    }
}
