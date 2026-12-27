import AVFoundation
import CryptoKit
import VideoToolbox

/// El nombre depende del original y del tramo, así que se reutiliza entre sesiones.
func cacheFile(_ kind: String, _ ref: Span, _ media: Media, _ type: String) -> URL {
    let modified = (try? media.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let key = "\(media.url.path)|\(modified?.timeIntervalSince1970 ?? 0)|\(ref.start)|\(ref.duration)|\(ref.factor)|1"
    let name = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    let dir = URL.cachesDirectory.appendingPathComponent("Motian")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("\(kind)-\(name).\(type)")
}

/// Copia de un tramo con cuadros intermedios generados por el Mac, para cámara lenta fluida.
public struct SmoothVideo: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack

    public init(url: URL) async throws {
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let t = try await asset.loadTracks(withMediaType: .video).first
        else { throw MotianError.message("The smoothed file is damaged") }
        track = t
    }

    public static func cacheURL(_ ref: SmoothRef, media: Media) -> URL { cacheFile("suave", ref, media, "mov") }

    public static func generate(_ ref: SmoothRef, media: Media, to url: URL,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let gpu = try Renderer.shared.get()
        let source = TextureSource(gpu.queue.device)
        let size = try await media.video.load(.naturalSize)
        let w = Int(size.width), h = Int(size.height)
        guard VTFrameRateConversionConfiguration.isSupported, let config = VTFrameRateConversionConfiguration(
            frameWidth: w, frameHeight: h, usePrecomputedFlow: false, qualityPrioritization: .normal,
            revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw MotianError.message("This Mac can't smooth videos of this size") }
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        let format = kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange
        let reader = try AVAssetReader(asset: media.asset)
        reader.timeRange = CMTimeRange(start: media.videoStart + CMTime(ticks: ref.start), duration: CMTime(ticks: ref.duration))
        let output = AVAssetReaderTrackOutput(track: media.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferMetalCompatibilityKey as String: true])
        output.alwaysCopiesSampleData = false
        reader.add(output)

        let temp = url.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: temp) }
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h, kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        writer.add(input)
        guard reader.startReading(), writer.startWriting()
        else { throw reader.error ?? writer.error ?? MotianError.message("Couldn't prepare smoothing") }
        writer.startSession(atSourceTime: .zero)

        var wide: Int32 = media.kind == .sdr ? 0 : 1
        func buffer(_ type: OSType) throws -> CVPixelBuffer {
            var b: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, type, [
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &b)
            guard let b else { throw MotianError.message("Not enough memory") }
            return b
        }
        func convert(_ name: String, _ make: () throws -> [(CVMetalTexture, MTLTexture)], _ grid: (Int, Int)) async throws {
            let textures = try make()
            guard let cmd = gpu.queue.makeCommandBuffer() else { throw MotianError.message("The GPU didn't respond") }
            try gpu.run(name, cmd, textures.map(\.1), size: grid) { $0.setBytes(&wide, length: 4, index: 0) }
            cmd.commit()
            await cmd.completed()
            withExtendedLifetime(textures) {}
            if let error = cmd.error { throw error }
        }
        func append(_ b: CVPixelBuffer, _ t: CMTime, tags: CVPixelBuffer) async throws {
            CVBufferPropagateAttachments(tags, b)
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                if writer.status == .failed { throw writer.error ?? MotianError.message("Couldn't write the file") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard adaptor.append(b, withPresentationTime: t) else {
                throw writer.error ?? MotianError.message("Couldn't write the file")
            }
        }

        var last: (yuv: CVPixelBuffer, rgb: CVPixelBuffer, time: CMTime)?
        var first = true
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let yuv = sample.imageBuffer else { continue }
            let time = max(sample.presentationTimeStamp - reader.timeRange.start, .zero)
            let rgb = try buffer(kCVPixelFormatType_64RGBAHalf)
            try await convert("toRGB", {
                [try source.make(yuv, plane: 0, .r16Unorm), try source.make(yuv, plane: 1, .rg16Unorm),
                 try source.make(rgb, .rgba16Float, write: true)]
            }, (w, h))
            if let last {
                let phases = (1..<ref.factor).map { Float($0) / Float(ref.factor) }
                let made = try phases.map { _ in try buffer(kCVPixelFormatType_64RGBAHalf) }
                let step = time - last.time
                let times = phases.map { last.time + CMTimeMultiplyByFloat64(step, multiplier: Float64($0)) }
                guard let a = VTFrameProcessorFrame(buffer: last.rgb, presentationTimeStamp: last.time),
                      let b = VTFrameProcessorFrame(buffer: rgb, presentationTimeStamp: time),
                      let parameters = VTFrameRateConversionParameters(
                        sourceFrame: a, nextFrame: b, opticalFlow: nil, interpolationPhase: phases,
                        submissionMode: first ? .random : .sequential,
                        destinationFrames: zip(made, times).compactMap { VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: $1) })
                else { throw MotianError.message("Couldn't generate the frames") }
                try await processor.process(parameters: parameters)
                first = false
                for (image, t) in zip(made, times) {
                    let out = try buffer(format)
                    try await convert("toYUV", {
                        [try source.make(image, .rgba16Float), try source.make(out, plane: 0, .r16Unorm, write: true),
                         try source.make(out, plane: 1, .rg16Unorm, write: true)]
                    }, (w / 2, h))
                    try await append(out, t, tags: yuv)
                }
            }
            try await append(yuv, time, tags: yuv)
            last = (yuv, rgb, time)
            progress(min(1, time.seconds / max(0.01, reader.timeRange.duration.seconds)))
        }
        if reader.status == .failed { throw reader.error ?? MotianError.message("Couldn't read the video") }
        input.markAsFinished()
        writer.endSession(atSourceTime: reader.timeRange.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MotianError.message("Couldn't write the file") }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
    }
}
