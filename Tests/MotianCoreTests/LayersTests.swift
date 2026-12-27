import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MotianCore

private let sec = ticksPerSecond

private func paint(_ c: CGContext, _ r: Double, _ g: Double, _ b: Double, _ rect: CGRect = CGRect(x: 0, y: 0, width: 4000, height: 4000)) {
    c.setFillColor(CGColor(colorSpace: c.colorSpace!, components: [r, g, b, 1])!)
    c.fill(rect)
}

/// Foto de prueba: círculo naranja, con o sin fondo transparente.
private func photo(_ name: String, _ w: Int, _ h: Int, clear: Bool, type: UTType = .png) throws -> URL {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: clear ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    if !clear { paint(c, 0, 0.5, 1) }
    c.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
    c.fillEllipse(in: CGRect(x: w / 4, y: h / 4, width: w / 2, height: h / 2))
    let url = Synth.dir.appendingPathComponent("\(name)-\(UUID()).\(type.preferredFilenameExtension!)")
    let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil)
    guard CGImageDestinationFinalize(d) else { throw MotianError.message("foto") }
    return url
}

private func near(_ a: (r: Double, g: Double, b: Double), _ b: (Double, Double, Double), _ tolerance: Double = 0.06) -> Bool {
    abs(a.r - b.0) < tolerance && abs(a.g - b.1) < tolerance && abs(a.b - b.2) < tolerance
}

@Suite struct LayerTests {
    func two() -> (Project, UUID, UUID) {
        var p = Project()
        p.media = [MediaRef(path: "/a.mov", duration: 6 * sec), MediaRef(path: "/b.mov", duration: 4 * sec)]
        p.insert(mediaID: p.media[0].id, sourceFPS: 30)
        let id = p.addOverlay(mediaID: p.media[1].id, at: sec)!
        return (p, p.clips[0].id, id)
    }

    @Test func editsLikeAClip() throws {
        var (p, main, id) = two()
        #expect(p.overlays[0].at == sec && p.duration == 6 * sec)
        p.trim(id, startBy: sec)                        // el final no se mueve
        #expect(p.overlays[0].at == 2 * sec && p.placed(id)!.end == 5 * sec && p.overlays[0].clip.start == sec)
        p.trim(id, startBy: -5 * sec)                   // no más allá del original
        #expect(p.overlays[0].clip.start == 0 && p.overlays[0].at == sec && p.placed(id)!.end == 5 * sec)
        p.trim(id, endBy: -sec)
        #expect(p.placed(id)!.end == 4 * sec)
        p.update(id) { $0.speed = 2; $0.look.exposure = 1 }
        #expect(p.placed(id)!.length == 3 * sec / 2 && p.clips[0].look == Look())
        p.update(id) { $0.speed = 1 }
        p.moveOverlay(id, by: -9 * sec)
        #expect(p.overlays[0].at == 0)
        let cut = p.splitOverlay(id, at: sec), right = try #require(cut)
        #expect(p.overlays.count == 2 && p.overlay(right)!.at == sec && p.overlay(right)!.clip.start == sec)
        #expect(p.placed(id)!.end == sec && p.duration == 6 * sec)
        p.delete(right)
        #expect(p.overlays.count == 1)
        // Del principal a una capa y de vuelta.
        let second = p.split(at: 3 * sec)!
        p.lift(second)
        #expect(p.clips.map(\.id) == [main] && p.overlay(second) != nil)
        #expect(p.placed(second)!.end <= p.duration || p.placed(second)!.start == 0)     // a la vista, no después del final
        p.lower(second)
        #expect(Set(p.clips.map(\.id)) == [main, second] && p.overlay(second) == nil)
        p.removeMedia(p.media[1].id)
        #expect(p.overlays.isEmpty && p.clips.count == 2)
    }

    @Test func rowsAndOrder() {
        var (p, _, a) = two()
        let b = p.addOverlay(mediaID: p.media[1].id, at: 2 * sec)!, c = p.addOverlay(mediaID: p.media[1].id, at: 5 * sec)!
        #expect(p.overlayRows() == [0, 1, 0] || p.overlayRows() == [0, 1, 2])
        #expect(stackedRows([0..<5, 3..<8, 8..<9, 4..<6]) == [0, 1, 0, 2])
        p.reorderOverlay(a, forward: true)
        #expect(p.overlays.map(\.id) == [b, a, c])
        p.reorderOverlay(a, forward: false)
        #expect(p.overlays.map(\.id) == [a, b, c])
        p.reorderOverlay(a, forward: false)     // ya está al fondo
        #expect(p.overlays.map(\.id) == [a, b, c])
    }

    @Test func savesAndDetectsWhatChanged() throws {
        var (p, _, id) = two()
        var q = p
        q.update(id) { $0.place = Place(x: 0.2, scale: 0.3); $0.look.toggle("noir") }
        q.updateOverlay(id) { $0.follow = Follow(mediaID: p.media[0].id, points: [.init(t: 0, x: 0.5, y: 0.5)]) }
        #expect(q.sameCuts(as: p) && q != p)
        q.moveOverlay(id, by: sec)
        #expect(!q.sameCuts(as: p))
        var t = Title(at: 0)
        (t.effect, t.words, t.accent) = (.box, [0, 100], RGB(1, 0, 0))
        q.titles = [t]
        let url = Synth.dir.appendingPathComponent("\(UUID()).motian")
        try q.save(to: url)
        #expect(try Project.load(url) == q)
        // Un proyecto de la versión anterior, sin capas.
        var old = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        old["overlays"] = nil
        old["version"] = 4
        try JSONSerialization.data(withJSONObject: old).write(to: url)
        #expect(try Project.load(url).overlays.isEmpty)
        p.delete(id)
        #expect(p.overlays.isEmpty)
    }

    @Test func spotsStayInsideTheFrame() {
        for canvas in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1080)] {
            for media in [CGSize(width: 4000, height: 3000), CGSize(width: 1080, height: 1920), CGSize(width: 640, height: 640)] {
                let fit = min(canvas.width / media.width, canvas.height / media.height)
                for spot in LayerSpot.allCases {
                    let p = spot.place(media, canvas: canvas)
                    let w = media.width * fit * p.scale / canvas.width, h = media.height * fit * p.scale / canvas.height
                    #expect(abs(p.x) + w / 2 <= 0.501 && abs(p.y) + h / 2 <= 0.501, "\(spot) \(canvas) \(media)")
                }
            }
        }
    }

    @Test func drawsPhotosAndVideosOnTop() async throws {
        let base = try await Synth.video("base", size: (640, 360)) { c, _ in paint(c, 0.2, 0.2, 0.2) }
        let small = try await Synth.video("chico", size: (320, 180)) { c, _ in paint(c, 0.1, 0.7, 0.1) }
        var (p, l) = Synth.project(base)
        for m in [small, try await Media(url: photo("logo", 400, 400, clear: true)), try await Media(url: photo("foto", 900, 600, clear: false, type: .jpeg))] {
            let ref = m.reference()
            p.media.append(ref)
            l.media[ref.id] = m
        }
        #expect(p.media[2].isPhoto && l.media[p.media[2].id]!.size == CGSize(width: 400, height: 400))
        let video = p.addOverlay(mediaID: p.media[1].id, at: 0, place: Place(x: -0.25, y: -0.25, scale: 0.4))!
        let logo = p.addOverlay(mediaID: p.media[2].id, at: 0, place: Place(x: 0.3, scale: 0.5))!
        p.trim(video, endBy: -sec)
        let render = try Render(project: p, library: l), now = try await render.frame(at: sec / 2)
        #expect(near(Synth.color(now, 0.25, 0.25), (0.1, 0.7, 0.1)))
        #expect(near(Synth.color(now, 0.8, 0.5), (1, 0.5, 0)))                          // centro del logo
        #expect(near(Synth.color(now, 0.8 - 0.125, 0.5 - 0.22), (0.2, 0.2, 0.2)))       // su esquina es transparente
        #expect(near(Synth.color(now, 0.5, 0.9), (0.2, 0.2, 0.2)))
        let later = try await render.frame(at: 3 * sec / 2)      // el video ya salió; el logo sigue
        #expect(near(Synth.color(later, 0.25, 0.25), (0.2, 0.2, 0.2)) && near(Synth.color(later, 0.8, 0.5), (1, 0.5, 0)))
        // El orden manda, y los efectos solo tocan su capa.
        p.addOverlay(mediaID: p.media[3].id, at: 0, place: Place(x: 0.3, scale: 0.5))
        p.update(logo) { $0.look.toggle("noir") }
        p.update(video) { $0.look.toggle("noir") }
        let mixed = try await Render(project: p, library: l).frame(at: sec / 2)
        #expect(near(Synth.color(mixed, 0.8, 0.5 - 0.2), (0, 0.5, 1)))
        let green = Synth.color(mixed, 0.25, 0.25)
        #expect(abs(green.r - green.g) < 0.04 && near(Synth.color(mixed, 0.5, 0.9), (0.2, 0.2, 0.2)))
        // Todo efecto se puede usar en una capa sin salirse de ella.
        for effect in Effect.all.shuffled().prefix(12) {
            var q = p
            q.update(video) { $0.look = Look(); $0.look.toggle(effect.id) }
            let image = try await Render(project: q, library: l).frame(at: sec / 2)
            #expect(near(Synth.color(image, 0.5, 0.9), (0.2, 0.2, 0.2), 0.02), "\(effect.name)")
        }
    }

    @Test func photosWorkInTheMainVideo() async throws {
        let m = try await Media(url: photo("foto", 1200, 900, clear: false, type: .heic)), clear = try await Media(url: photo("logo", 300, 300, clear: true))
        var (p, l) = Synth.project(m, clear)
        #expect(p.duration == 8 * sec && Render.canvasSize(p, l) == CGSize(width: 1440, height: 1080))
        p.update(p.clips[1].id) { $0.transition = Transition(kind: .dissolve) }
        p.trim(p.clips[0].id, endBy: -3 * sec)
        let render = try Render(project: p, library: l)
        let a = try await render.frame(at: sec / 4), b = try await render.frame(at: 2 * sec)
        #expect(near(Synth.color(a, 0.5, 0.5), (1, 0.5, 0)) && near(Synth.color(a, 0.05, 0.05), (0, 0.5, 1)))
        #expect(near(Synth.color(b, 0.5, 0.5), (1, 0.5, 0)) && near(Synth.color(b, 0.05, 0.05), (0, 0, 0)))
        let video = try await Synth.video("v", size: (320, 180)) { c, _ in paint(c, 0.5, 0.5, 0.5) }
        let ref = video.reference()
        p.media.append(ref)
        l.media[ref.id] = video
        p.insert(mediaID: ref.id, sourceFPS: 30)
        #expect(Render.canvasSize(p, l) == CGSize(width: 320, height: 180))      // el video decide el formato
        #expect(!(try await m.thumbnails(count: 2)).isEmpty)
        let url = Synth.dir.appendingPathComponent("\(UUID()).mov")
        try await Render(project: p, library: l).export(to: url, format: .hevc) { _ in }
        #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - Double(p.duration) / Double(sec)) < 0.05)
    }

    @Test func layersHaveSoundAndDoNotStretchTheVideo() async throws {
        let quiet = try await Synth.video("mudo", seconds: 3) { c, _ in paint(c, 0.2, 0.2, 0.2) }
        let loud = try await Synth.video("tono", seconds: 3, tone: { Float(sin($0 * 2 * .pi * 440)) * 0.4 }) { c, _ in paint(c, 0.6, 0.2, 0.2) }
        var (p, l) = Synth.project(quiet)
        let ref = loud.reference()
        p.media.append(ref)
        l.media[ref.id] = loud
        let id = p.addOverlay(mediaID: ref.id, at: sec)!
        #expect(p.placed(id)!.end == 3 * sec)
        p.moveOverlay(id, by: sec / 2)          // se sale por el final
        #expect(try await Synth.level(p, l, 0.2, 1.3) < 0.005)
        #expect(try await Synth.level(p, l, 1.8, 2.8) > 0.15)
        for change in [{ $0.look.toggle("echo") }, { $0.speed = 0.5 }, { $0.ramp = SpeedRamp.hero.points(for: $0) }] as [(inout TimelineClip) -> Void] {
            var q = p
            q.update(id, change)
            let url = Synth.dir.appendingPathComponent("\(UUID()).mov")
            try await Render(project: q, library: l).export(to: url, format: .hevc) { _ in }
            #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - 3) < 0.05)
        }
    }

    @Test func stickersComeBackIfDeleted() async throws {
        _ = Synth.dir
        let url = try Sticker.file("❤️")
        try FileManager.default.removeItem(at: url)
        #expect(Sticker.restore(url.path) == url && FileManager.default.fileExists(atPath: url.path))
        let m = try await Media(url: url)
        #expect(m.photo?.hasAlpha == true && m.reference().isSticker)
        #expect(Set(Sticker.all.flatMap(\.1)).count == Sticker.all.flatMap(\.1).count)
    }
}

@Suite struct SubjectTests {
    /// Fondo azul con un cuadro rojo que avanza; la silueta es el mismo cuadro.
    @Test func matteFollowsThePicture() async throws {
        func box(_ f: Int) -> CGRect { CGRect(x: 20 + f * 3, y: 60, width: 80, height: 60) }
        for turn in [CGAffineTransform.identity, CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)] {
            let m = try await Synth.video("sujeto", seconds: 2, turn: turn) { c, f in paint(c, 0, 0, 0.8); paint(c, 0.8, 0, 0, box(f)) }
            // La silueta se guarda derecha, como se ve.
            let size = m.size
            let matte = try await Synth.video("silueta", seconds: 2, size: (Int(size.width), Int(size.height))) { c, f in
                paint(c, 0, 0, 0)
                paint(c, 1, 1, 1, box(f).applying(m.orientedToSource.inverted()))
            }
            var (p, l) = Synth.project(m)
            let span = Span(mediaID: p.clips[0].mediaID, start: 0, duration: 2 * sec, factor: 0)
            l.mattes[span] = try await SmoothVideo(url: matte.url)
            p.update(p.clips[0].id) { $0.cutout = Cutout(span: span); $0.backdrop = Backdrop(kind: .color, color: RGB(0, 1, 0)) }
            func at(_ x: Double, _ y: Double) -> CGPoint {      // de la imagen acostada a la derecha
                let q = CGPoint(x: x, y: y).applying(m.orientedToSource.inverted())
                return CGPoint(x: q.x / size.width, y: q.y / size.height)
            }
            for (change, frame) in [({ _ in }, 30), ({ $0.speed = 0.5 }, 15), ({ $0.speed = 2 }, 50)] as [((inout TimelineClip) -> Void, Int)] {
                var q = p
                q.update(q.clips[0].id, change)
                let t = q.layout()[0].time(ofKey: Ticks(frame) * 2000)
                let image = try await Render(project: q, library: l).frame(at: t + 100), b = box(frame)
                let inside = at(b.midX, b.midY), left = at(b.minX - 9, b.midY), right = at(b.maxX + 9, b.midY)
                #expect(near(Synth.color(image, inside.x, inside.y), (0.8, 0, 0), 0.1), "\(turn) \(frame)")
                #expect(near(Synth.color(image, left.x, left.y), (0, 1, 0), 0.1) && near(Synth.color(image, right.x, right.y), (0, 1, 0), 0.1))
            }
            // Solo efectos en el sujeto: el fondo sigue natural.
            p.update(p.clips[0].id) { $0.cutout!.onlyLook = true; $0.look.toggle("noir") }
            let image = try await Render(project: p, library: l).frame(at: sec), b = box(30), c = at(b.midX, b.midY), d = at(250, 20)
            let subject = Synth.color(image, c.x, c.y), rest = Synth.color(image, d.x, d.y)
            #expect(abs(subject.r - subject.b) < 0.05 && rest.b - rest.r > 0.5)
        }
    }

    @Test func nothingToCutIsExplained() async throws {
        let m = try await Synth.video("liso", seconds: 0.5) { c, _ in paint(c, 0.4, 0.4, 0.4) }
        await #expect(throws: MotianError.self) {
            _ = try await Matte.make(Span(mediaID: UUID(), start: 0, duration: sec / 2, factor: 0), media: m) { _ in }
        }
    }
}

@Suite struct FollowTests {
    @Test func tracksAndInvertsTheCamera() async throws {
        // Un objeto con textura que cruza la imagen y baja.
        func center(_ f: Int) -> CGPoint { CGPoint(x: 120 + Double(f) * 5, y: 120 + Double(f) * 2) }
        let m = try await Synth.video("objeto", seconds: 2, size: (640, 360)) { c, f in
            paint(c, 0.35, 0.4, 0.45)
            let p = center(f)
            paint(c, 0.9, 0.3, 0.1, CGRect(x: p.x - 35, y: p.y - 35, width: 70, height: 70))
            paint(c, 1, 0.95, 0.3, CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24))
            paint(c, 0, 0, 0.2, CGRect(x: p.x - 35, y: p.y + 20, width: 70, height: 6))
        }
        let start = center(30)
        let path = try await Tracker.run(m, from: 0, length: 2 * sec, at: sec, point: CGPoint(x: start.x / 640, y: start.y / 360)) { _ in }
        #expect(path.count > 50 && path == path.sorted { $0.t < $1.t })
        for p in path {
            let c = center(Int(p.t / 2000))
            #expect(hypot(p.x * 640 - c.x, p.y * 360 - c.y) < 16, "\(p.t): \(p.x * 640),\(p.y * 360) en vez de \(c)")
        }
        // El texto cae sobre el objeto, aunque el clip esté movido, girado y con zoom.
        var (p, l) = Synth.project(m)
        for effect in [nil, "zoomIn", "dolly"] as [String?] {
            p.update(p.clips[0].id) {
                $0.look = Look()
                if let effect { $0.look.toggle(effect) }
                $0.place = Place(x: 0.05, y: -0.04, scale: 0.9, rotation: 8)
                $0.speed = 0.5
            }
            let pieces = p.mainPieces
            let clip = pieces[0].placed.clip
            let spec = LayerSpec(trackID: 1, recipe: clip.look.parameters, kind: .sdr, orientedToSource: m.orientedToSource, mediaSize: m.size,
                                 canvas: CGSize(width: 640, height: 360), placed: pieces[0].placed)
            for x in [0.2, 0.5, 0.8] {
                let q = CGPoint(x: x, y: 0.6), c = spec.canvasPoint(q, at: 3 * sec), back = spec.picturePoint(c, at: 3 * sec)
                #expect(hypot(back.x - q.x, back.y - q.y) < 0.002)
            }
            var follow = Follow(mediaID: clip.mediaID, points: path)
            follow.anchor = CGPoint(x: 0, y: 0)
            let shift = Follower(follow, in: [spec])!.shift(at: 3 * sec)
            let image = try await Render(project: p, library: l).frame(at: 3 * sec), c = Synth.color(image, shift.x, shift.y)
            #expect(c.r > 0.7 && c.b < 0.5, "\(effect ?? "-") \(c)")      // amarillo o naranja, no el fondo
        }
        l.media = [:]
    }
}

@Suite struct WordTests {
    func caption(_ effect: WordEffect) -> Title {
        var t = Title(at: sec)
        (t.text, t.duration, t.style, t.effect, t.accent, t.animation) = ("uno dos tres", 3 * sec, .clean, effect, RGB(1, 0, 0), .none)
        t.words = [0, sec, 2 * sec]
        return t
    }

    @Test func wordTimesSurviveEdits() {
        var p = Project()
        p.titles = [caption(.color)]
        #expect(p.titles[0].wordTimes() == [0, sec, 2 * sec])
        p.trimTitle(p.titles[0].id, startBy: sec / 2)
        #expect(p.titles[0].at == 3 * sec / 2 && p.titles[0].duration == 5 * sec / 2 && p.titles[0].wordTimes() == [-sec / 2, sec / 2, 3 * sec / 2])
        p.updateTitle(p.titles[0].id) { $0.text = "uno 2 tres" }      // corregir una palabra no pierde los tiempos
        #expect(p.titles[0].wordTimes()[1] == sec / 2)
        p.updateTitle(p.titles[0].id) { $0.text = "ahora son cuatro palabras" }
        let even = p.titles[0].wordTimes()
        #expect(even.count == 4 && even[0] == 0 && even == even.sorted() && even[3] < p.titles[0].duration)
        #expect(Title.wordRanges("  a\nbc  d ").map(\.length) == [1, 2, 1] && Title.wordRanges(" \n").isEmpty)
    }

    @Test func captionsCarryWordTimesAndStyle() {
        var p = Project()
        p.media = [MediaRef(path: "/a.mov", duration: 9 * sec)]
        p.insert(mediaID: p.media[0].id, sourceFPS: 30)
        let words = [Captions.Word(text: "hola", start: sec, end: sec + 9000), .init(text: "a todos", start: 2 * sec - 20_000, end: 2 * sec)]
        for style in CaptionStyle.allCases {
            let t = Captions.titles(words, project: p, vertical: true, style: style)
            #expect(t.count == 1 && style.matches(t[0]) && t[0].wordTimes().count == 3 && t[0].wordTimes()[1] == 40_000)
        }
        p.titles = Captions.titles(words, project: p, vertical: true) + [Title(at: 0)]
        p.applyCaptionStyle(.oneWord)
        #expect(CaptionStyle.oneWord.matches(p.titles[0]) && p.titles[1].effect == .none)
    }

    /// Cuenta píxeles rojos donde cae cada palabra (el texto ocupa solo el centro).
    func reds(_ image: CGImage) -> [Int] {
        var px = [UInt8](repeating: 0, count: 300 * 100 * 4)
        CGContext(data: &px, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 1200, space: image.colorSpace!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: 300, height: 100))
        return (0..<3).map { third in
            (0..<100).reduce(0) { sum, y in sum + ([80, 130, 168][third]..<[126, 164, 220][third]).count { px[(y * 300 + $0) * 4] > 150 && px[(y * 300 + $0) * 4 + 1] < 90 } }
        }
    }

    @Test func highlightsTheSpokenWord() async throws {
        let m = try await Synth.video("fondo", seconds: 5, size: (640, 360)) { c, _ in paint(c, 0, 0, 0) }
        var (p, l) = Synth.project(m)
        for effect in WordEffect.allCases {
            var t = caption(effect)
            t.size = 1.5
            p.titles = [t]
            let render = try Render(project: p, library: l)
            var seen: [[Int]] = []
            for i in 0..<3 { seen.append(reds(try await render.frame(at: sec + Ticks(i) * sec + sec / 2))) }
            switch effect {
            case .none: #expect(seen.allSatisfy { $0.allSatisfy { $0 == 0 } })
            case .color, .box: for i in 0..<3 { #expect(seen[i][i] > 30 && seen[i].indices.allSatisfy { $0 == i || seen[i][$0] < seen[i][i] / 3 }, "\(effect) \(seen)") }
            case .fill: #expect(seen[0][2] == 0 && seen[2][0] > 30 && seen[2][2] > 30, "\(seen)")
            case .single: #expect(seen.allSatisfy { $0.allSatisfy { $0 == 0 } })
            }
        }
        l.media = [:]
    }
}

@Suite struct SoundEffectTests {
    @Test func allSoundsAreAudibleAndClean() async throws {
        _ = Synth.dir
        for e in SoundEffect.allCases {
            let v = e.render(), peak = v.map(abs).max()!
            #expect(v.allSatisfy(\.isFinite) && peak > 0.7 && peak <= 0.86, "\(e)")
            #expect(abs(v.last!) < 0.01 && abs(v[0]) < 0.5, "\(e)")
            let mean = v.reduce(0, +) / Float(v.count)
            #expect(abs(mean) < 0.05, "\(e): \(mean)")
        }
        let url = try SoundEffect.ding.file()
        let song = try await Song(url: url)
        #expect(abs(song.duration - Ticks(1.8 * 60_000)) < 100)
        try FileManager.default.removeItem(at: url)
        #expect(SoundEffect.restore(url.path) == url && SoundEffect.restore("/otra/cosa.wav") == nil)
    }

    @Test func musicStepsBackForARecordedVoice() async throws {
        let m = try await Synth.video("mudo", seconds: 6) { c, _ in paint(c, 0.2, 0.2, 0.2) }
        var (p, l) = Synth.project(m)
        let music = Synth.dir.appendingPathComponent("\(UUID()).wav"), voice = Synth.dir.appendingPathComponent("\(UUID()).wav")
        try Synth.sound(music, seconds: 6) { Float(sin($0 * 2 * .pi * 300)) * 0.4 }
        try Synth.sound(voice, seconds: 2) { $0 < 1 ? Float(sin($0 * 2 * .pi * 500)) * 0.001 : 0 }        // casi muda: solo se mide la música
        let a = try await Song(url: music), b = try await Song(url: voice)
        var song = MusicClip(file: a.reference(), at: 0), said = MusicClip(file: b.reference(), at: 3 * sec, role: .voice)
        (song.fadeOut, song.volume, song.duck) = (0, 1, 0.8)
        said.volume = 1
        #expect(!said.isSong && said.fadeOut == 0)
        l.songs = [song.file.id: a, said.file.id: b]
        p.music = [song, said]
        #expect(Render.talking([], p.music, l).isEmpty == false || b.peaks.max()! < 0.004)
        try Synth.sound(voice, seconds: 2) { $0 < 1 ? Float(sin($0 * 2 * .pi * 500)) * 0.02 : 0 }
        l.songs[said.file.id] = try await Song(url: voice)
        let before = try await Synth.level(p, l, 0.5, 2.5), during = try await Synth.level(p, l, 3.2, 3.8), after = try await Synth.level(p, l, 5, 5.8)
        #expect(during < before * 0.35 && after > before * 0.9, "\(before) \(during) \(after)")
    }
}

@Suite struct ExportSizeTests {
    @Test func changesSizeAndKeepsThePicture() async throws {
        let m = try await Synth.video("grande", seconds: 1, size: (1080, 1920)) { c, _ in
            paint(c, 0.8, 0.1, 0.1)
            paint(c, 0.1, 0.1, 0.8, CGRect(x: 0, y: 960, width: 1080, height: 960))
        }
        var (p, l) = Synth.project(m)
        p.titles = [Title(at: 0)]
        #expect(ExportSize.fullHD.size(CGSize(width: 3840, height: 2160)) == CGSize(width: 1920, height: 1080))
        for (size, want) in [(ExportSize.original, CGSize(width: 1080, height: 1920)), (.hd, CGSize(width: 720, height: 1280)), (.uhd, CGSize(width: 2160, height: 3840))] {
            let url = Synth.dir.appendingPathComponent("\(UUID()).mov")
            try await Render(project: p, library: l).export(to: url, format: .hevc, size: size) { _ in }
            let out = try await Media(url: url)
            #expect(out.size == want && abs(out.duration - sec) < 2100)
            let (q, k) = Synth.project(out), image = try await Render(project: q, library: k).frame(at: sec / 2)
            #expect(near(Synth.color(image, 0.1, 0.1), (0.8, 0.1, 0.1)) && near(Synth.color(image, 0.1, 0.9), (0.1, 0.1, 0.8)), "\(size)")
        }
        l.media = [:]
    }
}
