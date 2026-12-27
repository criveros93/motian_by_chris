import AVFoundation

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case hevc = "HEVC (Smaller File)", prores = "ProRes 422 (Best Quality)"
    public var id: String { rawValue }
    var preset: String {
        self == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetAppleProRes422LPCM
    }
}

/// Los archivos ya cargados que usa un proyecto.
public struct Library: Sendable {
    public var media: [UUID: Media]
    public var songs: [UUID: Song]              // por id del archivo
    public var smooth: [SmoothRef: SmoothVideo]
    public var steady: [SmoothRef: SteadyPath] = [:]
    public var voices: [SmoothRef: Song] = [:]          // audio con la voz ya separada
    public var speech: [UUID: [Range<Ticks>]] = [:]     // dónde se habla en cada video, para bajar la música
    public init(media: [UUID: Media] = [:], songs: [UUID: Song] = [:], smooth: [SmoothRef: SmoothVideo] = [:]) {
        self.media = media
        self.songs = songs
        self.smooth = smooth
    }
}

/// Convierte un proyecto en algo que AVFoundation puede reproducir y exportar.
public struct Render: @unchecked Sendable {
    public let composition: AVComposition
    public let video: AVVideoComposition
    public let audio: AVAudioMix
    private let sources: [URL]
    private let live: AVVideoComposition

    /// Separación entre las copias de la estela.
    static let echoStep = ticksPerSecond / 15
    private static let missing = MotianError.message("A project file is missing")

    public init(project: Project, library: Library) throws {
        let comp = AVMutableComposition()
        let layout = project.layout()
        // Los clips se alternan entre dos pistas para poder solaparse en las transiciones.
        var tracks: [CMPersistentTrackID: AVMutableCompositionTrack] = [:]
        func track(_ type: AVMediaType, _ id: CMPersistentTrackID) throws -> AVMutableCompositionTrack {
            if let t = tracks[id] { return t }
            guard let t = comp.addMutableTrack(withMediaType: type, preferredTrackID: id)
            else { throw MotianError.message("Couldn't create the track") }
            tracks[id] = t
            return t
        }
        for (i, placed) in layout.enumerated() {
            let clip = placed.clip
            guard let m = library.media[clip.mediaID] else { throw Self.missing }
            let lane = CMPersistentTrackID(i % 2)
            /// Coloca el tramo del clip siguiendo su mapa de tiempo. `base`: dónde empieza el clip en `source`.
            func lay(_ source: AVAssetTrack, base: CMTime, limit: CMTimeRange, into target: AVMutableCompositionTrack,
                     delay: Ticks = 0) throws {
                let map = placed.map
                for i in 1..<map.local.count {
                    var (a, b) = (map.source[i - 1], map.source[i]), (from, to) = (map.local[i - 1], map.local[i])
                    if clip.isFrozen { b = clip.duration }
                    if to > placed.length - delay {
                        guard from < placed.length - delay else { break }
                        if !clip.isFrozen { b = map.source(at: placed.length - delay) }
                        to = placed.length - delay
                    }
                    guard b > a, to > from else { continue }
                    let wanted = CMTimeRange(start: base + CMTime(ticks: a), duration: CMTime(ticks: b - a))
                    let part = wanted.intersection(limit)
                    guard part.duration > .zero else { continue }
                    let rate = Double(b - a) / Double(to - from)
                    let lead = Ticks((Double((part.start - wanted.start).ticks) / rate).rounded())
                    // Lo que falta en el original por redondeo se estira, para no dejar huecos.
                    let missing = Double((wanted.end - part.end).ticks) / rate
                    let length = missing < Double(project.frame) && target.mediaType == .video ? to - from - lead
                        : min(Ticks((Double(part.duration.ticks) / rate).rounded()), to - from - lead)
                    guard length > 0 else { continue }
                    from += lead
                    let at = CMTime(ticks: placed.start + delay + from)
                    try target.insertTimeRange(part, of: source, at: at)
                    if part.duration.ticks != length {
                        target.scaleTimeRange(CMTimeRange(start: at, duration: part.duration), toDuration: CMTime(ticks: length))
                    }
                }
            }
            let entry = CMTime(ticks: clip.start)
            let whole = CMTimeRange(start: m.videoStart, duration: CMTime(ticks: m.duration))
            var picture = m.video, base = m.videoStart + entry, limit = whole
            if !clip.isFrozen, clip.isSmooth, let ref = clip.smooth, let s = library.smooth[ref] {
                picture = s.track
                base = CMTime(ticks: clip.start - ref.start)
                limit = CMTimeRange(start: .zero, duration: CMTime(ticks: ref.duration))
            }
            try lay(picture, base: base, limit: limit, into: track(.video, 1 + lane))
            if clip.look.hasEcho, !clip.isFrozen {
                for n in 1...3 where Ticks(n) * Self.echoStep < placed.length {
                    try lay(picture, base: base, limit: limit, into: track(.video, Self.echoTrack(n, lane)), delay: Ticks(n) * Self.echoStep)
                }
            }
            if clip.backdrop.kind == .video, let id = clip.backdrop.mediaID {
                guard let v = library.media[id] else { throw Self.missing }
                let target = try track(.video, 5 + lane)
                var at: Ticks = 0
                while at < placed.length {
                    let part = min(v.duration, placed.length - at)
                    guard part > 0 else { break }
                    try target.insertTimeRange(CMTimeRange(start: v.videoStart, duration: CMTime(ticks: part)), of: v.video,
                                               at: CMTime(ticks: placed.start + at))
                    at += part
                }
            }
            if !clip.isFrozen {
                let voice = clip.isVoiceOnly ? clip.voiceOnly.flatMap { library.voices[$0] } : nil
                if clip.ramp != nil {
                    if let sound = try RampAudio.make(clip, placed.map, media: m, voice: voice) {
                        try track(.audio, 3 + lane).insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(ticks: placed.length)),
                                                                    of: sound.track, at: CMTime(ticks: placed.start))
                    }
                } else if let voice, let ref = clip.voiceOnly {
                    try lay(voice.track, base: voice.offset + CMTime(ticks: clip.start - ref.start),
                            limit: CMTimeRange(start: voice.offset, duration: CMTime(ticks: voice.duration)), into: track(.audio, 3 + lane))
                } else if let audio = m.audio {
                    try lay(audio.track, base: m.videoStart + entry, limit: audio.range, into: track(.audio, 3 + lane))
                }
            }
        }
        let total = layout.last?.end ?? 0
        for (n, song) in project.music.enumerated() where song.at < total {
            guard let s = library.songs[song.file.id] else { throw Self.missing }
            let length = min(song.duration, total - song.at, s.duration - song.start)
            guard length > 0 else { continue }
            try track(.audio, 1000 + CMPersistentTrackID(n)).insertTimeRange(
                CMTimeRange(start: s.offset + CMTime(ticks: song.start), duration: CMTime(ticks: length)),
                of: s.track, at: CMTime(ticks: song.at))
        }
        composition = comp.copy() as! AVComposition
        video = try Self.videoComposition(project, library)
        live = try Self.videoComposition(project, library, live: true)
        audio = Self.audioMix(project, library)
        sources = library.media.values.map(\.url) + library.songs.values.map(\.url)
    }

    static func echoTrack(_ n: Int, _ lane: CMPersistentTrackID) -> CMPersistentTrackID { 200 + CMPersistentTrackID(n) * 10 + lane }

    /// Color, encuadre, textos y volumen se pueden cambiar sin rehacer los cortes.
    public static func refresh(_ item: AVPlayerItem, project: Project, library: Library) throws {
        item.videoComposition = try videoComposition(project, library, live: true)
        item.audioMix = audioMix(project, library)
    }

    private static func audioMix(_ project: Project, _ library: Library) -> AVAudioMix {
        var inputs: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        func input(_ id: CMPersistentTrackID) -> AVMutableAudioMixInputParameters {
            if let p = inputs[id] { return p }
            let p = AVMutableAudioMixInputParameters()
            p.trackID = id
            inputs[id] = p
            return p
        }
        /// Volumen que cambia en línea recta entre los instantes dados.
        func automate(_ p: AVMutableAudioMixInputParameters, _ start: Ticks, _ end: Ticks, at marks: [Ticks], _ value: (Ticks) -> Float) {
            let times = ([start, end] + marks.filter { $0 > start && $0 < end }).sorted()
            for (a, b) in zip(times, times.dropFirst()) where b > a {
                let from = value(a), to = value(b)
                if abs(from - to) < 0.0005 { p.setVolume(from, at: CMTime(ticks: a)) }
                else {
                    p.setVolumeRamp(fromStartVolume: from, toEndVolume: to,
                                    timeRange: CMTimeRange(start: CMTime(ticks: a), duration: CMTime(ticks: b - a)))
                }
            }
        }
        func fades(_ start: Ticks, _ end: Ticks, _ fadeIn: Ticks, _ fadeOut: Ticks) -> (marks: [Ticks], gain: (Ticks) -> Float) {
            let a = min(max(fadeIn, 0), end - start), b = min(max(fadeOut, 0), end - start - a)
            return ([start + a, end - b], { t in
                min(a > 0 ? Float(t - start) / Float(a) : 1, b > 0 ? Float(end - t) / Float(b) : 1, 1)
            })
        }
        let layout = project.layout()
        for (i, placed) in layout.enumerated() where !placed.clip.isFrozen {
            let next = i + 1 < layout.count ? layout[i + 1].overlap : 0
            let f = fades(placed.start, placed.end, max(placed.overlap, placed.clip.fadeIn), max(next, placed.clip.fadeOut))
            automate(input(3 + CMPersistentTrackID(i % 2)), placed.start, placed.end, at: f.marks) { placed.clip.volume * f.gain($0) }
        }
        let byTrack = Dictionary(grouping: layout.enumerated().filter { !$0.element.clip.isFrozen }) {
            3 + CMPersistentTrackID($0.offset % 2)
        }
        for (id, parts) in byTrack {
            guard parts.contains(where: { $0.element.clip.sound != Sound() }) else { continue }
            input(id).audioTapProcessor = SoundTap.make(parts.map { ($0.element.start, $0.element.end, $0.element.clip.sound) })
        }

        let total = layout.last?.end ?? 0
        let talk = talking(layout, library)
        let attack = ticksPerSecond / 4, release = ticksPerSecond / 2
        for (n, song) in project.music.enumerated() where song.at < total {
            let end = min(song.at + song.duration, total), f = fades(song.at, end, song.fadeIn, song.fadeOut)
            let duck = min(max(song.duck ?? 0, 0), 1)
            let marks = duck > 0 ? talk.flatMap { [$0.lowerBound - attack, $0.lowerBound, $0.upperBound, $0.upperBound + release] } : []
            automate(input(1000 + CMPersistentTrackID(n)), song.at, end, at: f.marks + marks) { t in
                var level: Float = 0
                if duck > 0 {
                    for r in talk where t > r.lowerBound - attack && t < r.upperBound + release {
                        level = max(level, t < r.lowerBound ? Float(t - r.lowerBound + attack) / Float(attack)
                                    : t > r.upperBound ? 1 - Float(t - r.upperBound) / Float(release) : 1)
                    }
                }
                return song.volume * f.gain(t) * (1 - duck * level)
            }
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(inputs.values)
        return mix
    }

    /// Cuándo se habla, en tiempo de la línea. Las pausas cortas se unen para que la música no suba y baje.
    static func talking(_ layout: [Placed], _ library: Library) -> [Range<Ticks>] {
        var found: [Range<Ticks>] = []
        for p in layout where !p.clip.isFrozen && p.clip.volume > 0 {
            for r in library.speech[p.clip.mediaID] ?? [] {
                let a = max(r.lowerBound, p.clip.start), b = min(r.upperBound, p.clip.start + p.clip.duration)
                if b > a { found.append(p.time(ofKey: a)..<max(p.time(ofKey: b), p.time(ofKey: a) + 1)) }
            }
        }
        var merged: [Range<Ticks>] = []
        for r in found.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound - last.upperBound < ticksPerSecond {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
        return merged
    }

    private static func videoComposition(_ project: Project, _ library: Library, live: Bool = false) throws -> AVVideoComposition {
        let size = canvasSize(project, library.media)
        let comp = AVMutableVideoComposition()
        comp.customVideoCompositorClass = LookCompositor.self
        comp.renderSize = size
        comp.frameDuration = CMTime(ticks: project.frame)
        // Sin esto, un solo clip HDR haría que toda la exportación saliera marcada como HDR.
        comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let titles = project.titles.compactMap { t in TitleImage.make(t, canvas: size).map { TitleSpec(title: t, image: $0) } }
        let layout = project.layout()
        let layers = try layout.enumerated().map { i, placed in
            guard let m = library.media[placed.clip.mediaID] else { throw missing }
            let clip = placed.clip, lane = CMPersistentTrackID(i % 2)
            var layer = LayerSpec(trackID: lane + 1, recipe: clip.look.parameters, kind: m.kind, orientedToSource: m.orientedToSource,
                                  mediaSize: m.size, canvas: size, placed: placed)
            if clip.look.hasEcho, !clip.isFrozen {
                layer.echoes = (1...3).filter { Ticks($0) * echoStep < placed.length }.map { echoTrack($0, lane) }
            }
            if clip.isSteady, let ref = clip.steady { layer.steady = library.steady[ref]?.tuned(clip) }
            layer.lut = clip.look.lut.flatMap { LUT.texture($0.file) }
            layer.curves = clip.look.curves?.table
            if clip.backdrop.kind == .video, let v = clip.backdrop.mediaID.flatMap({ library.media[$0] }) {
                layer.behind = BackdropVideo(trackID: 5 + lane, kind: v.kind, orientedToSource: v.orientedToSource, mediaSize: v.size)
            }
            return layer
        }
        var segments: [SegmentInstruction] = []
        for (i, placed) in layout.enumerated() {
            if placed.overlap > 0 {
                segments.append(SegmentInstruction(start: placed.start, length: placed.overlap, layers: [layers[i - 1], layers[i]],
                                                   transition: placed.clip.transition?.kind ?? .dissolve, titles: titles, live: live))
            }
            let from = placed.start + placed.overlap
            let to = i + 1 < layout.count ? layout[i + 1].start : placed.end
            segments.append(SegmentInstruction(start: from, length: to - from, layers: [layers[i]], titles: titles, live: live))
        }
        comp.instructions = segments
        return comp
    }

    /// Tamaño final; nil si no hay clips.
    public static func canvasSize(_ project: Project, _ library: Library) -> CGSize? {
        project.clips.isEmpty ? nil : canvasSize(project, library.media)
    }

    static func canvasSize(_ project: Project, _ media: [UUID: Media]) -> CGSize {
        let first = project.clips.first.flatMap { media[$0.mediaID]?.size } ?? CGSize(width: 1920, height: 1080)
        let short = min(first.width, first.height)
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        switch project.canvas {
        case .auto: return CGSize(width: even(first.width), height: even(first.height))
        case .vertical: return CGSize(width: even(short), height: even(short * 16 / 9))
        case .horizontal: return CGSize(width: even(short * 16 / 9), height: even(short))
        case .square: return CGSize(width: even(short), height: even(short))
        }
    }

    public func playerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = live
        item.audioMix = audio
        item.audioTimePitchAlgorithm = .spectral
        return item
    }

    public func frame(at t: Ticks) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: composition)
        gen.videoComposition = video
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try await gen.image(at: CMTime(ticks: t)).image
    }

    /// Escribe a un archivo temporal y solo reemplaza el destino si todo salió bien.
    public func export(to output: URL, format: ExportFormat,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        func real(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() }
        guard !sources.contains(where: { real($0) == real(output) })
        else { throw MotianError.message("You can't export over one of your original files") }
        guard let session = AVAssetExportSession(asset: composition, presetName: format.preset)
        else { throw MotianError.message("This Mac can't export in that format") }
        session.videoComposition = video
        session.audioMix = audio
        session.audioTimePitchAlgorithm = .spectral

        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                             appropriateFor: output, create: true)
        defer { try? fm.removeItem(at: dir) }
        let temp = dir.appendingPathComponent("export.mov")
        let watcher = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        try await session.export(to: temp, as: .mov)
        if fm.fileExists(atPath: output.path) {
            _ = try fm.replaceItemAt(output, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: output)
        }
    }
}
