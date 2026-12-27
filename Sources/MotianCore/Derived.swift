import AVFoundation

/// Lee un tramo de audio en estéreo a 48 kHz, intercalado. Lo que falte queda en silencio.
func readStereo(_ media: Media, _ span: Span) throws -> [Float] {
    guard let audio = media.audio else { return [Float](repeating: 0, count: Int(span.duration * 48_000 / ticksPerSecond) * 2) }
    return try readStereo(media.asset, audio.track, audio.range, from: media.videoStart + CMTime(ticks: span.start), length: span.duration)
}

func readStereo(_ asset: AVAsset, _ track: AVAssetTrack, _ limit: CMTimeRange, from: CMTime, length: Ticks) throws -> [Float] {
    let rate: Ticks = 48_000
    var result = [Float](repeating: 0, count: Int(length * rate / ticksPerSecond) * 2)
    let wanted = CMTimeRange(start: from, duration: CMTime(ticks: length)).intersection(limit)
    guard wanted.duration > .zero else { return result }
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = wanted
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Int(rate), AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the audio") }
    var at: Int?
    while let sample = output.copyNextSampleBuffer() {
        try Task.checkCancellation()
        guard let data = try sample.dataBuffer?.dataBytes() else { continue }
        if at == nil { at = Int(((sample.presentationTimeStamp - from).seconds * Double(rate)).rounded()) * 2 }
        data.withUnsafeBytes { raw in
            for v in raw.bindMemory(to: Float.self) {
                if at! >= 0, at! < result.count { result[at!] = v }
                at! += 1
            }
        }
    }
    if reader.status == .failed { throw reader.error ?? MotianError.message("The audio is damaged") }
    return result
}

/// Copia de un tramo que corre hacia atrás, con imagen y sonido.
public enum Reversed {
    public static func url(_ span: Span, media: Media) -> URL {
        Support.folder("Reversed").appendingPathComponent(cacheFile("reversa", span, media, "mov").lastPathComponent)
    }

    public static func generate(_ span: Span, media: Media, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (size, transform) = try await media.video.load(.naturalSize, .preferredTransform)
        let w = Int(size.width), h = Int(size.height), format = kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange
        let temp = url.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: temp) }
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: w, AVVideoHeightKey: h])
        video.transform = transform
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        var sound: [Float] = [], audio: AVAssetWriterInput?
        if media.audio != nil {
            sound = try readStereo(media, span)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audio = input
        }
        nonisolated(unsafe) let state = writer
        guard writer.startWriting() else { throw writer.error ?? MotianError.message("Couldn't write the file") }
        writer.startSession(atSourceTime: .zero)
        @Sendable func ready(_ input: AVAssetWriterInput) async throws {
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                if state.status == .failed { throw state.error ?? MotianError.message("Couldn't write the file") }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        // Imagen y sonido se escriben a la vez: el escritor los intercala y puede pedir cualquiera de los dos.
        let pcm = sound
        nonisolated(unsafe) let voice = audio, out = writer
        async let spoken: Void = {
            guard let voice else { return }
            let count = pcm.count / 2
            var at = 0
            while at < count {
                let n = min(4800, count - at)
                var piece = [Float](repeating: 0, count: n * 2)
                for i in 0..<n {
                    let from = (count - 1 - at - i) * 2
                    piece[i * 2] = pcm[from]
                    piece[i * 2 + 1] = pcm[from + 1]
                }
                try await ready(voice)
                guard voice.append(try Self.sample(piece, at: at)) else { throw out.error ?? MotianError.message("Couldn't write the file") }
                at += n
            }
            voice.markAsFinished()
        }()

        let origin = media.videoStart + CMTime(ticks: span.start), total = CMTime(ticks: span.duration)
        // Se lee por trozos desde el final; el tamaño del trozo cuida la memoria.
        let frames = min(max(400_000_000 / (w * h * 4), 6), 60)
        let chunk = CMTime(ticks: max(Ticks(Double(frames) / Double(max(media.fps, 1)) * Double(ticksPerSecond)), 1))
        var end = total, later = total
        while end > .zero {
            try Task.checkCancellation()
            let start = max(.zero, end - chunk)
            let reader = try AVAssetReader(asset: media.asset)
            reader.timeRange = CMTimeRange(start: origin + start, end: origin + end)
            let output = AVAssetReaderTrackOutput(track: media.video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? MotianError.message("Couldn't read the video") }
            var batch: [(CMTime, CVPixelBuffer)] = []
            while let sample = output.copyNextSampleBuffer() {
                let t = sample.presentationTimeStamp - origin
                // Un cuadro a caballo entre dos trozos solo se toma una vez.
                if let image = sample.imageBuffer, t < end, t >= start || start == .zero { batch.append((t, image)) }
            }
            if reader.status == .failed { throw reader.error ?? MotianError.message("Couldn't read the video") }
            for (t, image) in batch.reversed() where max(t, .zero) < later {
                try await ready(video)
                guard adaptor.append(image, withPresentationTime: total - later) else {
                    throw writer.error ?? MotianError.message("Couldn't write the file")
                }
                later = max(t, .zero)
            }
            end = start
            progress(1 - end.seconds / total.seconds)
        }
        video.markAsFinished()
        try await spoken
        writer.endSession(atSourceTime: total)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MotianError.message("Couldn't write the file") }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
    }

    private static func sample(_ pcm: [Float], at frame: Int) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        let count = pcm.count / 2, bytes = pcm.count * 4
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw MotianError.message("Not enough memory") }
        CMBlockBufferReplaceDataBytes(with: pcm, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw MotianError.message("Not enough memory") }
        return sample
    }
}

/// Separa la voz del ruido con el aislador de sonido de macOS.
public enum VoiceIsolation {
    public static func make(_ span: Span, media: Media, progress: @escaping @Sendable (Double) -> Void) async throws -> Song {
        guard media.audio != nil else { throw MotianError.message("This clip has no audio") }
        let file = cacheFile("voz", span, media, "caf")
        if !FileManager.default.fileExists(atPath: file.path) {
            let temp = file.deletingPathExtension().appendingPathExtension("\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await onOwnThread { stop in try render(try readStereo(media, span), temp, stop, progress) }
            try FileManager.default.moveItem(at: temp, to: file)
        }
        return try await Song(url: file)
    }

    /// Solo la voz de un tramo de una canción, en un archivo temporal que borra quien lo pide.
    static func vocals(_ song: Song, from start: Ticks, length: Ticks) async throws -> Song {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("motian-\(UUID().uuidString).caf")
        do {
            try await onOwnThread { stop in
                let range = CMTimeRange(start: song.offset, duration: CMTime(ticks: song.duration))
                let pcm = try readStereo(song.asset, song.track, range, from: song.offset + CMTime(ticks: start), length: length)
                try render(pcm, file, stop) { _ in }
            }
            return try await Song(url: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func render(_ pcm: [Float], _ url: URL, _ stop: Stop, _ progress: (Double) -> Void) throws {
        let count = pcm.count / 2
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        guard count > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { throw MotianError.message("Not enough memory") }
        input.frameLength = AVAudioFrameCount(count)
        for i in 0..<count {
            input.floatChannelData![0][i] = pcm[i * 2]
            input.floatChannelData![1][i] = pcm[i * 2 + 1]
        }
        let effect = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        engine.attach(effect)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
        AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0,
                              AudioUnitParameterValue(kAUSoundIsolationSoundType_HighQualityVoice), 0)
        try engine.start()
        defer { engine.stop() }
        player.scheduleBuffer(input)
        player.play()

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)
        else { throw MotianError.message("Not enough memory") }
        // El filtro entrega con retraso: se descarta el principio para no perder la sincronía.
        var skip = Int((effect.auAudioUnit.latency * 48_000).rounded()), written = 0, idle = 0
        while written < count {
            try stop.check()
            guard try engine.renderOffline(4096, to: out) == .success, out.frameLength > 0 else {
                idle += 1
                if idle > 100 { throw MotianError.message("Couldn't isolate the voice") }
                continue
            }
            idle = 0
            var from = 0, n = Int(out.frameLength)
            let drop = min(skip, n)
            skip -= drop
            from += drop
            n = min(n - drop, count - written)
            guard n > 0 else { continue }
            if from > 0 { for c in 0..<2 { memmove(out.floatChannelData![c], out.floatChannelData![c] + from, n * 4) } }
            out.frameLength = AVAudioFrameCount(n)
            try file.write(from: out)
            written += n
            progress(Double(written) / Double(count))
        }
    }
}

/// Sonido de un clip con velocidad variable, ya calculado: el tono acompaña a la velocidad, como en el cine.
/// No se usa el estirado de AVFoundation porque se bloquea con muchos cambios de velocidad seguidos.
struct RampAudio {
    let asset: AVURLAsset, track: AVAssetTrack
    private static let lock = NSLock()
    private nonisolated(unsafe) static var made: [(key: String, audio: RampAudio)] = []

    static func make(_ clip: TimelineClip, _ map: TimeMap, media: Media, voice: Song?) throws -> RampAudio? {
        guard voice != nil || media.audio != nil else { return nil }
        let points = (clip.ramp ?? []).map { "\($0.t):\($0.v)" }.joined(separator: ",")
        let key = "\(media.url.path)|\(voice?.url.path ?? "")|\(clip.start)|\(clip.duration)|\(clip.speed)|\(map.length)|\(points)"
        if let hit = lock.withLock({ made.first { $0.key == key } }) { return hit.audio }
        let pcm: [Float]
        if let voice, let ref = clip.voiceOnly {
            pcm = try readStereo(voice.asset, voice.track, CMTimeRange(start: voice.offset, duration: CMTime(ticks: voice.duration)),
                                 from: voice.offset + CMTime(ticks: clip.start - ref.start), length: clip.duration)
        } else {
            pcm = try readStereo(media, Span(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: 1))
        }
        let out = resample(pcm, map)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        guard out.count > 1, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(out.count / 2))
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<(out.count / 2) {
            buffer.floatChannelData![0][i] = out[i * 2]
            buffer.floatChannelData![1][i] = out[i * 2 + 1]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("motian-ramp-\(UUID().uuidString).caf")
        try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false], commonFormat: .pcmFormatFloat32, interleaved: false).write(from: buffer)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = asset.tracks(withMediaType: .audio).first else { return nil }
        let audio = RampAudio(asset: asset, track: track)
        lock.withLock {
            made.append((key, audio))
            // Los antiguos ya no se usan: solo se guardan los más recientes.
            if made.count > 60 { try? FileManager.default.removeItem(at: made.removeFirst().audio.asset.url) }
        }
        return audio
    }

    /// Lee `pcm` (estéreo) siguiendo el mapa de tiempo; al acelerar promedia, para no crear silbidos.
    static func resample(_ pcm: [Float], _ map: TimeMap) -> [Float] {
        let frames = pcm.count / 2, count = Int(map.length * 48_000 / ticksPerSecond), scale = 48_000 / Double(ticksPerSecond)
        guard frames > 1 else { return [Float](repeating: 0, count: count * 2) }
        var out = [Float](repeating: 0, count: count * 2), k = 1
        for i in 0..<count {
            let t = Double(i) / scale
            while k < map.local.count - 1, Double(map.local[k]) <= t { k += 1 }
            let a = Double(map.local[k - 1]), b = Double(map.local[k])
            let rate = Double(map.source[k] - map.source[k - 1]) / max(b - a, 1)
            let at = (Double(map.source[k - 1]) + (t - a) * rate) * scale
            let taps = max(1, Int(rate.rounded(.up)))
            for n in 0..<taps {
                let p = min(max(at + rate * (Double(n) / Double(taps)), 0), Double(frames - 1))
                let j = Int(p), f = Float(p - Double(j)), next = min(j + 1, frames - 1)
                for c in 0..<2 { out[i * 2 + c] += (pcm[j * 2 + c] + (pcm[next * 2 + c] - pcm[j * 2 + c]) * f) / Float(taps) }
            }
        }
        return out
    }
}
