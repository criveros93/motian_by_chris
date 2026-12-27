import AVFoundation
import Vision

/// Recorrido de algo que se mueve en un video, para que un texto o una capa vaya con él.
public struct Follow: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var t: Ticks                     // tiempo del original
        public var x: Double, y: Double         // centro, 0...1 en la imagen derecha
        public var size: Double                 // tamaño, relativo al primero elegido
        public init(t: Ticks, x: Double, y: Double, size: Double = 1) { self.t = t; self.x = x; self.y = y; self.size = size }
    }
    public var mediaID: UUID
    public var points: [Point]
    public var anchor = CGPoint(x: 0.5, y: 0.5)     // dónde estaba en el lienzo al elegirlo
    public var resize = false                       // crecer cuando se acerca
    public init(mediaID: UUID, points: [Point]) { self.mediaID = mediaID; self.points = points }

    func at(_ t: Ticks) -> Point? {
        guard let first = points.first, let last = points.last else { return nil }
        if t <= first.t { return first }
        if t >= last.t { return last }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if points[m].t <= t { lo = m } else { hi = m } }
        let a = points[lo], b = points[hi], k = Double(t - a.t) / Double(max(b.t - a.t, 1))
        return Point(t: t, x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k, size: a.size + (b.size - a.size) * k)
    }
}

extension LayerSpec {
    /// Punto de la imagen (0...1) que se ve en un punto del lienzo.
    func picturePoint(_ p: CGPoint, at t: Ticks) -> CGPoint {
        let local = min(max(t - start, 0), length)
        let place = clip.place(at: placed.keyTime(at: start + local)).inverse(canvas)
        let q = cameraMove(p, local: local).applying(canvasToSource(at: local, place: place, fill: clip.fill)).applying(orientedToSource.inverted())
        return CGPoint(x: q.x / mediaSize.width, y: q.y / mediaSize.height)
    }

    /// Dónde queda en el lienzo un punto de la imagen (0...1).
    func canvasPoint(_ p: CGPoint, at t: Ticks) -> CGPoint {
        let local = min(max(t - start, 0), length)
        let place = clip.place(at: placed.keyTime(at: start + local)).inverse(canvas)
        let source = CGPoint(x: p.x * mediaSize.width, y: p.y * mediaSize.height).applying(orientedToSource)
        let goal = source.applying(canvasToSource(at: local, place: place, fill: clip.fill).inverted())
        // Deshacer el movimiento de cámara de los efectos, por aproximaciones.
        var guess = goal
        for _ in 0..<10 {
            let seen = cameraMove(guess, local: local)
            guess = CGPoint(x: guess.x + goal.x - seen.x, y: guess.y + goal.y - seen.y)
        }
        return guess
    }

    /// Igual que `cameraMove` en el shader, salvo el temblor al azar.
    private func cameraMove(_ p: CGPoint, local: Ticks) -> CGPoint {
        func k(_ fx: FX) -> Double { Double(recipe[fx.rawValue]) }
        guard FX.camera.contains(where: { recipe[$0.rawValue] != 0 }) else { return p }
        let t = Double(local) / Double(ticksPerSecond), prog = Double(local) / Double(max(length, 1))
        let w = Double(canvas.width), h = Double(canvas.height), unit = min(w, h) / 1080
        let beat = (t * 2).truncatingRemainder(dividingBy: 1)
        var zoom = 1 + 0.25 * k(.zoomIn) * prog + 0.25 * k(.zoomOut) * (1 - prog) + 0.07 * k(.pulse) * exp(-5 * beat)
        zoom += 0.05 * k(.handheld) + 0.07 * k(.shake) + 0.16 * k(.sway) + 0.18 * k(.pan) + 0.32 * k(.spin)
        zoom += 0.35 * k(.bounce) * exp(-4.5 * t) * abs(cos(11 * t))
        let angle = 0.035 * k(.sway) * sin(t * 1.7) + 0.16 * k(.spin) * (prog - 0.5)
        var ox = k(.handheld) * 13 * unit * (sin(t * 1.9) + 0.6 * sin(t * 3.7 + 1))
        let oy = k(.handheld) * 13 * unit * (cos(t * 1.5) + 0.6 * sin(t * 4.1 + 2))
        ox += k(.pan) * (prog - 0.5) * 0.14 * w
        let x = Double(p.x) - w / 2, y = Double(p.y) - h / 2
        let d = min(max((hypot(x, y) / (0.5 * hypot(w, h)) - 0.15), 0), 1)
        zoom *= 1 + 0.55 * k(.dolly) * prog * d * d * (3 - 2 * d)
        let s = sin(angle), c = cos(angle)
        return CGPoint(x: w / 2 + (c * x - s * y) / zoom + ox, y: h / 2 + (s * x + c * y) / zoom + oy)
    }
}

/// Un recorrido junto a los clips donde se ve.
struct Follower {
    let follow: Follow
    let layers: [LayerSpec]

    init?(_ follow: Follow?, in all: [LayerSpec]) {
        guard let follow else { return nil }
        let mine = all.filter { $0.clip.mediaID == follow.mediaID }
        guard !mine.isEmpty, !follow.points.isEmpty else { return nil }
        self.follow = follow
        layers = mine
    }

    /// Desplazamiento en el lienzo (0...1) y cambio de tamaño en el instante `t`.
    func shift(at t: Ticks) -> (x: Double, y: Double, scale: Double) {
        // Si en ese instante no se ve el video seguido, vale el momento más cercano.
        func away(_ l: LayerSpec) -> Ticks { t < l.start ? l.start - t : t >= l.start + l.length ? t - l.start - l.length + 1 : 0 }
        guard let layer = layers.min(by: { away($0) < away($1) }) else { return (0, 0, 1) }
        let time = min(max(t, layer.start), layer.start + layer.length)
        let source = layer.clip.start + layer.placed.map.source(at: time - layer.start)
        guard let p = follow.at(source) else { return (0, 0, 1) }
        let c = layer.canvasPoint(CGPoint(x: p.x, y: p.y), at: time)
        return (c.x / layer.canvas.width - follow.anchor.x, c.y / layer.canvas.height - follow.anchor.y, follow.resize ? max(p.size, 0.05) : 1)
    }
}

/// Encuentra y sigue lo que hay en un punto de la imagen.
public enum Tracker {
    enum Kind { case face, person, animal, thing }

    static func find(_ kind: Kind, in image: CVPixelBuffer) -> [CGRect] {
        let request: VNRequest
        switch kind {
        case .face: request = VNDetectFaceRectanglesRequest()
        case .person:
            let r = VNDetectHumanRectanglesRequest()
            r.upperBodyOnly = false
            request = r
        case .animal: request = VNRecognizeAnimalsRequest()
        case .thing: return []
        }
        try? VNImageRequestHandler(cvPixelBuffer: image).perform([request])
        return (request.results ?? []).compactMap { ($0 as? VNDetectedObjectObservation).flatMap { $0.confidence > 0.3 ? $0.boundingBox : nil } }
    }

    /// Lo que hay en el punto (0...1, origen arriba): cara, persona o animal; si no, un recuadro alrededor.
    static func target(_ image: CVPixelBuffer, at p: CGPoint) -> (Kind, CGRect) {
        let q = CGPoint(x: p.x, y: 1 - p.y)     // Vision mide desde abajo
        for kind in [Kind.face, .person, .animal] {
            let hits = find(kind, in: image).filter { $0.insetBy(dx: -$0.width * 0.05, dy: -$0.height * 0.05).contains(q) }
            if let hit = hits.min(by: { $0.width * $0.height < $1.width * $1.height }) { return (kind, hit) }
        }
        let w = CGFloat(CVPixelBufferGetWidth(image)), h = CGFloat(CVPixelBufferGetHeight(image)), side = min(w, h) * 0.18
        return (.thing, CGRect(x: q.x - side / w / 2, y: q.y - side / h / 2, width: side / w, height: side / h)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    /// Sigue el punto hacia delante y hacia atrás por todo el tramo. `at` y el resultado, en tiempo del original.
    public static func run(_ media: Media, from start: Ticks, length: Ticks, at t0: Ticks, point: CGPoint,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [Follow.Point] {
        let work = Task.detached(priority: .userInitiated) {
            try await follow(media, start, start + length, t0, point, progress)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Un sentido del recorrido. Con caras, personas y animales se busca de nuevo en cada cuadro;
    /// el rastreador de Vision cubre los cuadros en que no se reconocen. Lo demás se sigue comparando su dibujo.
    private final class Trail {
        let kind: Kind
        var box: CGRect
        var boxes: [(t: Ticks, box: CGRect)] = []
        var speed = CGPoint.zero
        var missing = 0
        private var request: VNTrackObjectRequest?
        private var handler = VNSequenceRequestHandler()
        private let matcher: Matcher?
        private let first: CGRect
        var isLost: Bool { matcher?.isGone ?? false }

        init(_ kind: Kind, _ box: CGRect, _ matcher: Matcher?) {
            (self.kind, self.box, first, self.matcher) = (kind, box, box, matcher)
            if matcher == nil { restart() }
        }

        private func restart() {
            // Vision limita cuántos objetos sigue a la vez: el anterior se da por terminado.
            request?.isLastFrame = true
            handler = VNSequenceRequestHandler()
            let r = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: box))
            r.trackingLevel = .accurate
            request = r
        }

        func step(_ image: CVPixelBuffer, _ t: Ticks) {
            guard !isLost else { return }
            if let matcher {
                guard let c = matcher.next(image) else { return }
                let w = first.width * matcher.scale, h = first.height * matcher.scale
                box = CGRect(x: c.x - w / 2, y: 1 - c.y - h / 2, width: w, height: h)
                boxes.append((t, box))
                return
            }
            var next: CGRect?
            do {
                let expected = box.offsetBy(dx: speed.x, dy: speed.y)
                func gap(_ r: CGRect) -> CGFloat {
                    hypot((r.midX - expected.midX) / max(box.width, r.width), (r.midY - expected.midY) / max(box.height, r.height))
                }
                // Cuanto más tiempo sin verlo, más lejos puede haber reaparecido.
                let reach = 0.5 + min(CGFloat(missing) * 0.03, 1)
                next = Tracker.find(kind, in: image).filter { gap($0) < reach }.min { gap($0) < gap($1) }
                if next != nil, missing > 0 { box = next!; restart() }
            }
            if next == nil, missing == 0, let request {
                request.inputObservation = VNDetectedObjectObservation(boundingBox: box)
                try? handler.perform([request], on: image)
                if let found = request.results?.first as? VNDetectedObjectObservation, found.confidence > 0.6 {
                    request.inputObservation = found
                    next = found.boundingBox
                }
            }
            guard let next else { missing += 1; speed = .zero; return }
            missing = 0
            speed = CGPoint(x: (next.midX - box.midX) * 0.6 + speed.x * 0.4, y: (next.midY - box.midY) * 0.6 + speed.y * 0.4)
            box = next
            boxes.append((t, next))
        }
    }

    private static func follow(_ media: Media, _ start: Ticks, _ end: Ticks, _ t0: Ticks, _ point: CGPoint,
                               _ progress: @escaping @Sendable (Double) -> Void) async throws -> [Follow.Point] {
        let side: CGFloat = 720, total = Double(max(end - start, 1))
        let image = try await Frames.one(media, at: t0, side: side)
        let (kind, box) = target(image, at: point)
        guard box.width > 0, box.height > 0 else { throw MotianError.message("Click inside the picture") }
        // El texto va con el punto elegido, no con el centro del recuadro.
        let off = CGPoint(x: (point.x - box.midX) / box.width, y: (1 - point.y - box.midY) / box.height)
        func matcher() throws -> Matcher? {
            guard kind == .thing else { return nil }
            let c = CGPoint(x: box.midX, y: 1 - box.midY), w = CGFloat(CVPixelBufferGetWidth(image)), h = CGFloat(CVPixelBufferGetHeight(image))
            guard let m = Matcher(image, center: c, side: max(box.width * w, box.height * h)) else {
                throw MotianError.message("There's nothing to hold on to there. Try clicking something with more contrast.")
            }
            return m
        }
        let ahead = Trail(kind, box, try matcher()), behind = Trail(kind, box, try matcher())
        try await Frames.read(media, from: t0, length: max(end - t0, 1), side: side) { image, t in
            ahead.step(image, t)
            progress(Double(t - t0) / total)
        }
        // Hacia atrás se lee por trozos, para no guardar todo el video en memoria.
        var stop = t0
        while stop > start, !behind.isLost {
            let from = max(start, stop - ticksPerSecond), limit = stop
            var batch: [(CVPixelBuffer, Ticks)] = []
            try await Frames.read(media, from: from, length: limit - from, side: side) { image, t in if t < limit { batch.append((image, t)) } }
            let frames = batch
            batch = []
            try await onOwnThread { stop in for (image, t) in frames.reversed() { try stop.check(); behind.step(image, t) } }
            stop = from
            progress(1 - Double(stop - start) / total)
        }
        func located(_ t: Ticks, _ b: CGRect) -> Follow.Point {
            let x: CGFloat = b.midX + off.x * b.width, y: CGFloat = b.midY + off.y * b.height
            let grown: CGFloat = (b.width / box.width) * (b.height / box.height)
            return Follow.Point(t: t, x: Double(x), y: Double(1 - y), size: Double(grown).squareRoot())
        }
        var all: [Follow.Point] = behind.boxes.reversed().map { located($0.t, $0.box) }
        all += ahead.boxes.map { located($0.t, $0.box) }
        guard all.count > 1 else { throw MotianError.message("Couldn't follow that. Try clicking something with more contrast.") }
        return smooth(all)
    }

    /// Quita el temblor del seguimiento sin retrasarlo.
    static func smooth(_ p: [Follow.Point]) -> [Follow.Point] {
        /// Promedio alrededor de cada cuadro, con la misma distancia a ambos lados.
        func mean(_ i: Int, _ seconds: Double, _ path: KeyPath<Follow.Point, Double>) -> Double {
            let half = min(Ticks(seconds * Double(ticksPerSecond)), p[i].t - p[0].t, p.last!.t - p[i].t)
            var sum = p[i][keyPath: path], total = 1.0
            for step in [-1, 1] {
                var k = i + step
                while p.indices.contains(k), abs(p[k].t - p[i].t) <= half {
                    let d = Double(p[k].t - p[i].t) / Double(max(half, 1)), w = exp(-2 * d * d)
                    sum += p[k][keyPath: path] * w
                    total += w
                    k += step
                }
            }
            return sum / total
        }
        return p.indices.map { Follow.Point(t: p[$0].t, x: mean($0, 0.1, \.x), y: mean($0, 0.1, \.y), size: mean($0, 0.3, \.size)) }
    }
}

extension Render {
    /// Punto de la imagen (0...1) bajo un punto del lienzo (0...1) en el video principal, y el instante del original.
    public static func pick(_ project: Project, _ library: Library, at t: Ticks, point: CGPoint) -> (clip: TimelineClip, time: Ticks, point: CGPoint)? {
        guard let p = project.clip(at: t), let m = library.media[p.clip.mediaID] else { return nil }
        let canvas = canvasSize(project, library.media)
        let q = spec(p, m, canvas, library).picturePoint(CGPoint(x: point.x * canvas.width, y: point.y * canvas.height), at: t)
        guard q.x >= 0, q.y >= 0, q.x <= 1, q.y <= 1 else { return nil }
        return (p.clip, p.clip.start + p.map.source(at: t - p.start), q)
    }
}

extension Render {
    /// Cuánto mueve el seguimiento a un texto o capa en `t` (0...1 del lienzo), para dibujar su marco.
    public static func shift(_ follow: Follow?, _ project: Project, _ library: Library, at t: Ticks) -> (x: Double, y: Double, scale: Double) {
        guard follow != nil else { return (0, 0, 1) }
        let canvas = canvasSize(project, library.media)
        let specs = project.layout().compactMap { p in library.media[p.clip.mediaID].map { spec(p, $0, canvas, library) } }
        return Follower(follow, in: specs)?.shift(at: t) ?? (0, 0, 1)
    }

    fileprivate static func spec(_ p: Placed, _ m: Media, _ canvas: CGSize, _ library: Library) -> LayerSpec {
        LayerSpec(trackID: 1, recipe: p.clip.look.parameters, kind: m.kind, orientedToSource: m.orientedToSource, mediaSize: m.size, canvas: canvas,
                  placed: p, steady: p.clip.isSteady ? p.clip.steady.flatMap { library.steady[$0]?.tuned(p.clip) } : nil)
    }
}
