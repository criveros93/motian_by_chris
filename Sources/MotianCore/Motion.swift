import CoreGraphics
import Foundation

/// Un tramo de un original para el que se preparó algo (cuadros, estabilización, voz limpia).
public typealias Span = SmoothRef

extension SmoothRef {
    func covers(_ clip: TimelineClip) -> Bool {
        mediaID == clip.mediaID && clip.start >= start && clip.start + clip.duration <= start + duration
    }
}

// MARK: Posición y fotogramas clave

/// Dónde va la imagen dentro del lienzo.
public struct Place: Codable, Equatable, Sendable {
    public var x: Double = 0            // desplazamiento, en anchos y altos del lienzo
    public var y: Double = 0
    public var scale: Double = 1
    public var rotation: Double = 0     // grados
    public var opacity: Double = 1
    public init(x: Double = 0, y: Double = 0, scale: Double = 1, rotation: Double = 0, opacity: Double = 1) {
        self.x = x; self.y = y; self.scale = scale; self.rotation = rotation; self.opacity = opacity
    }

    func mixed(with b: Place, _ k: Double) -> Place {
        func m(_ p: KeyPath<Place, Double>) -> Double { self[keyPath: p] + (b[keyPath: p] - self[keyPath: p]) * k }
        // La escala avanza en proporción: así el zoom se siente parejo.
        let s = exp(log(max(scale, 0.01)) + (log(max(b.scale, 0.01)) - log(max(scale, 0.01))) * k)
        return Place(x: m(\.x), y: m(\.y), scale: s, rotation: m(\.rotation), opacity: m(\.opacity))
    }

    /// Del lienzo final a la imagen antes de colocarla.
    func inverse(_ canvas: CGSize) -> CGAffineTransform {
        let c = CGPoint(x: canvas.width / 2, y: canvas.height / 2), s = max(scale, 0.01)
        return CGAffineTransform(translationX: -c.x, y: -c.y)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(rotationAngle: rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: c.x + x * canvas.width, y: c.y + y * canvas.height))
            .inverted()
    }
}

public struct PlaceKey: Codable, Equatable, Sendable {
    public var t: Ticks             // tiempo del original: sobrevive a cortes y cambios de velocidad
    public var place: Place
    public var ease = true          // arrancar y frenar con suavidad hacia el siguiente
    public init(t: Ticks, place: Place, ease: Bool = true) { self.t = t; self.place = place; self.ease = ease }
}

/// Movimientos listos, hechos con fotogramas clave que luego se pueden ajustar.
public enum Move: String, CaseIterable, Identifiable, Sendable {
    case zoomIn, zoomOut, punchIn, slideLeft, slideUp, spinIn, fadeIn, fadeOut, fadeBoth
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .punchIn: "Punch In"
        case .slideLeft: "Slide In"
        case .slideUp: "Rise In"
        case .spinIn: "Spin In"
        case .fadeIn: "Fade In"
        case .fadeOut: "Fade Out"
        case .fadeBoth: "Fade In & Out"
        }
    }
    public var symbol: String {
        switch self {
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        case .punchIn: "scope"
        case .slideLeft: "arrow.left"
        case .slideUp: "arrow.up"
        case .spinIn: "arrow.clockwise"
        case .fadeIn: "sunrise"
        case .fadeOut: "sunset"
        case .fadeBoth: "sun.horizon"
        }
    }
}

extension Placed {
    /// Fotogramas clave de un movimiento, partiendo de la posición actual del clip.
    public func keys(for move: Move) -> [PlaceKey] {
        let base = clip.keys.last?.place ?? clip.place, short = min(length / 3, ticksPerSecond * 2 / 3)
        func key(_ t: Ticks, _ change: (inout Place) -> Void) -> PlaceKey {
            var p = base
            change(&p)
            return PlaceKey(t: keyTime(at: start + t), place: p)
        }
        switch move {
        case .zoomIn: return [key(0) { _ in }, key(length) { $0.scale *= 1.3 }]
        case .zoomOut: return [key(0) { $0.scale *= 1.3 }, key(length) { _ in }]
        case .punchIn: return [key(length / 2) { _ in }, key(length / 2 + min(length / 8, ticksPerSecond / 5)) { $0.scale *= 1.4 }]
        case .slideLeft: return [key(0) { $0.x += 1 }, key(short) { _ in }]
        case .slideUp: return [key(0) { $0.y += 1 }, key(short) { _ in }]
        case .spinIn: return [key(0) { $0.rotation -= 90; $0.scale *= 0.2; $0.opacity = 0 }, key(short) { _ in }]
        case .fadeIn: return [key(0) { $0.opacity = 0 }, key(short) { _ in }]
        case .fadeOut: return [key(length - short) { _ in }, key(length) { $0.opacity = 0 }]
        case .fadeBoth: return [key(0) { $0.opacity = 0 }, key(short) { _ in }, key(length - short) { _ in }, key(length) { $0.opacity = 0 }]
        }
    }
}

// MARK: Velocidad variable

public struct SpeedPoint: Codable, Equatable, Sendable {
    public var t: Ticks             // tiempo del original
    public var v: Double            // multiplica la velocidad del clip
    public init(t: Ticks, v: Double) { self.t = t; self.v = v }
}

public enum SpeedRamp: String, CaseIterable, Identifiable, Sendable {
    case hero, bullet, montage, speedUp, slowDown, flashIn, flashOut
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .hero: "Hero"
        case .bullet: "Bullet Time"
        case .montage: "Montage"
        case .speedUp: "Speed Up"
        case .slowDown: "Slow Down"
        case .flashIn: "Flash In"
        case .flashOut: "Flash Out"
        }
    }
    /// Avance (0...1) y velocidad.
    var shape: [(Double, Double)] {
        switch self {
        case .hero: [(0, 1), (0.3, 1), (0.42, 0.35), (0.65, 0.35), (0.78, 1), (1, 1)]
        case .bullet: [(0, 3), (0.35, 3), (0.45, 0.2), (0.55, 0.2), (0.65, 3), (1, 3)]
        case .montage: [(0, 2.5), (0.2, 0.6), (0.4, 2.5), (0.6, 0.6), (0.8, 2.5), (1, 0.6)]
        case .speedUp: [(0, 0.5), (0.4, 0.5), (0.8, 3), (1, 3)]
        case .slowDown: [(0, 3), (0.3, 3), (0.65, 0.4), (1, 0.4)]
        case .flashIn: [(0, 5), (0.25, 5), (0.45, 1), (1, 1)]
        case .flashOut: [(0, 1), (0.55, 1), (0.75, 5), (1, 5)]
        }
    }
    public func points(for clip: TimelineClip) -> [SpeedPoint] {
        shape.map { SpeedPoint(t: clip.start + Ticks($0.0 * Double(clip.duration)), v: $0.1) }
    }
}

/// Correspondencia entre el tiempo del clip en la línea y el del original.
public struct TimeMap: Equatable, Sendable {
    var source: [Ticks]             // desde la entrada del clip
    var local: [Ticks]
    public var length: Ticks { local.last! }

    private static func map(_ v: Ticks, _ from: [Ticks], _ to: [Ticks]) -> Ticks {
        if v <= from[0] { return to[0] }
        if v >= from.last! { return to.last! }
        var lo = 0, hi = from.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if from[m] <= v { lo = m } else { hi = m } }
        let span = from[hi] - from[lo]
        return span == 0 ? to[lo] : to[lo] + Ticks((Double(v - from[lo]) / Double(span) * Double(to[hi] - to[lo])).rounded())
    }
    public func source(at t: Ticks) -> Ticks { Self.map(t, local, source) }
    public func local(at s: Ticks) -> Ticks { Self.map(s, source, local) }
}

extension TimelineClip {
    public var isFrozen: Bool { hold != nil }

    /// Velocidad en un instante del original.
    public func speed(at t: Ticks) -> Double {
        guard let ramp, let first = ramp.first, let last = ramp.last else { return speed }
        var v = t <= first.t ? first.v : last.v
        if t > first.t, t < last.t, let i = ramp.firstIndex(where: { $0.t > t }) {
            let a = ramp[i - 1], b = ramp[i]
            var k = Double(t - a.t) / Double(b.t - a.t)
            k = k * k * (3 - 2 * k)
            v = exp(log(a.v) + (log(b.v) - log(a.v)) * k)
        }
        return min(max(speed * v, 0.1), 10)
    }

    /// La más lenta del tramo usado: decide cuántos cuadros intermedios hacen falta.
    public var slowest: Double {
        guard let ramp else { return speed }
        let inside = ramp.filter { $0.t > start && $0.t < start + duration }.map(\.t)
        return ([start, start + duration] + inside).map { speed(at: $0) }.min()!
    }

    func timeMap(frame: Ticks) -> TimeMap {
        if let hold { return TimeMap(source: [0, 0], local: [0, max(hold, frame)]) }
        func frames(_ t: Double) -> Ticks { max(Ticks((t / Double(frame) + 0.1).rounded(.down)), 1) * frame }   // 0.1: absorbe el redondeo
        guard ramp?.isEmpty == false else {
            let length = frames(Double(duration) / speed)
            return TimeMap(source: [0, Ticks((Double(length) * speed).rounded())], local: [0, length])
        }
        let n = min(max(Int(duration / (ticksPerSecond / 12)), 8), 240)
        var source: [Ticks] = [0], sums = [0.0]
        for i in 1...n {
            let a = source.last!, b = duration * Ticks(i) / Ticks(n)
            guard b > a else { continue }
            source.append(b)
            sums.append(sums.last! + Double(b - a) / speed(at: start + (a + b) / 2))
        }
        let length = frames(sums.last!), k = Double(length) / sums.last!
        return TimeMap(source: source, local: sums.map { Ticks(($0 * k).rounded()) })
    }

    // MARK: Fotogramas clave

    public func place(at t: Ticks) -> Place {
        guard let first = keys.first, let last = keys.last else { return place }
        if t <= first.t { return first.place }
        if t >= last.t { return last.place }
        let i = keys.firstIndex { $0.t > t }!, a = keys[i - 1], b = keys[i]
        var k = Double(t - a.t) / Double(b.t - a.t)
        if a.ease { k = k * k * (3 - 2 * k) }
        return a.place.mixed(with: b.place, k)
    }

    /// Fotograma clave que cae en `t`, con medio cuadro de margen.
    public func key(at t: Ticks, frame: Ticks) -> Int? {
        let reach = isFrozen ? frame / 2 : Ticks(Double(frame) * speed(at: t) * 0.55) + 1
        return keys.indices.filter { abs(keys[$0].t - t) <= reach }.min { abs(keys[$0].t - t) < abs(keys[$1].t - t) }
    }

    /// Sin fotogramas clave cambia todo el clip; con ellos, crea o ajusta el de este instante.
    public mutating func setPlace(_ new: Place, at t: Ticks, frame: Ticks) {
        if keys.isEmpty { place = new }
        else if let i = key(at: t, frame: frame) { keys[i].place = new }
        else { insertKey(PlaceKey(t: t, place: new)) }
    }

    public mutating func addKey(at t: Ticks, frame: Ticks) {
        if key(at: t, frame: frame) == nil { insertKey(PlaceKey(t: t, place: place(at: t))) }
    }

    private mutating func insertKey(_ k: PlaceKey) {
        keys.append(k)
        keys.sort { $0.t < $1.t }
    }

    public mutating func removeKey(_ i: Int) {
        guard keys.indices.contains(i) else { return }
        let gone = keys.remove(at: i)
        if keys.isEmpty { place = gone.place }
    }
}

extension Placed {
    /// Instante del original (o del congelado) que rige los fotogramas clave.
    public func keyTime(at t: Ticks) -> Ticks {
        let local = min(max(t - start, 0), length)
        return clip.isFrozen ? clip.holdOffset + local : clip.start + map.source(at: local)
    }
    /// Posición en la línea de tiempo de un instante del original.
    public func time(ofKey k: Ticks) -> Ticks {
        start + (clip.isFrozen ? min(max(k - clip.holdOffset, 0), length) : map.local(at: k - clip.start))
    }
}

// MARK: Congelar y reversa

extension Project {
    /// Congela la imagen que hay en `t` y la intercala ahí mismo.
    @discardableResult
    public mutating func freeze(at t: Ticks, for length: Ticks = 2 * ticksPerSecond) -> UUID? {
        let t = snap(t)
        guard let hit = clip(at: t), !hit.clip.isFrozen, t >= hit.start + hit.overlap else { return nil }
        let key = hit.keyTime(at: t), end = hit.clip.start + hit.clip.duration
        var still = hit.clip
        still.id = UUID()
        still.place = hit.clip.place(at: key)
        still.keys = []
        still.ramp = nil
        still.smooth = nil
        still.transition = nil
        still.speed = 1
        // Mitad de un cuadro después del borde, para no caer en el anterior por redondeo.
        still.duration = min(60, hit.clip.duration)
        still.start = min(max(key + min(frame / 2, Ticks(Double(frame) * hit.clip.speed(at: key) / 2)), hit.clip.start), end - still.duration)
        still.hold = max(frame, snap(length))
        still.holdOffset = 0
        guard let i = index(hit.clip.id) else { return nil }
        let after = split(at: t) != nil
        insertClip(still, at: after ? i + 1 : i)
        return still.id
    }

    /// Pasa un clip a su versión en reversa (`media`, ya generada) o de vuelta al original.
    public mutating func reverse(_ id: UUID, using media: MediaRef? = nil) {
        guard let i = index(id) else { return }
        var clip = clips[i]
        let axis: Ticks
        if let origin = self.media.first(where: { $0.id == clip.mediaID })?.origin {
            axis = origin.start + origin.duration
            clip.mediaID = origin.mediaID
        } else if let media, let origin = media.origin, origin.covers(clip) {
            if !self.media.contains(where: { $0.id == media.id }) { self.media.append(media) }
            axis = origin.start + origin.duration
            clip.mediaID = media.id
        } else { return }
        clip.start = max(0, axis - clip.start - clip.duration)
        clip.focus = clip.focus.map { $0.map { FocusPoint(t: axis - $0.t, x: $0.x, y: $0.y) }.reversed() }
        clip.ramp = clip.ramp.map { $0.map { SpeedPoint(t: axis - $0.t, v: $0.v) }.reversed() }
        if !clip.isFrozen { clip.keys = clip.keys.map { PlaceKey(t: axis - $0.t, place: $0.place, ease: $0.ease) }.reversed() }
        (clip.smooth, clip.steady, clip.voiceOnly) = (nil, nil, nil)     // pertenecían al otro archivo
        replaceClip(at: i, with: [clip])
    }

    public func isReversed(_ clip: TimelineClip) -> Bool { media.first { $0.id == clip.mediaID }?.origin != nil }
}
