import AVFoundation

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case hevc = "HEVC (Smaller File)", prores = "ProRes 422 (Best Quality)"
    public var id: String { rawValue }
    var preset: String {
        self == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetAppleProRes422LPCM
    }
}

/// Tamaño del archivo final, medido en el lado corto.
public enum ExportSize: Int, CaseIterable, Identifiable, Sendable {
    case original = 0, uhd = 2160, fullHD = 1080, hd = 720
    public var id: Int { rawValue }
    public var name: String {
        switch self {
        case .original: "Original Size"
        case .uhd: "4K"
        case .fullHD: "1080p"
        case .hd: "720p"
        }
    }
    public func size(_ canvas: CGSize) -> CGSize {
        guard self != .original else { return canvas }
        let k = CGFloat(rawValue) / min(canvas.width, canvas.height)
        return CGSize(width: (canvas.width * k / 2).rounded() * 2, height: (canvas.height * k / 2).rounded() * 2)
    }
}

/// Los archivos ya cargados que usa un proyecto.
public struct Library: Sendable {
    public var media: [UUID: Media]
    public var songs: [UUID: Song]              // por id del archivo
    public var smooth: [SmoothRef: SmoothVideo]
    public var steady: [SmoothRef: SteadyPath] = [:]
    public var voices: [SmoothRef: Song] = [:]          // audio con la voz ya separada
    public var mattes: [SmoothRef: SmoothVideo] = [:]     // silueta del sujeto
    public var speech: [UUID: [Range<Ticks>]] = [:]     // dónde se habla en cada video, para bajar la música
    public init(media: [UUID: Media] = [:], songs: [UUID: Song] = [:], smooth: [SmoothRef: SmoothVideo] = [:]) {
        self.media = media
        self.songs = songs
        self.smooth = smooth
    }
}

/// Pistas propias de cada clip. Los principales se alternan entre dos carriles; cada fila de capas tiene el suyo.
struct Lane {
    let video, audio, backdrop, matte: CMPersistentTrackID
    private let echoBase: CMPersistentTrackID, echoGap: CMPersistentTrackID
    init(main i: Int) {
        let n = CMPersistentTrackID(i % 2)
        (video, audio, backdrop, matte, echoBase, echoGap) = (1 + n, 3 + n, 5 + n, 7 + n, 200 + n, 10)
    }
    init(row: Int) {
        let n = 10_000 + CMPersistentTrackID(row) * 20
        (video, audio, backdrop, matte, echoBase, echoGap) = (n, n + 1, n + 2, n + 3, n + 4, 1)
    }
    func echo(_ n: Int) -> CMPersistentTrackID { echoBase + CMPersistentTrackID(n) * echoGap }
}

/// Un clip o una capa, con sus pistas.
struct Piece {
    let placed: Placed
    let lane: Lane
    var next: Ticks = 0         // lo que comparte con el siguiente
    var follow: Follow?
}

extension Project {
    var mainPieces: [Piece] {
        let layout = layout()
        return layout.enumerated().map { i, p in Piece(placed: p, lane: Lane(main: i), next: i + 1 < layout.count ? layout[i + 1].overlap : 0) }
    }
    /// De abajo hacia arriba.
    var overlayPieces: [Piece] {
        zip(zip(overlays, overlayLayout()), overlayRows()).map { Piece(placed: $0.0.1, lane: Lane(row: $0.1), follow: $0.0.0.follow) }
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
        let layout = project.layout(), total = layout.last?.end ?? 0
        // Los clips se alternan entre dos pistas para poder solaparse en las transiciones.
        var tracks: [CMPersistentTrackID: AVMutableCompositionTrack] = [:]
        func track(_ type: AVMediaType, _ id: CMPersistentTrackID) throws -> AVMutableCompositionTrack {
            if let t = tracks[id] { return t }
            guard let t = comp.addMutableTrack(withMediaType: type, preferredTrackID: id)
            else { throw MotianError.message("Couldn't create the track") }
            tracks[id] = t
            return t
        }
        // En una misma pista hay que colocar por orden de aparición.
        let overlays = project.overlayPieces.filter { $0.placed.start < total }.sorted { $0.placed.start < $1.placed.start }
        for piece in project.mainPieces + overlays {
            let placed = piece.placed, clip = placed.clip, lane = piece.lane
            guard let m = library.media[clip.mediaID] else { throw Self.missing }
            let room = min(placed.length, total - placed.start)     // una capa no alarga el video
            /// Coloca el tramo del clip siguiendo su mapa de tiempo. `base`: dónde empieza el clip en `source`.
            func lay(_ source: AVAssetTrack, base: CMTime, limit: CMTimeRange, into target: AVMutableCompositionTrack,
                     delay: Ticks = 0) throws {
                let map = placed.map
                for i in 1..<map.local.count {
                    var (a, b) = (map.source[i - 1], map.source[i]), (from, to) = (map.local[i - 1], map.local[i])
                    if clip.isFrozen { b = clip.duration }
                    if to > room - delay {
                        guard from < room - delay else { break }
                        if !clip.isFrozen { b = map.source(at: room - delay) }
                        to = room - delay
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
            try lay(picture, base: base, limit: limit, into: track(.video, lane.video))
            if clip.look.hasEcho, !clip.isFrozen {
                for n in 1...3 where Ticks(n) * Self.echoStep < room {
                    try lay(picture, base: base, limit: limit, into: track(.video, lane.echo(n)), delay: Ticks(n) * Self.echoStep)
                }
            }
            if clip.isCut, let ref = clip.cutout?.span, let s = library.mattes[ref] {
                try lay(s.track, base: CMTime(ticks: clip.start - ref.start), limit: CMTimeRange(start: .zero, duration: CMTime(ticks: ref.duration)),
                        into: track(.video, lane.matte))
            }
            if clip.backdrop.kind == .video, let id = clip.backdrop.mediaID {
                guard let v = library.media[id] else { throw Self.missing }
                let target = try track(.video, lane.backdrop)
                var at: Ticks = 0
                while at < room {
                    let part = min(v.duration, room - at)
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
                        try track(.audio, lane.audio).insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(ticks: room)),
                                                                    of: sound.track, at: CMTime(ticks: placed.start))
                    }
                } else if let voice, let ref = clip.voiceOnly {
                    try lay(voice.track, base: voice.offset + CMTime(ticks: clip.start - ref.start),
                            limit: CMTimeRange(start: voice.offset, duration: CMTime(ticks: voice.duration)), into: track(.audio, lane.audio))
                } else if let audio = m.audio {
                    try lay(audio.track, base: m.videoStart + entry, limit: audio.range, into: track(.audio, lane.audio))
                }
            }
        }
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
        let layout = project.layout(), total = layout.last?.end ?? 0
        let pieces = (project.mainPieces + project.overlayPieces).filter { !$0.placed.clip.isFrozen && $0.placed.start < total }
        for piece in pieces {
            let placed = piece.placed
            let f = fades(placed.start, placed.end, max(placed.overlap, placed.clip.fadeIn), max(piece.next, placed.clip.fadeOut))
            automate(input(piece.lane.audio), placed.start, placed.end, at: f.marks) { placed.clip.volume * f.gain($0) }
        }
        for (id, parts) in Dictionary(grouping: pieces, by: \.lane.audio) {
            guard parts.contains(where: { $0.placed.clip.sound != Sound() }) else { continue }
            input(id).audioTapProcessor = SoundTap.make(parts.map(\.placed).sorted { $0.start < $1.start }.map { ($0.start, $0.end, $0.clip.sound) })
        }

        let talk = talking(pieces.map(\.placed), project.music, library)
        let attack = ticksPerSecond / 4, release = ticksPerSecond / 2
        for (n, song) in project.music.enumerated() where song.at < total {
            let end = min(song.at + song.duration, total), f = fades(song.at, end, song.fadeIn, song.fadeOut)
            let duck = song.isSong ? min(max(song.duck ?? 0, 0), 1) : 0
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
    static func talking(_ layout: [Placed], _ music: [MusicClip], _ library: Library) -> [Range<Ticks>] {
        var found: [Range<Ticks>] = []
        for p in layout where !p.clip.isFrozen && p.clip.volume > 0 {
            for r in library.speech[p.clip.mediaID] ?? [] {
                let a = max(r.lowerBound, p.clip.start), b = min(r.upperBound, p.clip.start + p.clip.duration)
                if b > a { found.append(p.time(ofKey: a)..<max(p.time(ofKey: b), p.time(ofKey: a) + 1)) }
            }
        }
        // Las grabaciones de voz: donde de verdad suenan.
        for v in music where v.role == .voice && v.volume > 0 {
            guard let song = library.songs[v.file.id] else { continue }
            let step = ticksPerSecond / Ticks(Song.peaksPerSecond), floor = max((song.peaks.max() ?? 0) * 0.08, 0.004)
            for (i, peak) in song.peaks.enumerated() where peak > floor {
                let t = v.at + Ticks(i) * step - v.start
                if t >= v.at, t < v.at + v.duration { found.append(t..<(t + step)) }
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

        let layout = project.layout(), total = layout.last?.end ?? 0
        func spec(_ piece: Piece) throws -> LayerSpec {
            let placed = piece.placed, clip = placed.clip, lane = piece.lane
            guard let m = library.media[clip.mediaID] else { throw missing }
            var layer = LayerSpec(trackID: lane.video, recipe: clip.look.parameters, kind: m.kind, orientedToSource: m.orientedToSource,
                                  mediaSize: m.size, canvas: size, placed: placed)
            if clip.look.hasEcho, !clip.isFrozen {
                layer.echoes = (1...3).filter { Ticks($0) * echoStep < placed.length }.map { lane.echo($0) }
            }
            if clip.isSteady, let ref = clip.steady { layer.steady = library.steady[ref]?.tuned(clip) }
            layer.photo = m.photo
            if clip.isCut, let ref = clip.cutout?.span, library.mattes[ref] != nil { layer.matte = lane.matte }
            layer.lut = clip.look.lut.flatMap { LUT.texture($0.file) }
            layer.curves = clip.look.curves?.table
            if clip.backdrop.kind == .video, let v = clip.backdrop.mediaID.flatMap({ library.media[$0] }) {
                layer.behind = BackdropVideo(trackID: lane.backdrop, kind: v.kind, orientedToSource: v.orientedToSource, mediaSize: v.size, photo: v.photo)
            }
            return layer
        }
        let layers = try project.mainPieces.map(spec)
        let overlays = try project.overlayPieces.filter { $0.placed.start < total }.map { piece in
            var layer = try spec(piece)
            layer.isOverlay = true
            layer.behind = nil
            layer.follower = Follower(piece.follow, in: layers)
            return layer
        }
        let titles = project.titles.filter { !$0.text.isEmpty }
            .map { TitleSpec(title: $0, canvas: size, follower: Follower($0.follow, in: layers)) }
        var segments: [SegmentInstruction] = []
        /// Un tramo se parte donde entra o sale una capa, para pedir solo los videos que se ven.
        func add(_ start: Ticks, _ length: Ticks, _ layers: [LayerSpec], _ transition: TransitionKind = .dissolve) {
            guard length > 0 else { return }
            let edges = overlays.flatMap { [$0.start, $0.start + $0.length] }.filter { $0 > start && $0 < start + length }
            let marks = Set([start, start + length] + edges).sorted()
            for (a, b) in zip(marks, marks.dropFirst()) {
                segments.append(SegmentInstruction(range: a..<b, start: start, length: length, canvas: size, layers: layers,
                                                   overlays: overlays.filter { $0.start < b && $0.start + $0.length > a },
                                                   transition: transition, titles: titles, live: live))
            }
        }
        for (i, placed) in layout.enumerated() {
            if placed.overlap > 0 {
                add(placed.start, placed.overlap, [layers[i - 1], layers[i]], placed.clip.transition?.kind ?? .dissolve)
            }
            let from = placed.start + placed.overlap
            let to = i + 1 < layout.count ? layout[i + 1].start : placed.end
            add(from, to - from, [layers[i]])
        }
        comp.instructions = segments
        return comp
    }

    /// Tamaño final; nil si no hay clips.
    public static func canvasSize(_ project: Project, _ library: Library) -> CGSize? {
        project.clips.isEmpty ? nil : canvasSize(project, library.media)
    }

    static func canvasSize(_ project: Project, _ media: [UUID: Media]) -> CGSize {
        // Manda el primer video; una foto solo si no hay videos, y sin pasar de 4K.
        let sources = project.clips.compactMap { media[$0.mediaID] }
        var first = (sources.first { !$0.isPhoto } ?? sources.first)?.size ?? CGSize(width: 1920, height: 1080)
        if sources.allSatisfy(\.isPhoto) {
            let k = min(max(first.width, first.height), 3840) / max(first.width, first.height)
            let up = max(k, 1080 / min(first.width, first.height))       // un dibujo pequeño no debe dar un video diminuto
            first = CGSize(width: first.width * up, height: first.height * up)
        }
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
    public func export(to output: URL, format: ExportFormat, size: ExportSize = .original,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        func real(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() }
        guard !sources.contains(where: { real($0) == real(output) })
        else { throw MotianError.message("You can't export over one of your original files") }
        guard let session = AVAssetExportSession(asset: composition, presetName: format.preset)
        else { throw MotianError.message("This Mac can't export in that format") }
        let sized = video.mutableCopy() as! AVMutableVideoComposition
        sized.renderSize = size.size(video.renderSize)
        sized.instructions = video.instructions.map { ($0 as? SegmentInstruction)?.sharpened() ?? $0 }
        session.videoComposition = sized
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
