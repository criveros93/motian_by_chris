import CoreMedia
import Foundation

/// Los tiempos se guardan en 1/60000 s: exacto para 24, 25, 30, 50, 60, 120 y 240 fps.
public typealias Ticks = Int64
public let ticksPerSecond: Ticks = 60_000

extension CMTime {
    public init(ticks: Ticks) { self.init(value: ticks, timescale: CMTimeScale(ticksPerSecond)) }
    public var ticks: Ticks {
        CMTimeConvertScale(self, timescale: CMTimeScale(ticksPerSecond), method: .roundTowardZero).value
    }
}

public struct MediaRef: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var path: String
    public var bookmark: Data?
    public var duration: Ticks
    public var origin: SmoothRef?       // si es una copia en reversa, de qué tramo salió
    public var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    public init(path: String, bookmark: Data? = nil, duration: Ticks, origin: SmoothRef? = nil) {
        self.origin = origin
        self.path = path
        self.bookmark = bookmark
        self.duration = duration
    }
}

public struct Transition: Codable, Equatable, Sendable {
    public var kind: TransitionKind
    public var duration: Ticks
    public init(kind: TransitionKind, duration: Ticks = ticksPerSecond / 2) {
        self.kind = kind
        self.duration = duration
    }
}

/// Tramo del original para el que ya se generaron cuadros intermedios.
public struct SmoothRef: Codable, Hashable, Sendable {
    public var mediaID: UUID
    public var start: Ticks
    public var duration: Ticks
    public var factor: Int

    public init(mediaID: UUID, start: Ticks, duration: Ticks, factor: Int) {
        self.mediaID = mediaID
        self.start = start
        self.duration = duration
        self.factor = factor
    }
}

public struct TimelineClip: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var mediaID: UUID
    public var start: Ticks        // punto de entrada en el original
    public var duration: Ticks     // cuánto se usa del original (a velocidad normal)
    public var speed: Double = 1
    public var volume: Float = 1
    public var transition: Transition?     // con el clip anterior
    public var smooth: SmoothRef?
    public var look = Look()
    public var fill = false        // llenar el lienzo recortando, en vez de poner barras
    public var focus: [FocusPoint]?     // al llenar, qué parte seguir
    // Tiempo
    public var ramp: [SpeedPoint]?      // velocidad variable
    public var hold: Ticks?             // imagen congelada: cuánto dura
    public var holdOffset: Ticks = 0    // si se cortó un congelado, por dónde va
    // Imagen
    public var place = Place()
    public var keys: [PlaceKey] = []
    public var steady: SmoothRef?       // tramo ya analizado para estabilizar
    public var steadiness: Double = 0.6
    public var chroma: ChromaKey?
    public var mask: Mask?
    public var cutout: Cutout?          // sujeto recortado, sin pantalla verde
    public var backdrop = Backdrop()
    // Sonido
    public var sound = Sound()
    public var fadeIn: Ticks = 0
    public var fadeOut: Ticks = 0
    public var voiceOnly: SmoothRef?    // tramo con la voz ya separada del ruido

    init(mediaID: UUID, start: Ticks, duration: Ticks) {
        self.mediaID = mediaID
        self.start = start
        self.duration = duration
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        mediaID = try c.decode(UUID.self, forKey: .mediaID)
        start = try c.decode(Ticks.self, forKey: .start)
        duration = try c.decode(Ticks.self, forKey: .duration)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        transition = try c.decodeIfPresent(Transition.self, forKey: .transition)
        smooth = try c.decodeIfPresent(SmoothRef.self, forKey: .smooth)
        look = try c.decodeIfPresent(Look.self, forKey: .look) ?? Look()
        fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? false
        focus = try c.decodeIfPresent([FocusPoint].self, forKey: .focus)
        ramp = try c.decodeIfPresent([SpeedPoint].self, forKey: .ramp)
        hold = try c.decodeIfPresent(Ticks.self, forKey: .hold)
        holdOffset = try c.decodeIfPresent(Ticks.self, forKey: .holdOffset) ?? 0
        place = try c.decodeIfPresent(Place.self, forKey: .place) ?? Place()
        keys = try c.decodeIfPresent([PlaceKey].self, forKey: .keys) ?? []
        steady = try c.decodeIfPresent(SmoothRef.self, forKey: .steady)
        steadiness = try c.decodeIfPresent(Double.self, forKey: .steadiness) ?? 0.6
        chroma = try c.decodeIfPresent(ChromaKey.self, forKey: .chroma)
        mask = try c.decodeIfPresent(Mask.self, forKey: .mask)
        cutout = try c.decodeIfPresent(Cutout.self, forKey: .cutout)
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? Backdrop()
        sound = try c.decodeIfPresent(Sound.self, forKey: .sound) ?? Sound()
        fadeIn = try c.decodeIfPresent(Ticks.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Ticks.self, forKey: .fadeOut) ?? 0
        voiceOnly = try c.decodeIfPresent(SmoothRef.self, forKey: .voiceOnly)
    }

    /// Los cuadros generados solo sirven si cubren todo el tramo usado.
    public var isSmooth: Bool { smooth?.covers(self) ?? false }
    public var isSteady: Bool { steady?.covers(self) ?? false }
    public var isCut: Bool { cutout?.span.covers(self) ?? false }
    public var isVoiceOnly: Bool { voiceOnly?.covers(self) ?? false }
}

public enum SoundRole: String, Codable, Sendable { case song, voice, effect }

public struct MusicClip: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var file: MediaRef
    public var at: Ticks           // posición en la línea de tiempo
    public var start: Ticks = 0    // punto de entrada en la canción
    public var duration: Ticks
    public var volume: Float = 0.7
    public var fadeIn: Ticks = 0
    public var fadeOut: Ticks = 2 * ticksPerSecond
    public var duck: Float?        // cuánto baja cuando alguien habla en los videos, 0...1
    public var role: SoundRole?    // nil: canción
    public var isSong: Bool { role == nil || role == .song }

    public init(file: MediaRef, at: Ticks, role: SoundRole? = nil) {
        self.file = file
        self.at = at
        self.role = role
        duration = file.duration
        if role != nil, role != .song { (volume, fadeOut) = (1, 0) }
    }
}

public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
}

public enum TitleStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case clean, cinema, impact, subtitle, neon, elegant, typewriter, retro
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .clean: "Clean"
        case .cinema: "Cinema"
        case .impact: "Impact"
        case .subtitle: "Subtitle"
        case .neon: "Neon"
        case .elegant: "Elegant"
        case .typewriter: "Typewriter"
        case .retro: "Retro"
        }
    }
}

public enum TitleAnimation: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, fade, rise, pop
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .none: "None"
        case .fade: "Fade"
        case .rise: "Rise"
        case .pop: "Pop"
        }
    }
}

/// Cómo se marca la palabra que se está diciendo.
public enum WordEffect: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, color, box, fill, single
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .none: "None"
        case .color: "Color"
        case .box: "Box"
        case .fill: "Karaoke"
        case .single: "One Word"
        }
    }
}

public struct Title: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var text = "Your text"
    public var at: Ticks
    public var duration: Ticks = 3 * ticksPerSecond
    public var style = TitleStyle.clean
    public var animation = TitleAnimation.fade
    public var color = RGB(1, 1, 1)
    public var size: Double = 1         // 0.3...3
    public var x: Double = 0.5          // centro, 0...1
    public var y: Double = 0.5
    public var isCaption = false        // creado por los subtítulos automáticos
    public var effect = WordEffect.none
    public var accent = RGB(1, 0.85, 0.1)
    public var words: [Ticks]?          // cuándo se dice cada palabra, desde el inicio del texto
    public var follow: Follow?          // se mueve con algo que aparece en el video
    public init(at: Ticks) { self.at = at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        at = try c.decode(Ticks.self, forKey: .at)
        duration = try c.decode(Ticks.self, forKey: .duration)
        style = try c.decodeIfPresent(TitleStyle.self, forKey: .style) ?? .clean
        animation = try c.decodeIfPresent(TitleAnimation.self, forKey: .animation) ?? .fade
        color = try c.decodeIfPresent(RGB.self, forKey: .color) ?? RGB(1, 1, 1)
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? 1
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        isCaption = try c.decodeIfPresent(Bool.self, forKey: .isCaption) ?? false
        effect = try c.decodeIfPresent(WordEffect.self, forKey: .effect) ?? .none
        accent = try c.decodeIfPresent(RGB.self, forKey: .accent) ?? RGB(1, 0.85, 0.1)
        words = try c.decodeIfPresent([Ticks].self, forKey: .words)
        follow = try c.decodeIfPresent(Follow.self, forKey: .follow)
    }
}

public enum Aspect: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, vertical, horizontal, square
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .auto: "Match First Clip"
        case .vertical: "Vertical 9:16"
        case .horizontal: "Horizontal 16:9"
        case .square: "Square 1:1"
        }
    }
}

/// Un clip ya colocado. `overlap` es lo que comparte con el anterior por la transición.
public struct Placed: Sendable {
    public let clip: TimelineClip
    public let start: Ticks
    public let length: Ticks
    public let overlap: Ticks
    public let map: TimeMap
    public var end: Ticks { start + length }
}

/// Lista de instrucciones de edición. Los clips van uno tras otro, sin huecos.
public struct Project: Codable, Equatable, Sendable {
    public static let currentVersion = 5
    public private(set) var version = Project.currentVersion
    public private(set) var fps = 30
    public var canvas = Aspect.auto
    public var media: [MediaRef] = []
    public private(set) var clips: [TimelineClip] = []
    public private(set) var overlays: [Overlay] = []       // de abajo hacia arriba
    public var music: [MusicClip] = []
    public var titles: [Title] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fps = try c.decode(Int.self, forKey: .fps)
        canvas = try c.decodeIfPresent(Aspect.self, forKey: .canvas) ?? .auto
        media = try c.decode([MediaRef].self, forKey: .media)
        clips = try c.decode([TimelineClip].self, forKey: .clips)
        overlays = try c.decodeIfPresent([Overlay].self, forKey: .overlays) ?? []
        music = try c.decodeIfPresent([MusicClip].self, forKey: .music) ?? []
        titles = try c.decodeIfPresent([Title].self, forKey: .titles) ?? []
        let ids = Set(media.map(\.id))
        guard fps > 0, fps <= 240, overlays.allSatisfy({ $0.at >= 0 }), allClips.allSatisfy({
            ids.contains($0.mediaID) && $0.duration > 0 && $0.start >= 0 && $0.speed >= 0.1 && $0.speed <= 10
                && ($0.hold ?? 1) > 0 && ($0.ramp ?? []).allSatisfy { $0.v > 0 }
        }), music.allSatisfy({ $0.duration > 0 && $0.start >= 0 && $0.at >= 0 }),
            titles.allSatisfy({ $0.duration > 0 && $0.at >= 0 })
        else { throw MotianError.message("Damaged project") }
    }

    // MARK: Tiempos

    public var frame: Ticks { ticksPerSecond / Ticks(fps) }
    public var duration: Ticks { layout().last?.end ?? 0 }
    public func snap(_ t: Ticks) -> Ticks { (t + frame / 2) / frame * frame }
    private func snapDelta(_ d: Ticks) -> Ticks { d < 0 ? -snap(-d) : snap(d) }

    /// Duración en la línea de tiempo, según la velocidad.
    public func length(_ clip: TimelineClip) -> Ticks { clip.timeMap(frame: frame).length }

    public func layout() -> [Placed] {
        var placed: [Placed] = []
        for clip in clips {
            let map = clip.timeMap(frame: frame), length = map.length
            var overlap: Ticks = 0
            if let last = placed.last, let t = clip.transition {
                // Dos transiciones nunca se tocan dentro de un mismo clip.
                let room = min(last.length - last.overlap, length) - frame
                overlap = max(0, min(snap(t.duration), room))
            }
            placed.append(Placed(clip: clip, start: (placed.last?.end ?? 0) - overlap, length: length, overlap: overlap, map: map))
        }
        return placed
    }

    public func startOf(_ id: UUID) -> Ticks? { layout().first { $0.clip.id == id }?.start }
    public func index(_ id: UUID) -> Int? { clips.firstIndex { $0.id == id } }

    /// Clip visible en `t` (en una transición, el que entra).
    public func clip(at t: Ticks) -> Placed? { layout().last { t >= $0.start && t < $0.end } }

    private func available(_ mediaID: UUID) -> Ticks {
        (media.first { $0.id == mediaID }?.duration ?? 0) / frame * frame
    }

    // MARK: Clips

    /// El primer clip define los cuadros por segundo del proyecto.
    @discardableResult
    public mutating func insert(mediaID: UUID, at index: Int? = nil, sourceFPS: Float) -> UUID? {
        if clips.isEmpty { setRate(sourceFPS) }
        guard let clip = newClip(mediaID) else { return nil }
        clips.insert(clip, at: min(max(index ?? clips.count, 0), clips.count))
        return clip.id
    }

    /// Un clip con todo el video; una foto dura cuatro segundos.
    func newClip(_ mediaID: UUID) -> TimelineClip? {
        guard let ref = media.first(where: { $0.id == mediaID }) else { return nil }
        if ref.isPhoto {
            var clip = TimelineClip(mediaID: mediaID, start: 0, duration: 1000)
            clip.hold = snap(4 * ticksPerSecond)
            return clip
        }
        let length = available(mediaID)
        return length > 0 ? TimelineClip(mediaID: mediaID, start: 0, duration: length) : nil
    }

    mutating func setRate(_ rate: Float) {
        let supported = [24, 25, 30, 48, 50, 60, 100, 120, 240]
        fps = supported.min { abs(Float($0) - rate) < abs(Float($1) - rate) }!
    }
    mutating func replaceClips(_ new: [TimelineClip]) { clips = new }
    mutating func replaceOverlays(_ new: [Overlay]) { overlays = new }
    mutating func addOverlay(_ o: Overlay) { overlays.append(o) }
    public mutating func updateOverlay(_ id: UUID, _ change: (inout Overlay) -> Void) {
        if let i = overlays.firstIndex(where: { $0.id == id }) { change(&overlays[i]) }
    }
    mutating func insertClip(_ clip: TimelineClip, at i: Int) { clips.insert(clip, at: i) }
    mutating func replaceClip(at i: Int, with parts: [TimelineClip]) { clips.replaceSubrange(i...i, with: parts) }

    /// Corta en `t` y devuelve el id de la parte derecha. No corta dentro de una transición.
    @discardableResult
    public mutating func split(at t: Ticks) -> UUID? {
        let t = snap(t)
        let hits = layout().filter { t >= $0.start && t < $0.end }
        guard hits.count == 1, let hit = hits.first, t > hit.start + hit.overlap, let i = index(hit.clip.id),
              let (left, right) = Self.halves(hit, at: t) else { return nil }
        clips.replaceSubrange(i...i, with: [left, right])
        return right.id
    }

    /// Corta una capa.
    @discardableResult
    public mutating func splitOverlay(_ id: UUID, at t: Ticks) -> UUID? {
        let t = snap(t)
        guard let i = overlays.firstIndex(where: { $0.id == id }), let hit = placed(id), t > hit.start, t < hit.end,
              let (left, right) = Self.halves(hit, at: t) else { return nil }
        overlays[i].clip = left
        var new = overlays[i]
        (new.at, new.clip) = (t, right)
        overlays.insert(new, at: i + 1)
        return right.id
    }

    private static func halves(_ hit: Placed, at t: Ticks) -> (TimelineClip, TimelineClip)? {
        var first = hit.clip
        if let hold = hit.clip.hold {
            var right = hit.clip
            right.id = UUID()
            right.hold = hold - (t - hit.start)
            right.holdOffset += t - hit.start
            right.transition = nil
            first.hold = t - hit.start
            return (first, right)
        }
        let left = hit.clip.ramp == nil ? Ticks((Double(t - hit.start) * hit.clip.speed).rounded()) : hit.map.source(at: t - hit.start)
        guard left > 0, left < hit.clip.duration else { return nil }
        var right = hit.clip
        right.id = UUID()
        right.start += left
        right.duration -= left
        right.transition = nil
        first.duration = left
        return (first, right)
    }

    /// Mueve los bordes (en tiempo de la línea); nunca sale del original ni baja de un cuadro.
    public mutating func trim(_ id: UUID, startBy: Ticks = 0, endBy: Ticks = 0) {
        if let i = index(id) { return clips[i] = trimmed(clips[i], startBy, endBy) }
        guard let i = overlays.firstIndex(where: { $0.id == id }) else { return }
        let before = overlays[i].at + length(overlays[i].clip)
        overlays[i].clip = trimmed(overlays[i].clip, max(startBy, -overlays[i].at), endBy)
        // Al recortar por delante, el final se queda en su sitio.
        if startBy != 0 { overlays[i].at = max(0, before - length(overlays[i].clip)) }
    }

    private func trimmed(_ clip: TimelineClip, _ startBy: Ticks, _ endBy: Ticks) -> TimelineClip {
        var result = clip
        let end = clip.start + clip.duration
        if let hold = clip.hold {
            let cut = min(snapDelta(startBy), hold - frame)
            result.hold = max(frame, hold - cut + snapDelta(endBy))
            result.holdOffset += cut
            return result
        }
        let map = clip.timeMap(frame: frame)
        func scaled(_ d: Ticks, _ speed: Double) -> Ticks { Ticks((Double(snapDelta(d)) * speed).rounded()) }
        // Con velocidad variable, hacia adentro se sigue la curva; hacia afuera, la velocidad del borde.
        let first = clip.ramp != nil && startBy > 0 ? map.source(at: snap(startBy)) : scaled(startBy, clip.speed(at: clip.start))
        let last = clip.ramp != nil && endBy < 0 ? map.source(at: map.length - snap(-endBy)) - clip.duration
            : scaled(endBy, clip.speed(at: end))
        let minimum = min(max(Ticks((Double(frame) * max(clip.speed(at: clip.start), clip.speed(at: end))).rounded(.up)), 1), clip.duration)
        let newStart = min(max(clip.start + first, 0), end - minimum)
        let newEnd = min(max(end + last, newStart + minimum), max(available(clip.mediaID), end))
        result.start = newStart
        result.duration = newEnd - newStart
        return result
    }

    public mutating func move(_ id: UUID, to index: Int) {
        guard let i = self.index(id) else { return }
        let clip = clips.remove(at: i)
        clips.insert(clip, at: min(max(index, 0), clips.count))
    }

    /// Borra un clip, un texto o una canción.
    public mutating func delete(_ id: UUID) {
        clips.removeAll { $0.id == id }
        overlays.removeAll { $0.id == id }
        titles.removeAll { $0.id == id }
        music.removeAll { $0.id == id }
    }

    @discardableResult
    public mutating func duplicate(_ id: UUID) -> UUID? {
        if let i = index(id) {
            var copy = clips[i]
            copy.id = UUID()
            copy.transition = nil
            clips.insert(copy, at: i + 1)
            return copy.id
        }
        if let o = overlays.first(where: { $0.id == id }) {
            var copy = o
            copy.clip.id = UUID()
            // Al lado, no debajo: si no, no se vería que hay dos.
            copy.at = min(o.at + length(o.clip), max(0, duration - frame))
            overlays.append(copy)
            return copy.id
        }
        if var copy = titles.first(where: { $0.id == id }) {
            copy.id = UUID()
            copy.at += copy.duration
            titles.append(copy)
            return copy.id
        }
        if var copy = music.first(where: { $0.id == id }) {
            copy.id = UUID()
            copy.at += copy.duration
            music.append(copy)
            return copy.id
        }
        return nil
    }

    public mutating func removeMedia(_ id: UUID) {
        let gone = Set(media.filter { $0.id == id || $0.origin?.mediaID == id }.map(\.id))    // con sus copias en reversa
        clips.removeAll { gone.contains($0.mediaID) }
        overlays.removeAll { gone.contains($0.clip.mediaID) }
        for i in clips.indices where clips[i].backdrop.mediaID.map(gone.contains) == true { clips[i].backdrop = Backdrop() }
        media.removeAll { gone.contains($0.id) }
    }

    /// Cambia aspecto, velocidad, volumen o transición; los cortes van por `trim` y `split`.
    public mutating func update(_ id: UUID, _ change: (inout TimelineClip) -> Void) {
        guard let old = allClips.first(where: { $0.id == id }) else { return }
        var clip = old
        change(&clip)
        clip.speed = min(max(clip.speed, 0.1), 10)
        clip.hold = clip.hold.map { max(frame, snap($0)) }
        (clip.id, clip.mediaID, clip.start, clip.duration) = (old.id, old.mediaID, old.start, old.duration)
        put(clip)
    }

    /// Reemplaza el clip o la capa con el mismo id.
    mutating func put(_ clip: TimelineClip) {
        if let i = index(clip.id) { clips[i] = clip }
        else if let i = overlays.firstIndex(where: { $0.id == clip.id }) { overlays[i].clip = clip }
    }

    public mutating func applyLookToAll(_ look: Look) {
        for i in clips.indices { clips[i].look = look }
    }

    public mutating func applyTransitionToAll(_ transition: Transition?) {
        for i in clips.indices.dropFirst() { clips[i].transition = transition }
    }

    // MARK: Textos y música

    public mutating func updateTitle(_ id: UUID, _ change: (inout Title) -> Void) {
        guard let i = titles.firstIndex(where: { $0.id == id }) else { return }
        change(&titles[i])
        titles[i].at = max(0, snap(titles[i].at))
        titles[i].duration = max(frame, snap(titles[i].duration))
    }

    public mutating func updateMusic(_ id: UUID, _ change: (inout MusicClip) -> Void) {
        guard let i = music.firstIndex(where: { $0.id == id }) else { return }
        change(&music[i])
        let total = music[i].file.duration
        music[i].at = max(0, snap(music[i].at))
        music[i].start = min(max(0, music[i].start), max(0, total - frame))
        music[i].duration = min(max(frame, music[i].duration), max(frame, total - music[i].start))
    }

    // MARK: Comparar y guardar

    /// Verdadero si solo cambian color, encuadre, textos o volumen: no hay que rehacer el reproductor.
    public func sameCuts(as other: Project) -> Bool {
        func bones(_ p: Project) -> Project {
            var p = p
            func strip(_ c: inout TimelineClip) {
                let echoes = c.look.hasEcho        // usa pistas propias
                c.look = Look()
                if echoes { c.look.toggle("echo") }
                (c.place, c.keys) = (Place(), [])
                (c.steady, c.steadiness, c.chroma, c.mask) = (nil, 0, nil, nil)
                if c.backdrop.kind != .video { c.backdrop = Backdrop() }
                (c.sound, c.fadeIn, c.fadeOut) = (Sound(), 0, 0)
                c.cutout = c.cutout.map { Cutout(span: $0.span) }        // la silueta va en su propia pista
                c.fill = false
                c.focus = nil
                c.volume = 1
                c.transition?.kind = .dissolve
            }
            for i in p.clips.indices { strip(&p.clips[i]) }
            for i in p.overlays.indices { strip(&p.overlays[i].clip); p.overlays[i].follow = nil }
            for i in p.music.indices { p.music[i].volume = 1; p.music[i].fadeIn = 0; p.music[i].fadeOut = 0; p.music[i].duck = nil }
            p.titles = []
            p.canvas = .auto
            p.media = []
            return p
        }
        return bones(self) == bones(other)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public static func load(_ url: URL) throws -> Project {
        struct Header: Decodable { let version: Int }
        let data = try Data(contentsOf: url)
        guard let header = try? JSONDecoder().decode(Header.self, from: data)
        else { throw MotianError.message("“\(url.lastPathComponent)” isn't a Motian project") }
        guard header.version <= currentVersion
        else { throw MotianError.message("This project was created with a newer version of Motian") }
        do { return try JSONDecoder().decode(Project.self, from: data) }
        catch { throw MotianError.message("The project “\(url.lastPathComponent)” is damaged") }
    }
}
