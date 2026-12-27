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
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? Backdrop()
        sound = try c.decodeIfPresent(Sound.self, forKey: .sound) ?? Sound()
        fadeIn = try c.decodeIfPresent(Ticks.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Ticks.self, forKey: .fadeOut) ?? 0
        voiceOnly = try c.decodeIfPresent(SmoothRef.self, forKey: .voiceOnly)
    }

    /// Los cuadros generados solo sirven si cubren todo el tramo usado.
    public var isSmooth: Bool { smooth?.covers(self) ?? false }
    public var isSteady: Bool { steady?.covers(self) ?? false }
    public var isVoiceOnly: Bool { voiceOnly?.covers(self) ?? false }
}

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

    public init(file: MediaRef, at: Ticks) {
        self.file = file
        self.at = at
        duration = file.duration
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
    public static let currentVersion = 4
    public private(set) var version = Project.currentVersion
    public private(set) var fps = 30
    public var canvas = Aspect.auto
    public var media: [MediaRef] = []
    public private(set) var clips: [TimelineClip] = []
    public var music: [MusicClip] = []
    public var titles: [Title] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fps = try c.decode(Int.self, forKey: .fps)
        canvas = try c.decodeIfPresent(Aspect.self, forKey: .canvas) ?? .auto
        media = try c.decode([MediaRef].self, forKey: .media)
        clips = try c.decode([TimelineClip].self, forKey: .clips)
        music = try c.decodeIfPresent([MusicClip].self, forKey: .music) ?? []
        titles = try c.decodeIfPresent([Title].self, forKey: .titles) ?? []
        let ids = Set(media.map(\.id))
        guard fps > 0, fps <= 240, clips.allSatisfy({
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
        let length = available(mediaID)
        guard length > 0 else { return nil }
        let clip = TimelineClip(mediaID: mediaID, start: 0, duration: length)
        clips.insert(clip, at: min(max(index ?? clips.count, 0), clips.count))
        return clip.id
    }

    mutating func setRate(_ rate: Float) {
        let supported = [24, 25, 30, 48, 50, 60, 100, 120, 240]
        fps = supported.min { abs(Float($0) - rate) < abs(Float($1) - rate) }!
    }
    mutating func replaceClips(_ new: [TimelineClip]) { clips = new }
    mutating func insertClip(_ clip: TimelineClip, at i: Int) { clips.insert(clip, at: i) }
    mutating func replaceClip(at i: Int, with parts: [TimelineClip]) { clips.replaceSubrange(i...i, with: parts) }

    /// Corta en `t` y devuelve el id de la parte derecha. No corta dentro de una transición.
    @discardableResult
    public mutating func split(at t: Ticks) -> UUID? {
        let t = snap(t)
        let hits = layout().filter { t >= $0.start && t < $0.end }
        guard hits.count == 1, let hit = hits.first, t > hit.start + hit.overlap, let i = index(hit.clip.id)
        else { return nil }
        if let hold = hit.clip.hold {
            var right = hit.clip
            right.id = UUID()
            right.hold = hold - (t - hit.start)
            right.holdOffset += t - hit.start
            right.transition = nil
            clips[i].hold = t - hit.start
            clips.insert(right, at: i + 1)
            return right.id
        }
        let left = hit.clip.ramp == nil ? Ticks((Double(t - hit.start) * hit.clip.speed).rounded()) : hit.map.source(at: t - hit.start)
        guard left > 0, left < hit.clip.duration else { return nil }
        var right = hit.clip
        right.id = UUID()
        right.start += left
        right.duration -= left
        right.transition = nil
        clips[i].duration = left
        clips.insert(right, at: i + 1)
        return right.id
    }

    /// Mueve los bordes (en tiempo de la línea); nunca sale del original ni baja de un cuadro.
    public mutating func trim(_ id: UUID, startBy: Ticks = 0, endBy: Ticks = 0) {
        guard let i = index(id) else { return }
        let clip = clips[i], end = clip.start + clip.duration
        if let hold = clip.hold {
            let cut = min(snapDelta(startBy), hold - frame)
            clips[i].hold = max(frame, hold - cut + snapDelta(endBy))
            clips[i].holdOffset += cut
            return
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
        clips[i].start = newStart
        clips[i].duration = newEnd - newStart
    }

    public mutating func move(_ id: UUID, to index: Int) {
        guard let i = self.index(id) else { return }
        let clip = clips.remove(at: i)
        clips.insert(clip, at: min(max(index, 0), clips.count))
    }

    /// Borra un clip, un texto o una canción.
    public mutating func delete(_ id: UUID) {
        clips.removeAll { $0.id == id }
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
        for i in clips.indices where clips[i].backdrop.mediaID.map(gone.contains) == true { clips[i].backdrop = Backdrop() }
        media.removeAll { gone.contains($0.id) }
    }

    /// Cambia aspecto, velocidad, volumen o transición; los cortes van por `trim` y `split`.
    public mutating func update(_ id: UUID, _ change: (inout TimelineClip) -> Void) {
        guard let i = index(id) else { return }
        var clip = clips[i]
        change(&clip)
        clip.speed = min(max(clip.speed, 0.1), 10)
        clip.hold = clip.hold.map { max(frame, snap($0)) }
        (clip.id, clip.mediaID, clip.start, clip.duration) = (clips[i].id, clips[i].mediaID, clips[i].start, clips[i].duration)
        clips[i] = clip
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
            for i in p.clips.indices {
                let echoes = p.clips[i].look.hasEcho        // usa pistas propias
                p.clips[i].look = Look()
                if echoes { p.clips[i].look.toggle("echo") }
                (p.clips[i].place, p.clips[i].keys) = (Place(), [])
                (p.clips[i].steady, p.clips[i].steadiness, p.clips[i].chroma, p.clips[i].mask) = (nil, 0, nil, nil)
                if p.clips[i].backdrop.kind != .video { p.clips[i].backdrop = Backdrop() }
                (p.clips[i].sound, p.clips[i].fadeIn, p.clips[i].fadeOut) = (Sound(), 0, 0)
                p.clips[i].fill = false
                p.clips[i].focus = nil
                p.clips[i].volume = 1
                p.clips[i].transition?.kind = .dissolve
            }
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
