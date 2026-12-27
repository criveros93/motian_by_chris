import Foundation

/// Lo que se puede usar de una canción para cortar, en tiempo de la canción.
public struct Rhythm: Equatable, Sendable {
    public var beats: [Ticks] = []          // pulsos; si la música no tiene ritmo fijo, sus golpes más claros
    public var bars: [Ticks] = []           // primer pulso de cada compás de cuatro
    public var moments: [Ticks] = []        // cambios grandes de intensidad: entradas, caídas, estribillos
    public var isSteady = true
    public init() {}

    /// Pulsos por minuto; nil sin ritmo fijo.
    public var tempo: Int? {
        guard isSteady, beats.count > 4 else { return nil }
        let gaps = zip(beats, beats.dropFirst()).map { $1 - $0 }.sorted()
        // Promedio de las separaciones normales: una sola está redondeada a 12 ms y movería el resultado.
        let middle = Double(gaps[gaps.count / 2]), usual = gaps.map(Double.init).filter { abs($0 / middle - 1) < 0.1 }
        return Int((60 * Double(ticksPerSecond) * Double(usual.count) / usual.reduce(0, +)).rounded())
    }

    public func times(_ pace: BeatPace) -> [Ticks] {
        switch pace {
        case .beat: beats
        case .two:
            // Contando desde el inicio de un compás, para caer en los pulsos fuertes.
            beats.enumerated().filter { ($0.offset - (bars.first.flatMap { beats.firstIndex(of: $0) } ?? 0)) % 2 == 0 }.map(\.element)
        case .bar: bars
        case .moments: moments
        }
    }
}

public enum BeatPace: String, CaseIterable, Identifiable, Sendable {
    case beat, two, bar, moments
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .beat: "Every Beat"
        case .two: "Every 2 Beats"
        case .bar: "Every 4 Beats"
        case .moments: "Big Moments"
        }
    }
}

extension Rhythm {
    /// `strength` y `level`: fuerza del ataque y volumen en cada pulso.
    init(beats: [Ticks], strength: [Float], level: [Float], isSteady: Bool) {
        self.beats = beats
        self.isSteady = isSteady
        guard beats.count >= 4 else { bars = beats; return }
        if isSteady {
            let phase = (0..<4).max { a, b in
                func mean(_ p: Int) -> Float {
                    let v = stride(from: p, to: strength.count, by: 4).map { strength[$0] }
                    return v.reduce(0, +) / Float(max(v.count, 1))
                }
                return mean(a) < mean(b)
            }!
            bars = stride(from: phase, to: beats.count, by: 4).map { beats[$0] }
        } else { bars = stride(from: 0, to: beats.count, by: 4).map { beats[$0] } }

        // Un gran momento: los cuatro pulsos siguientes suenan claramente distinto a los cuatro anteriores.
        let change = beats.indices.map { i -> Float in
            guard i >= 2, i + 2 <= level.count else { return 0 }
            let before = level[max(0, i - 4)..<i], after = level[i..<min(level.count, i + 4)]
            let a = before.reduce(0, +) / Float(before.count), b = after.reduce(0, +) / Float(after.count)
            return abs(20 * log10(max(b, 1e-4) / max(a, 1e-4)))
        }
        moments = beats.indices.filter { i in
            change[i] > 3 && !(max(0, i - 4)..<min(beats.count, i + 5)).contains { change[$0] > change[i] || (change[$0] == change[i] && $0 < i) }
        }.map { beats[$0] }
    }
}

extension MusicClip {
    /// Lleva instantes de la canción a la línea de tiempo.
    public func onTimeline(_ times: [Ticks]) -> [Ticks] {
        times.filter { $0 >= start && $0 < start + duration }.map { at + $0 - start }
    }
}

extension Project {
    /// Corta el video en los instantes dados. Con `zoom`, uno de cada dos trozos se acerca un poco para que el corte se note.
    @discardableResult
    public mutating func cut(at times: [Ticks], zoom: Bool = false) -> Int {
        var made = 0, near = Set<UUID>()        // trozos ya acercados
        let shortest = max(3 * frame, ticksPerSecond / 4)
        for t in times.sorted() {
            guard let hit = clip(at: snap(t)), snap(t) - hit.start - hit.overlap >= shortest, hit.end - snap(t) >= shortest,
                  let right = split(at: t) else { continue }
            made += 1
            guard zoom else { continue }
            // El trozo derecho hereda el acercamiento del izquierdo: se alterna.
            let factor = near.contains(hit.clip.id) ? 1 / 1.15 : 1.15
            if factor > 1 { near.insert(right) }
            update(right) { c in
                c.place.scale *= factor
                for i in c.keys.indices { c.keys[i].place.scale *= factor }
            }
        }
        return made
    }

    /// Recorta o alarga cada clip para que sus uniones caigan en el instante más cercano de la lista.
    @discardableResult
    public mutating func align(to times: [Ticks]) -> Int {
        var moved = 0, last: Ticks = 0
        let shortest = max(4 * frame, ticksPerSecond / 5)
        for i in clips.indices.dropLast() {
            func joint(_ p: Project) -> Ticks { let n = p.layout()[i + 1]; return n.start + n.overlap / 2 }
            let now = joint(self)
            let options = times.map(snap).filter { $0 >= last + shortest }.sorted { abs($0 - now) < abs($1 - now) }
            for t in options.prefix(8) {
                var p = self
                for _ in 0..<3 where joint(p) != t { p.trim(clips[i].id, endBy: t - joint(p)) }     // las rampas necesitan afinar
                // Si no hay más video para alargar, se prueba el siguiente instante más cercano.
                guard abs(joint(p) - t) <= frame, p.length(p.clips[i]) >= shortest else { continue }
                if p != self { moved += 1 }
                self = p
                break
            }
            last = joint(self)
        }
        return moved
    }
}
