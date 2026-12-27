import AVFoundation
import CoreImage
import Vision

/// Sujeto separado del fondo, sin pantalla verde.
public struct Cutout: Codable, Equatable, Sendable {
    public enum Target: Int, CaseIterable, Identifiable, Sendable {
        case auto = 0, people, anything
        public var id: Int { rawValue }
        public var name: String {
            switch self {
            case .auto: "Automatic"
            case .people: "People"
            case .anything: "Animals & Objects"
            }
        }
    }
    public var span: Span               // tramo ya analizado; `factor` guarda qué se buscó
    public var softness: Double = 0.35
    public var shift: Double = 0        // -1 recorta más, 1 deja más
    /// Verdadero: se ve toda la imagen, pero los efectos solo van en el sujeto (o en el fondo, si se invierte).
    public var onlyLook = false
    public var invert = false
    public init(span: Span) { self.span = span }
    public var target: Target { Target(rawValue: span.factor) ?? .auto }
}

/// Lee un tramo tal como se ve (derecho y con su color), en tamaño reducido y con los tiempos del original.
enum Frames {
    static func read(_ media: Media, from start: Ticks, length: Ticks, side: CGFloat,
                     _ body: @escaping (CVPixelBuffer, Ticks) throws -> Void) async throws {
        var project = Project()
        let ref = media.reference()
        project.media = [ref]
        guard project.insert(mediaID: ref.id, sourceFPS: media.fps) != nil else { throw MotianError.message("The video is empty") }
        let render = try Render(project: project, library: Library(media: [ref.id: media]))
        let look = render.video.mutableCopy() as! AVMutableVideoComposition
        let k = min(1, side / max(media.size.width, media.size.height))
        look.renderSize = CGSize(width: max(16, (media.size.width * k / 2).rounded() * 2), height: max(16, (media.size.height * k / 2).rounded() * 2))
        // Un resultado por cada cuadro del original, justo en su instante.
        look.sourceTrackIDForFrameTiming = 1
        let reader = try AVAssetReader(asset: render.composition)
        let total = project.duration, from = min(max(0, start), max(0, total - project.frame))
        reader.timeRange = CMTimeRange(start: CMTime(ticks: from), duration: CMTime(ticks: min(length, total - from)))
        let tracks = try await render.composition.loadTracks(withMediaType: .video)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
        output.videoComposition = look
        output.alwaysCopiesSampleData = false
        reader.add(output)
        try await onOwnThread { stop in
            guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the video") }
            defer { reader.cancelReading() }
            while let sample = output.copyNextSampleBuffer() {
                try stop.check()
                guard let image = sample.imageBuffer else { continue }
                try autoreleasepool { try body(image, sample.presentationTimeStamp.ticks) }
            }
            if reader.status == .failed { throw reader.error ?? MotianError.message("Couldn't read the video") }
        }
    }

    /// Un solo cuadro, derecho y con su color.
    static func one(_ media: Media, at t: Ticks, side: CGFloat) async throws -> CVPixelBuffer {
        var found: CVPixelBuffer?
        struct Done: Error {}
        do {
            try await read(media, from: t, length: ticksPerSecond / 5, side: side) { image, _ in
                found = image
                throw Done()
            }
        } catch is Done {}
        guard let found else { throw MotianError.message("Couldn't read the video") }
        return found
    }
}

/// Video en blanco y negro con la silueta del sujeto: blanco lo que se queda.
public enum Matte {
    public static func make(_ span: Span, media: Media, progress: @escaping @Sendable (Double) -> Void) async throws -> SmoothVideo {
        let file = cacheFile("silueta", span, media, "mov")
        if !FileManager.default.fileExists(atPath: file.path) {
            let temp = file.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: temp) }
            let work = Task.detached(priority: .userInitiated) { try await generate(span, media, temp, progress) }
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try FileManager.default.moveItem(at: temp, to: file)
        }
        return try await SmoothVideo(url: file)
    }

    private static func generate(_ span: Span, _ media: Media, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        var people = span.factor == Cutout.Target.people.rawValue
        if span.factor == Cutout.Target.auto.rawValue {
            // Personas en la mayoría de unas pocas muestras; si no, lo que destaque (mascotas, objetos).
            var hits = 0
            let n = media.isPhoto ? 1 : 5
            for i in 0..<n {
                let image = try await Frames.one(media, at: span.start + span.duration * Ticks(2 * i + 1) / Ticks(2 * n), side: 640)
                let request = VNDetectHumanRectanglesRequest()
                request.upperBodyOnly = true
                try? VNImageRequestHandler(cvPixelBuffer: image).perform([request])
                if request.results?.contains(where: { $0.confidence > 0.5 && $0.boundingBox.height > 0.12 }) == true { hits += 1 }
            }
            people = hits * 2 > n
        }
        let k = min(1, 1024 / max(media.size.width, media.size.height))
        let w = max(64, Int(media.size.width * k / 2) * 2), h = max(64, Int(media.size.height * k / 2) * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422LT, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
        writer.add(input)
        let failed = MotianError.message("Couldn't write the file")
        guard writer.startWriting() else { throw writer.error ?? failed }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
        let box = CGRect(x: 0, y: 0, width: w, height: h), sequence = VNSequenceRequestHandler()
        // El mismo pedido para todos los cuadros: así Vision mantiene estable la silueta.
        let person = VNGeneratePersonSegmentationRequest()
        person.qualityLevel = .accurate
        person.outputPixelFormat = kCVPixelFormatType_OneComponent8
        var last: Ticks = -1, found = 0, count = 0
        try await Frames.read(media, from: span.start, length: span.duration, side: 1024) { image, t in
            var mask: CVPixelBuffer?
            if people {
                try sequence.perform([person], on: image)
                mask = person.results?.first?.pixelBuffer
            } else {
                let handler = VNImageRequestHandler(cvPixelBuffer: image), request = VNGenerateForegroundInstanceMaskRequest()
                try handler.perform([request])
                if let r = request.results?.first { mask = try r.generateScaledMaskForImage(forInstances: r.allInstances, from: handler) }
            }
            var out: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { throw failed }
            var picture = CIImage(color: .black).cropped(to: box)
            if let mask {
                let raw = CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()])
                let fitted = raw.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / raw.extent.width, y: CGFloat(h) / raw.extent.height))
                // La máscara llega en un solo canal: se copia a los tres.
                picture = fitted.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).composited(over: picture)
                found += 1
            }
            context.render(picture, to: out, bounds: box, colorSpace: nil)
            let at = max(0, t - span.start)
            guard at > last else { return }
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? failed }
                usleep(1000)
            }
            guard adaptor.append(out, withPresentationTime: CMTime(ticks: at)) else { throw writer.error ?? failed }
            last = at
            count += 1
            progress(min(1, Double(at) / Double(max(span.duration, 1))))
        }
        guard found > 0, count > 0 else {
            writer.cancelWriting()
            throw MotianError.message("No clear subject found. Try choosing what to look for.")
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(ticks: max(span.duration, last + 1)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failed }
    }
}
