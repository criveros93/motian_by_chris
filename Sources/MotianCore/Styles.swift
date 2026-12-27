import Foundation

/// Un estilo completo: color, luz, movimiento, transiciones, textos y ritmo.
public struct MovieStyle: Identifiable, Sendable {
    public let id: String, name: String, summary: String
    let effects: [(String, Float)]
    let motion: [String]                    // se alternan clip a clip
    let transitions: [TransitionKind?]      // nil: corte directo
    let overlap: Double                     // segundos
    let pace: Double                        // segundos por toma
    let title: TitleStyle, animation: TitleAnimation
    let clipVolume: Float, musicVolume: Float
    let slowEvery: Int                      // 0: sin cámara lenta
    public let aspect: Aspect
    public var previewEffect: String { effects[0].0 }

    private init(_ id: String, _ name: String, _ summary: String, _ effects: [(String, Float)], motion: [String],
                 transitions: [TransitionKind?], overlap: Double, pace: Double, title: TitleStyle, animation: TitleAnimation,
                 clip: Float, music: Float, slowEvery: Int = 0, aspect: Aspect = .auto) {
        (self.id, self.name, self.summary, self.effects, self.motion) = (id, name, summary, effects, motion)
        (self.transitions, self.overlap, self.pace, self.title, self.animation) = (transitions, overlap, pace, title, animation)
        (clipVolume, musicVolume, self.slowEvery, self.aspect) = (clip, music, slowEvery, aspect)
    }

    public static func find(_ id: String) -> MovieStyle? { all.first { $0.id == id } }

    public static let all: [MovieStyle] = [
        .init("cinematic", "Cinematic", "Film color, slow camera moves", [("film35", 0.8), ("bars", 1)], motion: ["zoomIn", "zoomOut"],
              transitions: [.dissolve, nil], overlap: 0.6, pace: 3.2, title: .cinema, animation: .fade, clip: 0.35, music: 0.7, slowEvery: 3),
        .init("trailer", "Trailer", "Bold contrast and dramatic cuts", [("blockbuster", 0.9), ("bars", 1)], motion: ["zoomIn"],
              transitions: [.black, nil, .flash, nil], overlap: 0.4, pace: 2, title: .cinema, animation: .fade, clip: 0.2, music: 0.8, slowEvery: 4),
        .init("travel", "Travel", "Warm light and lively transitions", [("golden", 0.65)], motion: ["zoomIn", "pan", "zoomOut"],
              transitions: [.whip, nil, .zoom, .slide], overlap: 0.35, pace: 2, title: .impact, animation: .pop, clip: 0.3, music: 0.7),
        .init("vlog", "Vlog", "Clean and natural, keeps your voice", [("pastel", 0.25)], motion: [],
              transitions: [nil, nil, .slide], overlap: 0.35, pace: 4, title: .clean, animation: .rise, clip: 1, music: 0.15),
        .init("wedding", "Wedding", "Soft, romantic, slow motion", [("romantic", 0.7), ("bloom", 0.4)], motion: ["zoomIn", "zoomOut"],
              transitions: [.dissolve, .dissolve, .leak], overlap: 0.9, pace: 3.6, title: .elegant, animation: .fade, clip: 0.2, music: 0.75, slowEvery: 2),
        .init("reel", "Reel", "Vertical, fast, on the beat", [("tealOrange", 0.7)], motion: ["pulse"],
              transitions: [.zoom, nil, .whip, nil, .spin, nil], overlap: 0.25, pace: 1.1, title: .impact, animation: .pop, clip: 0.15, music: 0.85,
              aspect: .vertical),
        .init("memories", "Memories", "Nostalgic Super 8 look", [("super8", 0.85)], motion: [],
              transitions: [.burn, .leak, .dissolve], overlap: 0.6, pace: 3, title: .typewriter, animation: .fade, clip: 0.3, music: 0.7),
        .init("action", "Action", "Gritty, shaky, high energy", [("bleach", 0.7)], motion: ["shake", "speedBlur"],
              transitions: [nil, .whip, nil, .glitch], overlap: 0.25, pace: 1.3, title: .retro, animation: .pop, clip: 0.45, music: 0.8, slowEvery: 5),
    ]

    func look(_ base: Look, clip n: Int) -> Look {
        var look = base
        look.clearEffects()
        for (id, intensity) in effects { look.toggle(id); look.setIntensity(intensity, of: id) }
        if !motion.isEmpty { look.toggle(motion[n % motion.count]) }
        return look
    }

    func transition(_ n: Int) -> Transition? {
        transitions[n % transitions.count].map { Transition(kind: $0, duration: Ticks(overlap * Double(ticksPerSecond))) }
    }
}

extension Project {
    /// Viste el proyecto con un estilo. Conserva cortes, ajustes manuales, velocidad y sonido.
    public mutating func apply(_ style: MovieStyle) {
        for (n, clip) in clips.enumerated() {
            update(clip.id) {
                $0.look = style.look($0.look, clip: n)
                $0.transition = n == 0 ? nil : style.transition(n - 1)
            }
        }
        for i in titles.indices where !titles[i].isCaption {
            titles[i].style = style.title
            titles[i].animation = style.animation
        }
    }

    /// Conserva solo los tramos dados (en tiempo del original) de un clip.
    public mutating func keep(_ ranges: [Range<Ticks>], of id: UUID) {
        guard let i = index(id) else { return }
        let clip = clips[i], end = clip.start + clip.duration
        let minimum = Ticks(Double(frame) * clip.speed * 3)
        var parts: [TimelineClip] = []
        for r in ranges {
            let a = max(r.lowerBound, clip.start), b = min(r.upperBound, end)
            guard b - a >= minimum else { continue }
            var part = clip
            if !parts.isEmpty { part.id = UUID(); part.transition = nil }
            part.start = a
            part.duration = b - a
            parts.append(part)
        }
        if !parts.isEmpty { replaceClip(at: i, with: parts) }
    }
}

public struct AutoMovie: Sendable {
    public var style: MovieStyle
    public var length: Ticks?       // nil: tan larga como dé el material
    public var aspect: Aspect
    public var title: String
    public var song: MediaRef?
    public var beats: [Ticks]

    public init(style: MovieStyle, length: Ticks?, aspect: Aspect, title: String, song: MediaRef? = nil, beats: [Ticks] = []) {
        (self.style, self.length, self.aspect, self.title, self.song, self.beats) = (style, length, aspect, title, song, beats)
    }

    struct Window { let media: Int; let start: Ticks; let length: Ticks; let score: Float }

    /// Arma un primer corte con los mejores momentos. Todo queda editable.
    public func build(media: [MediaRef], facts: [UUID: (fps: Float, landscape: Bool)], analysis: [UUID: Analysis]) throws -> Project {
        var p = Project()
        p.media = media
        p.canvas = aspect
        // A 30 o menos, un video de 60 se ve en cámara lenta sin inventar cuadros.
        let fps = facts.values.map { min($0.fps, 30) }.max() ?? 30
        p.setRate(fps)
        let frame = p.frame, second = ticksPerSecond
        func snap(_ t: Double) -> Ticks { Ticks((t / Double(frame)).rounded()) * frame }
        let overlap = snap(style.overlap * Double(second) / 2) * 2
        let pace = style.pace * Double(second)

        // Pulsos sobre los que se corta: los de la canción o, sin ella, un ritmo fijo.
        let usable = media.reduce(0) { $0 + $1.duration }
        let goal = min(length ?? usable, song?.duration ?? .max, 600 * second)
        var grid = beats.map { snap(Double($0)) }.filter { $0 > 0 && $0 < goal }
        let steady = grid.count >= 4
        if !steady { grid = stride(from: pace / 2, to: Double(goal), by: pace / 2).map(snap) }
        if steady, let last = grid.last, let before = grid.dropLast().last, last > before {     // la canción puede terminar sin pulsos claros
            var t = last + (last - before)
            while t < goal { grid.append(t); t += last - before }
        }
        grid.append(snap(Double(goal)))

        // Cada toma pide un poco más que el ritmo, para poder estirarse hasta el pulso.
        // Con poco material se conforma con tomas más justas.
        let wanted = max(1, Int((Double(goal) / pace).rounded(.up)))
        var picks: [Window] = []
        for stretch in [1.35, 1.15, 1, 0.8] where picks.count < wanted {
            let tighter = choose(wanted, length: Ticks(pace * stretch) + overlap, media, analysis)
            if tighter.count > picks.count { picks = tighter }
        }
        guard !picks.isEmpty else { throw MotianError.message("There isn't enough video to make a movie") }

        var clips: [TimelineClip] = [], cut: Ticks = 0
        for (n, pick) in picks.enumerated() {
            guard cut < goal else { break }
            let ref = media[pick.media]
            let into = n == 0 ? nil : style.transition(n - 1)
            let after = style.transition(n)
            // Los cortes caen a mitad de la transición: cada clip aporta media de cada lado.
            let head = into == nil || clips.isEmpty ? 0 : overlap / 2, tail = after == nil ? 0 : overlap / 2
            let slow = style.slowEvery > 0 && n % style.slowEvery == style.slowEvery - 1
                && (facts[ref.id]?.fps ?? 30) >= 1.9 * Float(p.fps)
            let speed = slow ? 0.5 : 1.0
            let room = Ticks(Double(pick.length) / speed) / frame * frame - head - tail
            let target = Double(cut) + pace
            let end = grid.filter { $0 > cut && $0 - cut <= room }.min { abs(Double($0) - target) < abs(Double($1) - target) }
                ?? cut + min(room, snap(pace))
            let length = end - cut + head + tail
            guard end > cut, length > overlap * 2 || overlap == 0 || length > overlap + frame * 4 else { continue }
            var clip = TimelineClip(mediaID: ref.id, start: pick.start, duration: Ticks(Double(length) * speed))
            clip.speed = speed
            clip.transition = clips.isEmpty ? nil : into.map { Transition(kind: $0.kind, duration: overlap) }
            clip.volume = song == nil ? 1 : style.clipVolume
            clip.look = style.look(Look(), clip: clips.count)
            if let a = analysis[ref.id] {
                let e = a.enhancement(from: clip.start, length: clip.duration)
                (clip.look.exposure, clip.look.temperature) = (e.exposure, e.temperature)
                (clip.look.contrast, clip.look.saturation) = (e.contrast, e.saturation)
                if aspect != .auto {
                    clip.fill = true
                    clip.focus = a.focusPath()
                }
            }
            clips.append(clip)
            cut = end
        }
        guard !clips.isEmpty else { throw MotianError.message("There isn't enough video to make a movie") }
        p.replaceClips(clips)

        let total = p.duration, text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            var t = Title(at: min(snap(0.3 * Double(second)), total / 4 / frame * frame))
            t.text = text
            t.style = style.title
            // Que el título no tape al protagonista.
            let first = clips[0], seen = analysis[first.mediaID]?.samples(from: first.start, length: first.duration) ?? []
            let heights = seen.compactMap { $0.subject.map { Double($0.midY) } }
            if !heights.isEmpty, aspect == .auto { t.y = heights.reduce(0, +) / Double(heights.count) > 0.42 ? 0.16 : 0.82 }
            t.animation = style.animation
            t.duration = max(frame, min(3 * second, (total - t.at) / frame * frame))
            p.titles = [t]
        }
        if let song {
            var m = MusicClip(file: song, at: 0)
            m.duration = min(song.duration, total)
            m.volume = style.musicVolume
            m.fadeOut = min(2 * second, total / 4)
            p.music = [m]
        }
        return p
    }

    /// Las mejores ventanas, repartidas entre los videos y en su orden original.
    func choose(_ count: Int, length: Ticks, _ media: [MediaRef], _ analysis: [UUID: Analysis]) -> [Window] {
        let all = media.flatMap { analysis[$0.id]?.samples ?? [] }
        let sharp = all.map(\.sharpness).sorted()
        let reference = sharp.isEmpty ? 1 : max(sharp[sharp.count * 9 / 10], 0.0001)
        func score(_ s: Analysis.Sample) -> Float {
            var v = 0.45 * min(1, s.sharpness / reference)
            if let b = s.subject { v += (s.isLiving ? 0.4 : 0.12) * min(1, 0.4 + Float(b.width * b.height) * 3) }
            v += 0.15 * min(1, s.motion / 0.05)
            if s.motion > 0.18 { v -= 0.25 }                        // sacudida o barrido
            if s.middle < 0.07 || s.middle > 0.88 { v -= 0.4 }      // casi negro o quemado
            return v
        }
        var windows: [Window] = []
        for (i, ref) in media.enumerated() {
            guard let samples = analysis[ref.id]?.samples, !samples.isEmpty else { continue }
            let size = min(length, ref.duration)
            for s in samples {
                let start = min(max(0, s.time - ticksPerSecond / 4), ref.duration - size)
                let inside = samples.filter { $0.time >= start && $0.time < start + size }
                let mean = inside.isEmpty ? score(s) : inside.map(score).reduce(0, +) / Float(inside.count)
                windows.append(Window(media: i, start: start, length: size, score: mean))
            }
        }
        var picked: [Window] = [], used = [Int](repeating: 0, count: media.count)
        while picked.count < count {
            let free = windows.filter { w in
                !picked.contains { $0.media == w.media && w.start < $0.start + $0.length && $0.start < w.start + w.length }
            }
            // Primero uno de cada video; después manda la calidad, con premio a la variedad.
            let fresh = free.filter { used[$0.media] == 0 }
            guard let best = (fresh.isEmpty ? free : fresh).max(by: {
                $0.score - 0.06 * Float(used[$0.media]) < $1.score - 0.06 * Float(used[$1.media])
            }) else { break }
            picked.append(best)
            used[best.media] += 1
        }
        return picked.sorted { ($0.media, $0.start) < ($1.media, $1.start) }
    }
}
