// Verificación del motor.
//   MotianCLI efectos      <salida.jpg> <video> [segundo]
//   MotianCLI transiciones <salida.jpg> <video> <video>
//   MotianCLI lenta        <carpeta> <video> [segundo]
//   MotianCLI pelicula     <carpeta> <estilo> <canción o -> <video>...
//   MotianCLI voz          <idioma> <video>
//   MotianCLI herramientas <carpeta> <video> [segundo]
//   MotianCLI rampa        <carpeta> <video> <segundo> <rampa> [mudo]
//   MotianCLI capas        <salida.jpg> <video> <segundo> <x> <y>   (qué seguir, 0...1)
//   MotianCLI ritmo        - <canción>...
//   MotianCLI union        <carpeta> <canción o -> <video>...
import AppKit
import AVFoundation
import MotianCore

func sheet(_ cells: [(String, CGImage)], columns: Int, cell: CGFloat, to path: String) throws {
    let ratio = CGFloat(cells[0].1.height) / CGFloat(cells[0].1.width)
    let h = cell * ratio + 18, rows = (cells.count + columns - 1) / columns
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell) * columns, pixelsHigh: Int(h) * rows,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    for (i, item) in cells.enumerated() {
        let x = CGFloat(i % columns) * cell, y = CGFloat(rows - 1 - i / columns) * CGFloat(Int(h))
        NSImage(cgImage: item.1, size: .zero).draw(in: NSRect(x: x, y: y + 18, width: cell - 2, height: cell * ratio))
        (item.0 as NSString).draw(at: NSPoint(x: x + 3, y: y + 2), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white])
    }
    try rep.representation(using: .jpeg, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

/// Proyecto con los videos dados, de `seconds` segundos cada uno.
func build(_ paths: [String], from: Ticks, seconds: Ticks) async throws -> (Project, Library) {
    var project = Project(), library = Library()
    for path in paths {
        let m = try await Media(url: URL(fileURLWithPath: path)), ref = m.reference()
        project.media.append(ref)
        library.media[ref.id] = m
        let id = project.insert(mediaID: ref.id, sourceFPS: m.fps)!
        project.trim(id, startBy: from, endBy: from + seconds * ticksPerSecond - m.duration)
        print(ref.name, m.codec, m.kind.name, m.size, m.fps)
    }
    return (project, library)
}

let args = CommandLine.arguments
guard args.count > 3 else { print("uso: ver el inicio de Sources/MotianCLI/main.swift"); exit(2) }
let out = args[2]
let started = Date()
setvbuf(stdout, nil, _IONBF, 0)

switch args[1] {
case "capas":
    let second = Ticks(Double(args[4])! * 60_000), point = CGPoint(x: Double(args[5])!, y: Double(args[6])!)
    var (p, library) = try await build([args[3]], from: second, seconds: 4)
    let id = p.clips[0].id, media = p.clips[0].mediaID, m = library.media[media]!, start = p.clips[0].start
    var mark = Date()
    let span = Span(mediaID: media, start: start, duration: p.clips[0].duration, factor: 0)
    library.mattes[span] = try await Matte.make(span, media: m) { _ in }
    print("silueta de 4 s:", Date().timeIntervalSince(mark), "s")
    mark = Date()
    let path = try await Tracker.run(m, from: start, length: p.clips[0].duration, at: start + 2 * ticksPerSecond, point: point) { _ in }
    print("seguimiento de 4 s:", Date().timeIntervalSince(mark), "s;", path.count, "cuadros")
    var follow = Follow(mediaID: media, points: path)
    follow.anchor = CGPoint(x: 0.5, y: 0.5)
    var cells: [(String, CGImage)] = []
    func shoot(_ name: String, _ p: Project, _ t: Double) async throws {
        cells.append((name, try await Render(project: p, library: library).frame(at: Ticks(t * 60_000))))
    }
    for t in [0.2, 1.3, 2.4, 3.6] {
        var q = p
        q.update(id) { $0.cutout = Cutout(span: span); $0.backdrop = Backdrop(kind: .color, color: RGB(0.1, 0.75, 0.7)) }
        try await shoot("silueta \(t)", q, t)
    }
    for t in [0.2, 1.3, 2.4, 3.6] {
        var q = p, title = Title(at: 0)
        (title.text, title.duration, title.style, title.size, title.follow, title.animation) = ("HERE", 4 * ticksPerSecond, .impact, 0.6, follow, .none)
        q.titles = [title]
        try await shoot("sigue \(t)", q, t)
    }
    for style in CaptionStyle.allCases {
        var q = p, title = Title(at: 0)
        (title.text, title.duration, title.y, title.animation) = ("this is how it looks", 4 * ticksPerSecond, 0.78, .none)
        style.apply(to: &title)
        q.titles = [title]
        try await shoot(style.name, q, 1.9)
    }
    var q = p
    let sticker = try await Media(url: Sticker.file("🔥")), ref = sticker.reference()
    q.media.append(ref)
    library.media[ref.id] = sticker
    let canvas = Render.canvasSize(p, library)!
    q.addOverlay(mediaID: media, at: 0, place: LayerSpot.topRight.place(m.size, canvas: canvas))
    q.addOverlay(mediaID: ref.id, at: 0, place: LayerSpot.bottomLeft.place(sticker.size, canvas: canvas))
    try await shoot("capas", q, 1)
    q = p
    q.update(id) { $0.cutout = Cutout(span: span); $0.cutout!.onlyLook = true; $0.cutout!.invert = true; $0.look.toggle("noir") }
    try await shoot("fondo en gris", q, 1.3)
    try sheet(cells, columns: 6, cell: 260, to: out)
    mark = Date()
    q.addOverlay(mediaID: media, at: 0, place: LayerSpot.topRight.place(m.size, canvas: canvas))
    let file = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("mov")
    try? FileManager.default.removeItem(at: file)
    try await Render(project: q, library: library).export(to: file, format: .hevc, size: .fullHD) { _ in }
    print("exportar 4 s a 1080p:", Date().timeIntervalSince(mark), "s", try await Media(url: file).size)
case "rastro":
    // Ida y vuelta: se sigue un punto hasta el final, y desde ahí de regreso. Deben coincidir.
    let (p, library) = try await build([args[3]], from: Ticks(Double(args[4])! * 60_000), seconds: 4)
    let m = library.media[p.clips[0].mediaID]!, start = p.clips[0].start, length = p.clips[0].duration
    for text in args.dropFirst(5) {
        let v = text.split(separator: ",").map { Double($0)! }, point = CGPoint(x: v[0], y: v[1]), mark = Date()
        do {
            let there = try await Tracker.run(m, from: start, length: length, at: start, point: point) { _ in }, end = there.last!
            let back = try await Tracker.run(m, from: start, length: end.t - start, at: end.t, point: CGPoint(x: end.x, y: end.y)) { _ in }
            let error = hypot((back[0].x - point.x) * m.size.width, (back[0].y - point.y) * m.size.height)
            print(text, String(format: "ida %.0f%%, vuelta %.0f%%, error %.0f px, fin (%.2f, %.2f) tamaño %.2f, %.1f s", 100 * Double(end.t - start) / Double(length),
                               100 * Double(end.t - back[0].t) / Double(max(end.t - start, 1)), error, end.x, end.y, end.size, Date().timeIntervalSince(mark)))
        } catch { print(text, error.localizedDescription) }
    }
case "efectos":
    let second = args.count > 4 ? Double(args[4])! : 1
    let (base, library) = try await build([args[3]], from: Ticks(second * 60_000), seconds: 4)
    let original = try await Render(project: base, library: library).frame(at: 3 * ticksPerSecond)
    var cells = [("Original", original)]
    for effect in Effect.all {
        var p = base
        p.update(p.clips[0].id) { $0.look.toggle(effect.id) }
        cells.append((effect.name, try await Render(project: p, library: library).frame(at: 3 * ticksPerSecond)))
    }
    try sheet(cells, columns: 13, cell: 150, to: out)

case "herramientas":
    let from = Ticks((args.count > 4 ? Double(args[4])! : 1) * 60_000), dir = URL(fileURLWithPath: out)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var (base, library) = try await build([args[3]], from: from, seconds: 4)
    let id = base.clips[0].id, m = library.media[base.clips[0].mediaID]!, sec = ticksPerSecond
    var cells: [(String, CGImage)] = []
    func shot(_ name: String, _ t: Ticks = 3 * ticksPerSecond, _ change: (inout Project) -> Void) async throws {
        var p = base
        change(&p)
        cells.append((name, try await Render(project: p, library: library).frame(at: t)))
    }
    try await shot("Original") { _ in }
    try await shot("Pequeña + difuminado") { $0.update(id) { $0.place = Place(scale: 0.7); $0.backdrop = Backdrop(kind: .blur) } }
    try await shot("Girada + color") { $0.update(id) { $0.place = Place(x: 0.1, y: -0.1, scale: 0.6, rotation: 15); $0.backdrop = Backdrop(kind: .color, color: RGB(0.9, 0.3, 0.2)) } }
    try await shot("Media opacidad") { $0.update(id) { $0.place = Place(opacity: 0.5); $0.backdrop = Backdrop(kind: .color) } }
    for shape in Mask.Shape.allCases {
        try await shot("Máscara \(shape.name)") { $0.update(id) { $0.mask = Mask(shape: shape); $0.mask!.rotation = 20; $0.backdrop = Backdrop(kind: .video, mediaID: $0.mediaID) } }
    }
    try await shot("Color solo dentro") { $0.update(id) { $0.look.toggle("noir"); $0.mask = Mask(); $0.mask!.invert = true; $0.mask!.onlyLook = true } }
    for preset in Curves.presets { try await shot("Curva \(preset.name)") { $0.update(id) { $0.look.curves = preset.curves } } }
    for t in [Ticks(0), 2, 3] { try await shot("Dolly \(t)s", t * sec + (t == 3 ? sec * 9 / 10 : 0)) { $0.update(id) { $0.look.toggle("dolly") } } }
    try await shot("Estela") { $0.update(id) { $0.look.toggle("echo") } }
    try await shot("Estela + ByN") { $0.update(id) { $0.look.toggle("echo"); $0.look.toggle("noir") } }
    try await shot("Clave 0.5s", sec / 2) { $0.update(id) { $0.keys = [PlaceKey(t: from, place: Place()), PlaceKey(t: from + 2 * sec, place: Place(x: 0.3, scale: 2, rotation: 45))] } }
    try await shot("Clave 1.5s", sec * 3 / 2) { $0.update(id) { $0.keys = [PlaceKey(t: from, place: Place()), PlaceKey(t: from + 2 * sec, place: Place(x: 0.3, scale: 2, rotation: 45))] } }
    try await shot("Congelada") { _ = $0.freeze(at: 2 * sec) }
    try sheet(cells, columns: 9, cell: 150, to: dir.appendingPathComponent("hoja.jpg").path)
    print("hoja", Date().timeIntervalSince(started))

    let span = Span(mediaID: m.reference().id, start: from, duration: 4 * sec, factor: 1)
    let ref = SmoothRef(mediaID: base.clips[0].mediaID, start: from, duration: 4 * sec, factor: 1)
    var mark = Date()
    func lap(_ name: String) { print(name, String(format: "%.2f s", Date().timeIntervalSince(mark))); mark = Date() }
    let path = try await SteadyPath.analyze(ref, media: m) { _ in }
    lap("estabilizar: \(path.steps.count) cuadros")
    library.steady[ref] = path
    var still = base
    still.update(id) { $0.steady = ref; $0.steadiness = 0.8 }
    try await Render(project: base, library: library).export(to: dir.appendingPathComponent("normal.mov"), format: .prores) { _ in }
    try await Render(project: still, library: library).export(to: dir.appendingPathComponent("estable.mov"), format: .prores) { _ in }
    lap("exportar x2")
    for name in ["normal.mov", "estable.mov"] {     // temblor restante: aceleración media de la imagen
        let r = try await Media(url: dir.appendingPathComponent(name))
        let s = try await SteadyPath.analyze(Span(mediaID: UUID(), start: 0, duration: r.duration, factor: Int.random(in: 100...1_000_000)), media: r) { _ in }.steps
        // Temblor: cuánto se aparta la cámara de su propio recorrido suavizado (0.2 s).
        var jitter: Float = 0
        for i in 15..<(s.count - 15) {
            var x: Float = 0, y: Float = 0
            for k in (i - 6)...(i + 6) { x += s[k].x / 13; y += s[k].y / 13 }
            jitter += hypot((s[i].x - x) * 1080, (s[i].y - y) * 1920) / Float(s.count - 30)
        }
        print("temblor", name, jitter, "pixeles")
    }
    mark = Date()
    let back = dir.appendingPathComponent("reversa.mov")
    try await Reversed.generate(span, media: m, to: back) { _ in }
    lap("reversa")
    let copy = try await Media(url: back, copyOf: m)
    print("copia:", copy.size, copy.fps, copy.kind.name, Double(copy.duration) / 60_000)
    var pair: [(String, CGImage)] = []
    var backward = base
    var copyRef = copy.reference()
    copyRef.origin = ref
    library.media[copyRef.id] = copy
    backward.reverse(id, using: copyRef)
    for t in [Ticks(30_000), 120_000, 210_000] {
        pair.append(("original \(t / 600)", try await Render(project: base, library: library).frame(at: 4 * sec - t - base.frame)))
        pair.append(("reversa \(t / 600)", try await Render(project: backward, library: library).frame(at: t)))
    }
    try sheet(pair, columns: 6, cell: 220, to: dir.appendingPathComponent("reversa.jpg").path)
    mark = Date()
    let voice = try await VoiceIsolation.make(ref, media: m) { _ in }
    lap("voz aislada \(voice.duration)")
    for ramp in SpeedRamp.allCases {
        var p = base
        p.update(id) { $0.ramp = ramp.points(for: $0) }
        let r = try Render(project: p, library: library)
        let file = dir.appendingPathComponent("rampa-\(ramp.rawValue).mov")
        try await r.export(to: file, format: .hevc) { _ in }
        print("rampa", ramp.name, Double(p.duration) / 60_000, "exportada", Double(try await Media(url: file).duration) / 60_000)
    }
    lap("rampas")

case "rampa":
    let dir = URL(fileURLWithPath: out), name = args[5], mute = args.count > 6
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var (p, library) = try await build([args[3]], from: Ticks(Double(args[4])! * 60_000), seconds: 4)
    p.update(p.clips[0].id) { if let v = Double(name) { $0.speed = v } else { $0.ramp = SpeedRamp(rawValue: name)!.points(for: $0) }; if mute { $0.volume = 0 } }
    let r = try Render(project: p, library: library)
    if args.last == "sinaudio", let c = r.composition.mutableCopy() as? AVMutableComposition {
        for t in try await c.loadTracks(withMediaType: .audio) { c.removeTrack(t) }
        let session = AVAssetExportSession(asset: c, presetName: AVAssetExportPresetHEVCHighestQuality)!
        session.videoComposition = r.video
        try await session.export(to: dir.appendingPathComponent("\(name)-\(args[4])-sin.mov"), as: .mov)
    } else {
        try await r.export(to: dir.appendingPathComponent("\(name)-\(args[4]).mov"), format: .hevc) { _ in }
    }

case "ritmo":
    for path in args[3...] {
        let song = try await Song(url: URL(fileURLWithPath: path)), mark = Date(), r = try await Beats.find(song)
        let gaps = zip(r.beats, r.beats.dropFirst()).map { Double($1 - $0) / 60_000 }.sorted()
        let even = gaps.filter { abs($0 / gaps[gaps.count / 2] - 1) < 0.08 }.count
        print(song.url.lastPathComponent, song.duration / ticksPerSecond, "s, análisis", String(format: "%.1f s", Date().timeIntervalSince(mark)))
        print("  tempo", r.tempo ?? 0, "pulsos", r.beats.count, "parejos", even * 100 / max(gaps.count, 1), "% compases", r.bars.count)
        print("  momentos", r.moments.map { String(format: "%d:%02d", $0 / ticksPerSecond / 60, $0 / ticksPerSecond % 60) }.joined(separator: " "))
    }

case "transiciones":
    var (p, library) = try await build(Array(args[3...4]), from: 0, seconds: 2)
    var cells: [(String, CGImage)] = []
    for kind in TransitionKind.allCases {
        p.update(p.clips[1].id) { $0.transition = Transition(kind: kind, duration: ticksPerSecond) }
        let render = try Render(project: p, library: library), start = p.layout()[1].start
        for step in [15, 40, 60, 85] as [Ticks] {
            cells.append(("\(kind.name) \(step)%", try await render.frame(at: p.snap(start + ticksPerSecond * step / 100))))
        }
    }
    try sheet(cells, columns: 16, cell: 124, to: out)

case "lenta":
    let second = args.count > 4 ? Double(args[4])! : 1
    var (p, library) = try await build([args[3]], from: Ticks(second * 60_000), seconds: 1)
    let clip = p.clips[0]
    let ref = SmoothRef(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: 4)
    let url = URL(fileURLWithPath: out).appendingPathComponent("suave.mov")
    try await SmoothVideo.generate(ref, media: library.media[clip.mediaID]!, to: url) { _ in }
    print("generar 1 s x4:", Date().timeIntervalSince(started), "s")
    library.smooth[ref] = try await SmoothVideo(url: url)
    p.update(clip.id) { $0.speed = 0.25 }
    let rough = try Render(project: p, library: library)
    p.update(clip.id) { $0.smooth = ref }
    let smooth = try Render(project: p, library: library)
    var cells: [(String, CGImage)] = []
    for f in 40..<46 as Range<Ticks> { cells.append(("repetido \(f)", try await rough.frame(at: f * p.frame))) }
    for f in 40..<46 as Range<Ticks> { cells.append(("suave \(f)", try await smooth.frame(at: f * p.frame))) }
    try sheet(cells, columns: 6, cell: 300, to: out + "/lenta.jpg")

case "union":
    var (p, library) = try await build(Array(args[4...]), from: ticksPerSecond, seconds: 2)
    p.split(at: ticksPerSecond)
    p.applyTransitionToAll(Transition(kind: .whip))
    p.update(p.clips[1].id) { $0.look.toggle("tealOrange"); $0.look.toggle("bloom"); $0.look.toggle("zoomIn") }
    p.update(p.clips.last!.id) { $0.speed = 0.5; $0.volume = 0.5 }
    if args[3] != "-" {
        let song = try await Song(url: URL(fileURLWithPath: args[3])), file = song.reference()
        library.songs[file.id] = song
        p.music = [MusicClip(file: file, at: ticksPerSecond / 2)]
        print("canción:", Double(song.duration) / 60_000, "s, picos", song.peaks.count, song.peaks.max() ?? 0)
    }
    for (i, style) in TitleStyle.allCases.enumerated() {
        var t = Title(at: 0)
        t.text = style.name; t.style = style; t.duration = p.duration; t.y = 0.1 + 0.11 * Double(i)
        if style == .neon { t.color = RGB(0.15, 0.95, 0.85) }
        p.titles.append(t)
    }
    let render = try Render(project: p, library: library)
    try sheet([("textos", try await render.frame(at: ticksPerSecond / 2))], columns: 1, cell: 540, to: out + "/textos.jpg")
    let lock = NSLock()
    nonisolated(unsafe) var frames = 0, missing = 0
    LookCompositor.sourceProbe = { b in lock.withLock { frames += 1; if b == nil { missing += 1 } } }
    for format in ExportFormat.allCases {
        frames = 0; missing = 0
        let start = Date(), url = URL(fileURLWithPath: out).appendingPathComponent("union-\(format).mov")
        try await render.export(to: url, format: format) { _ in }
        let asset = AVURLAsset(url: url)
        let formats = try await asset.loadTracks(withMediaType: .video)[0].load(.formatDescriptions)
        let transfer = CMFormatDescriptionGetExtension(formats[0], extensionKey: kCMFormatDescriptionExtension_TransferFunction)
        print(format, String(format: "%.1f s;", Date().timeIntervalSince(start)), "duración",
              try await asset.load(.duration).seconds, "esperada", Double(p.duration) / 60_000, "cuadros leídos", frames,
              "faltantes", missing, "color", transfer as Any)
    }
case "pelicula":
    var library = Library(), refs: [MediaRef] = [], facts: [UUID: (fps: Float, landscape: Bool)] = [:], analysis: [UUID: Analysis] = [:]
    for path in args[5...] {
        let m = try await Media(url: URL(fileURLWithPath: path)), ref = m.reference(), t = Date()
        refs.append(ref)
        library.media[ref.id] = m
        facts[ref.id] = (m.fps, m.size.width > m.size.height)
        let a = try await Analysis.run(m) { _ in }
        analysis[ref.id] = a
        print(ref.name, a.samples.count, "muestras en", String(format: "%.1f s;", Date().timeIntervalSince(t)),
              "con sujeto vivo:", a.samples.count { $0.isLiving }, "mejora:", a.enhancement(from: 0, length: ref.duration))
    }
    var song: MediaRef?, beats: [Ticks] = []
    if args[4] != "-" {
        let s = try await Song(url: URL(fileURLWithPath: args[4]))
        song = s.reference()
        library.songs[song!.id] = s
        beats = try await Beats.find(s).beats
        print("pulsos:", beats.count)
    }
    let style = MovieStyle.find(args[3])!
    var p = try AutoMovie(style: style, length: 15 * ticksPerSecond, aspect: style.aspect, title: "Best Friend", song: song, beats: beats)
        .build(media: refs, facts: facts, analysis: analysis)
    for l in p.layout() {
        print(String(format: "%.2f-%.2f", Double(l.start) / 60_000, Double(l.end) / 60_000), "desde", Double(l.clip.start) / 60_000,
              "x\(l.clip.speed)", l.clip.transition?.kind.name ?? "-", l.clip.look.effects.map(\.id))
    }
    let render = try Render(project: p, library: library)
    var cells: [(String, CGImage)] = []
    for l in p.layout() { cells.append((l.clip.look.effects.map(\.id).joined(separator: " "), try await render.frame(at: p.snap(l.start + l.length / 2)))) }
    try sheet(cells, columns: min(cells.count, 8), cell: 220, to: out + "/pelicula-\(style.id).jpg")
    // Horizontal con seguimiento, para revisar el encuadre
    p.canvas = .horizontal
    for c in p.clips { p.update(c.id) { $0.fill = true; $0.focus = analysis[c.mediaID]!.focusPath() } }
    let wide = try Render(project: p, library: library)
    cells = []
    for l in p.layout() { cells.append(("follow", try await wide.frame(at: p.snap(l.start + l.length / 2)))) }
    try sheet(cells, columns: min(cells.count, 5), cell: 320, to: out + "/seguir-\(style.id).jpg")
    let t = Date(), url = URL(fileURLWithPath: out + "/pelicula-\(style.id).mov")
    try await render.export(to: url, format: .hevc) { _ in }
    print("exportar", String(format: "%.1f s", Date().timeIntervalSince(t)), try await AVURLAsset(url: url).load(.duration).seconds)

case "voz":
    let (p, library) = try await build([args[3]], from: 0, seconds: 60)
    let words = try await Captions.transcribe(p, library: library, language: Locale(identifier: args[2]))
    for t in Captions.titles(words, project: p, vertical: false) {
        print(String(format: "%.2f-%.2f", Double(t.at) / 60_000, Double(t.at + t.duration) / 60_000), t.text)
    }
    let m = library.media[p.clips[0].mediaID]!
    print("con voz:", try await Silence.speech(in: m, from: 0, length: m.duration).map { "\(Double($0.lowerBound) / 60_000)-\(Double($0.upperBound) / 60_000)" })

default: print("orden desconocida"); exit(2)
}
print("total", String(format: "%.1f s", Date().timeIntervalSince(started)))
