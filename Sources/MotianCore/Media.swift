import AVFoundation

public enum MotianError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let m) = self { m } else { nil } }
}

public enum ColorKind: Int32, Sendable {
    case sdr = 0, appleLog, hlg
    public var name: String {
        switch self {
        case .sdr: "SDR"
        case .appleLog: "Apple Log"
        case .hlg: "HDR"
        }
    }
}

/// Un archivo de video original, ya analizado.
public struct Media: @unchecked Sendable {
    public let url: URL
    public let duration: Ticks
    public let size: CGSize
    public let fps: Float
    public let codec: String
    public let kind: ColorKind
    let asset: AVURLAsset
    let video: AVAssetTrack
    let videoStart: CMTime
    let audio: (track: AVAssetTrack, range: CMTimeRange)?
    let orientedToSource: CGAffineTransform
    let photo: Photo?
    public var hasAudio: Bool { audio != nil }
    public var isPhoto: Bool { photo != nil }

    /// `original`: si es una copia hecha por Motian, de ella se toma el tipo de color.
    public init(url: URL, copyOf original: Media? = nil) async throws {
        self.url = url
        let name = url.lastPathComponent
        photo = MediaRef.isPhoto(url) ? try Photo(url: url) : nil
        let file = photo == nil ? url : try await Carrier.shared.url()
        asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first
        else { throw MotianError.message("\(name): contains no video") }
        video = track
        let (formats, natural, transform, rate, range) = try await track.load(
            .formatDescriptions, .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
        fps = rate
        videoStart = range.start
        duration = range.duration.ticks
        if let a = try await asset.loadTracks(withMediaType: .audio).first {
            audio = (a, try await a.load(.timeRange))
        } else { audio = nil }
        guard let format = formats.first else { throw MotianError.message("\(name): unknown format") }

        let ext = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        codec = photo != nil ? "Photo" : ext["FormatName"] as? String ?? "Video"
        let log = ext["LogTransferFunction"] as? String
        let transfer = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String

        // Rechazar lo que aún no convertimos bien, en vez de mostrar colores falsos.
        let sub = format.mediaSubType.rawValue
        if sub == kCMVideoCodecType_AppleProResRAW || sub == kCMVideoCodecType_AppleProResRAWHQ {
            throw MotianError.message("\(name): ProRes RAW isn't supported yet")
        }
        if let original {
            kind = original.kind
        } else if log == "com.apple.rec2020.apple-log" {
            kind = .appleLog
        } else if let log {
            throw MotianError.message("\(name): this Log profile isn't supported yet (\(log))")
        } else if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String {
            kind = .hlg
        } else if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String {
            throw MotianError.message("\(name): PQ HDR isn't supported yet")
        } else {
            kind = .sdr
        }

        if let photo {
            size = photo.size
            orientedToSource = .identity
            return
        }
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        size = box.size
        orientedToSource = transform
            .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY)).inverted()
    }

    public func reference() -> MediaRef {
        MediaRef(path: url.path, bookmark: try? url.bookmarkData(), duration: duration)
    }

    /// Miniaturas repartidas por todo el video, ya con el color corregido.
    public func thumbnails(count: Int) async throws -> [CGImage] {
        var project = Project()
        let ref = reference()
        project.media = [ref]
        guard project.insert(mediaID: ref.id, sourceFPS: fps) != nil else { return [] }
        let render = try Render(project: project, library: Library(media: [ref.id: self]))
        let gen = AVAssetImageGenerator(asset: render.composition)
        gen.videoComposition = render.video
        gen.maximumSize = CGSize(width: 240, height: 160)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let step = project.duration / Ticks(count)
        var images: [CGImage] = []
        for await result in gen.images(for: (0..<count).map { CMTime(ticks: step * Ticks($0) + step / 2) }) {
            if let image = try? result.image { images.append(image) }
        }
        return images
    }

    /// Un cuadro del video con el efecto dado, para la galería.
    public func preview(effect id: String?, at t: Ticks) async throws -> CGImage {
        var project = Project()
        let ref = reference()
        project.media = [ref]
        guard let clip = project.insert(mediaID: ref.id, sourceFPS: fps) else { throw MotianError.message("The video is empty") }
        if let id { project.update(clip) { $0.look.toggle(id) } }
        let render = try Render(project: project, library: Library(media: [ref.id: self]))
        let gen = AVAssetImageGenerator(asset: render.composition)
        gen.videoComposition = render.video
        gen.maximumSize = CGSize(width: 200, height: 200)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 4)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 4)
        return try await gen.image(at: CMTime(ticks: min(t, project.duration - project.frame))).image
    }
}
