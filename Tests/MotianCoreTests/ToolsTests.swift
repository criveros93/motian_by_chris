import AVFoundation
import CoreGraphics
import Testing
@testable import MotianCore

private let sec = ticksPerSecond

/// Video y audio sintéticos con contenido conocido.
enum Synth {
    static let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("motian-tools-\(UUID())")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        Support.root = FileManager.default.temporaryDirectory.appendingPathComponent("motian-pruebas-\(getpid())")   // la misma que EditorTests
        return d
    }()

    static func buffer(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        let c = CGContext(data: CVPixelBufferGetBaseAddress(b!), width: w, height: h, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpace(name: CGColorSpace.itur_709)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.translateBy(x: 0, y: CGFloat(h))      // origen arriba, como en el video
        c.scaleBy(x: 1, y: -1)
        draw(c)
        CVPixelBufferUnlockBaseAddress(b!, [])
        return b!
    }

    /// Manchas repetibles para que se pueda medir el movimiento.
    static func texture(_ c: CGContext, _ w: Int, _ h: Int, x: Double = 0, y: Double = 0, angle: Double = 0) {
        c.setFillColor(CGColor(gray: 0.35, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: CGFloat(w) / 2 + x, y: CGFloat(h) / 2 + y)
        c.rotate(by: angle)
        var seed: UInt64 = 7
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        for _ in 0..<500 {
            c.setFillColor(CGColor(red: random(), green: random(), blue: random(), alpha: 1))
            let s = 6 + random() * 34
            c.fillEllipse(in: CGRect(x: (random() - 0.5) * Double(w) * 1.6, y: (random() - 0.5) * Double(h) * 1.6, width: s, height: s * 0.7))
        }
    }

    static func video(_ name: String, seconds: Double = 2, fps: Int = 30, size: (Int, Int) = (320, 180),
                      tone: ((Double) -> Float)? = nil, turn: CGAffineTransform = .identity, _ draw: (CGContext, Int) -> Void) async throws -> Media {
        let url = dir.appendingPathComponent("\(name)-\(UUID()).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: size.0, AVVideoHeightKey: size.1])
        input.transform = turn
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for f in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            adaptor.append(buffer(size.0, size.1) { draw($0, f) }, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(ticks: Ticks(seconds * 60_000)))
        await writer.finishWriting()
        guard let tone else { return try await Media(url: url) }
        // El sonido se une después, para no depender del orden de escritura.
        let wav = dir.appendingPathComponent("\(UUID()).wav")
        try sound(wav, seconds: seconds, tone)
        let comp = AVMutableComposition(), range = CMTimeRange(start: .zero, duration: CMTime(ticks: Ticks(seconds * 60_000)))
        let v = AVURLAsset(url: url), a = AVURLAsset(url: wav)
        try comp.addMutableTrack(withMediaType: .video, preferredTrackID: 1)!.insertTimeRange(range, of: try await v.loadTracks(withMediaType: .video)[0], at: .zero)
        try comp.addMutableTrack(withMediaType: .audio, preferredTrackID: 2)!.insertTimeRange(range, of: try await a.loadTracks(withMediaType: .audio)[0], at: .zero)
        let joined = dir.appendingPathComponent("\(name)-\(UUID()).mov")
        try await AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough)!.export(to: joined, as: .mov)
        return try await Media(url: joined)
    }

    static func sound(_ url: URL, seconds: Double, _ wave: (Double) -> Float) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000))!
        b.frameLength = b.frameCapacity
        for i in 0..<Int(b.frameLength) { let v = wave(Double(i) / 48_000); b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                                                    AVLinearPCMBitDepthKey: 16], commonFormat: .pcmFormatFloat32, interleaved: false).write(from: b)
    }

    static func project(_ media: Media...) -> (Project, Library) {
        var p = Project(), l = Library()
        for m in media {
            let ref = m.reference()
            p.media.append(ref)
            l.media[ref.id] = m
            p.insert(mediaID: ref.id, sourceFPS: m.fps)
        }
        return (p, l)
    }

    /// Color en un punto (0...1) de la imagen.
    static func color(_ image: CGImage, _ x: Double, _ y: Double) -> (r: Double, g: Double, b: Double) {
        var px = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: image.colorSpace!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
        return (Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
    }

    /// Nivel medio del audio exportado entre dos instantes.
    static func level(_ p: Project, _ l: Library, _ from: Double, _ to: Double) async throws -> Float {
        let url = dir.appendingPathComponent("\(UUID()).mov")
        try await Render(project: p, library: l).export(to: url, format: .prores) { _ in }
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .audio)[0]
        let all = try readMono(asset, track, rate: 48_000)
        let part = all[min(all.count, Int(from * 48_000))..<min(all.count, Int(to * 48_000))]
        // Entre raíz de 2: macOS sube 3 dB al mezclar a mono dos canales iguales.
        return (part.reduce(0) { $0 + $1 * $1 } / Float(max(part.count, 1)) / 2).squareRoot()
    }
}

private func gray(_ c: CGContext, _ v: Double) {
    c.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!, components: [v, v, v, 1])!)
    c.fill(CGRect(x: 0, y: 0, width: 4000, height: 4000))
}

@Suite struct TimeTests {
    func one(_ duration: Ticks = 4 * sec) -> (Project, UUID) {
        var p = Project()
        let ref = MediaRef(path: "/a.mov", duration: duration)
        p.media = [ref]
        let id = p.insert(mediaID: ref.id, sourceFPS: 30)!
        return (p, id)
    }

    @Test func rampsKeepFramesAndInvert() {
        for ramp in SpeedRamp.allCases {
            var (p, id) = one()
            p.update(id) { $0.ramp = ramp.points(for: $0) }
            let placed = p.layout()[0], map = placed.map
            #expect(placed.length % p.frame == 0 && placed.length > 0)
            #expect(map.source.last == p.clips[0].duration)
            for t in stride(from: Ticks(0), through: placed.length, by: 5000) {
                #expect(abs(map.local(at: map.source(at: t)) - t) <= 12, "\(ramp) en \(t)")
            }
        }
    }

    @Test func rampSurvivesSplitAndTrim() {
        var (p, id) = one()
        p.update(id) { $0.ramp = SpeedRamp.hero.points(for: $0) }
        let total = p.duration
        let right = p.split(at: total / 2)
        #expect(right != nil)
        #expect(abs(p.duration - total) <= 2 * p.frame)
        #expect(p.clips[0].start + p.clips[0].duration == p.clips[1].start)
        let before = p.duration
        p.trim(p.clips[1].id, endBy: -sec / 2)
        #expect(abs(before - p.duration - sec / 2) <= 2 * p.frame)
    }

    @Test func freezeInsertsAndSplits() throws {
        var (p, _) = one()
        p.update(p.clips[0].id) { $0.keys = [PlaceKey(t: 0, place: Place()), PlaceKey(t: 4 * sec, place: Place(scale: 3))] }
        let made = p.freeze(at: 2 * sec), id = try #require(made)
        #expect(p.clips.count == 3 && p.clips[1].id == id && p.duration == 6 * sec)
        #expect(p.clips[1].keys.isEmpty && p.clips[1].place.scale > 1.5)
        p.trim(id, startBy: sec / 2, endBy: sec)
        #expect(p.length(p.clips[1]) == 5 * sec / 2)
        let right = p.split(at: 3 * sec)
        #expect(right != nil)
        #expect(p.clips.count == 4 && p.clips[2].holdOffset == 3 * sec / 2)
        // En los bordes también se puede.
        let first = p.freeze(at: 0)
        #expect(first != nil && p.clips[0].isFrozen)
    }

    @Test func reverseGoesThereAndBack() {
        var (p, id) = one(10 * sec)
        p.trim(id, startBy: 2 * sec, endBy: -3 * sec)       // 2...7 s
        p.update(id) {
            $0.keys = [PlaceKey(t: 3 * sec, place: Place(x: 0.1)), PlaceKey(t: 6 * sec, place: Place(x: 0.5))]
            $0.ramp = SpeedRamp.slowDown.points(for: $0)
        }
        let before = p.clips[0]
        let copy = MediaRef(path: "/r.mov", duration: 5 * sec, origin: Span(mediaID: before.mediaID, start: 2 * sec, duration: 5 * sec, factor: 1))
        p.reverse(id, using: copy)
        #expect(p.isReversed(p.clips[0]) && p.clips[0].start == 0 && p.clips[0].duration == 5 * sec)
        #expect(p.clips[0].place(at: 1 * sec).x == 0.5 && p.clips[0].place(at: 4 * sec).x == 0.1)
        p.trim(id, startBy: 0, endBy: -sec / 4)
        p.reverse(id)
        #expect(p.clips[0].mediaID == before.mediaID && p.clips[0].start > 2 * sec && p.clips[0].start + p.clips[0].duration == 7 * sec)
        #expect(p.clips[0].keys == before.keys)
        p.reverse(id, using: copy)
        p.removeMedia(before.mediaID)       // sin el original no queda nada colgando
        #expect(p.clips.isEmpty && p.media.isEmpty)
    }

    @Test func keyframes() {
        var (p, id) = one()
        p.update(id) { $0.speed = 2 }
        let frame = p.frame
        func t(_ x: Ticks) -> Ticks { p.layout()[0].keyTime(at: x) }
        let a = t(0), b = t(sec)
        p.update(id) { c in
            c.addKey(at: a, frame: frame)
            c.setPlace(Place(x: 0.4), at: b, frame: frame)
        }
        #expect(p.clips[0].keys.count == 2 && p.clips[0].keys[1].t == 2 * sec)
        #expect(abs(p.clips[0].place(at: sec).x - 0.2) < 0.001)
        #expect(p.layout()[0].time(ofKey: 2 * sec) == sec)
        p.update(id) { $0.setPlace(Place(x: 0.6), at: b + 10, frame: frame) }     // el mismo cuadro
        #expect(p.clips[0].keys.count == 2)
        p.update(id) { $0.removeKey(1); $0.removeKey(0) }
        #expect(p.clips[0].keys.isEmpty)
    }

    @Test func savesEverythingAndOpensOldProjects() throws {
        var (p, id) = one()
        p.update(id) {
            $0.ramp = SpeedRamp.hero.points(for: $0); $0.chroma = ChromaKey(); $0.mask = Mask(shape: .line)
            $0.backdrop = Backdrop(kind: .blur); $0.sound.voice = 0.5; $0.fadeIn = sec; $0.keys = [PlaceKey(t: 5, place: Place(scale: 2))]
            $0.look.curves = Curves.presets[0].curves; $0.look.lut = LUTRef(file: "x.cube")
        }
        let url = Synth.dir.appendingPathComponent("p.motian")
        try p.save(to: url)
        #expect(try Project.load(url) == p)
        var q = p
        q.update(id) { $0.place.x = 1; $0.chroma = nil; $0.sound.gain = 3; $0.look.curves = nil; $0.mask = nil }
        #expect(q.sameCuts(as: p))
        q.update(id) { $0.look.toggle("echo") }
        #expect(!q.sameCuts(as: p))
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        json["version"] = 3
        json["clips"] = (json["clips"] as! [[String: Any]]).map { $0.filter { ["id", "mediaID", "start", "duration", "speed"].contains($0.key) } }
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let old = try Project.load(url)
        #expect(old.duration == 4 * sec && old.clips[0].place == Place() && old.clips[0].backdrop.kind == .black)
    }
}

@Suite struct ColorTests {
    @Test func scopesReadLevels() throws {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 240, 160, kCVPixelFormatType_64RGBAHalf, nil, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        for y in 0..<160 {
            let row = (CVPixelBufferGetBaseAddress(b!)! + y * CVPixelBufferGetBytesPerRow(b!)).assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<240 { row[x] = SIMD4(0.75, 0.75, 0.75, 1) }
        }
        CVPixelBufferUnlockBaseAddress(b!, [])
        let frame = try #require(ScopeFrame(b!))
        for kind in ScopeKind.allCases { #expect(frame.image(kind) != nil) }
        func near(_ i: CGImage, _ x: Double, _ y: Double) -> Double {
            (-6...6).flatMap { a in (-6...6).map { Synth.color(i, x + Double(a) * 0.003, y + Double($0) * 0.003).g } }.max()!
        }
        let wave = try #require(frame.image(.waveform))         // una línea al 75 %
        #expect(near(wave, 0.5, 0.25) > 0.5 && Synth.color(wave, 0.5, 0.5).g < 0.05)
        let vector = try #require(frame.image(.vectorscope))    // gris: todo al centro
        #expect(near(vector, 0.5, 0.5) > 0.5 && Synth.color(vector, 0.8, 0.5).g < 0.05)
    }

    @Test func curvesPassThroughTheirPoints() {
        for (_, c) in Curves.presets { for p in c.all { #expect(abs(Curves.value(p.x, c.all) - p.y) < 0.001) } }
        let v = (0...100).map { Curves.value(Double($0) / 100, Curves.presets[0].curves.all) }
        #expect(zip(v, v.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 })
    }

    @Test func readsCubes() throws {
        let invert = "TITLE \"x\"\nLUT_3D_SIZE 2\n" + (0..<8).map { "\(1 - $0 % 2) \(1 - $0 / 2 % 2) \(1 - $0 / 4)" }.joined(separator: "\r\n")
        #expect(try LUT(text: invert).size == 2)
        #expect(try LUT(text: "LUT_1D_SIZE 2\n0 0 0\n1 0.5 1\n").size == 33)
        for bad in ["", "LUT_3D_SIZE 2\n0 0 0", "LUT_3D_SIZE 99999\n0 0 0", "LUT_3D_SIZE 2\nDOMAIN_MAX 0 0 0\n" + String(repeating: "0 0 0\n", count: 8)] {
            #expect(throws: MotianError.self) { try LUT(text: bad) }
        }
    }

    @Test func lutAndCurvesReachThePicture() async throws {
        let m = try await Synth.video("gris", seconds: 1) { c, _ in gray(c, 0.25) }
        var (p, l) = Synth.project(m)
        let id = p.clips[0].id
        let cube = Synth.dir.appendingPathComponent("invert.cube")
        try ("LUT_3D_SIZE 2\n" + (0..<8).map { "\(1 - $0 % 2) \(1 - $0 / 2 % 2) \(1 - $0 / 4)" }.joined(separator: "\n")).write(to: cube, atomically: true, encoding: .utf8)
        func value() async throws -> Double { Synth.color(try await Render(project: p, library: l).frame(at: 0), 0.5, 0.5).g }
        let plain = try await value()
        let name = try LUT.install(cube)
        p.update(id) { $0.look.lut = LUTRef(file: name) }
        #expect(abs(try await value() - (1 - plain)) < 0.03)
        p.update(id) { $0.look.lut!.intensity = 0 }
        #expect(abs(try await value() - plain) < 0.02)
        p.update(id) { $0.look.lut = nil; $0.look.curves = Curves(all: [.init(0, 0.8), .init(1, 0.8)]) }
        #expect(abs(try await value() - 0.8) < 0.03)
        _ = l
    }
}

@Suite struct CutoutTests {
    @Test func greenScreenShowsWhatIsBehind() async throws {
        // Persona gris en el centro, sobre verde.
        let m = try await Synth.video("verde", seconds: 1) { c, _ in
            c.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            c.setFillColor(CGColor(gray: 0.6, alpha: 1)); c.fill(CGRect(x: 110, y: 40, width: 100, height: 100))
        }
        let red = try await Synth.video("rojo", seconds: 0.4) { c, _ in
            c.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        var (p, l) = Synth.project(m)
        let back = red.reference()
        p.media.append(back)
        l.media[back.id] = red
        p.update(p.clips[0].id) { $0.chroma = ChromaKey(color: RGB(0.1, 0.8, 0.2)); $0.backdrop = Backdrop(kind: .color, color: RGB(0, 0, 1)) }
        var image = try await Render(project: p, library: l).frame(at: sec / 2)
        var edge = Synth.color(image, 0.1, 0.5), middle = Synth.color(image, 0.5, 0.5)
        #expect(edge.b > 0.9 && edge.g < 0.1 && edge.r < 0.1)
        #expect(abs(middle.r - middle.g) < 0.06 && middle.r > 0.4)
        // Un video más corto de fondo se repite.
        p.update(p.clips[0].id) { $0.backdrop = Backdrop(kind: .video, mediaID: back.id) }
        image = try await Render(project: p, library: l).frame(at: 9 * sec / 10)
        edge = Synth.color(image, 0.1, 0.5); middle = Synth.color(image, 0.5, 0.5)
        #expect(edge.r > 0.6 && edge.b < 0.3 && abs(middle.r - middle.g) < 0.06)
    }

    @Test func placesMasksAndLooks() async throws {
        let m = try await Synth.video("blanco", seconds: 1) { c, _ in gray(c, 0.7) }
        var (p, l) = Synth.project(m)
        let id = p.clips[0].id
        func at(_ x: Double, _ y: Double) async throws -> Double { Synth.color(try await Render(project: p, library: l).frame(at: 0), x, y).r }
        p.update(id) { $0.place = Place(x: 0.25, y: 0.25, scale: 0.4) }     // abajo a la derecha
        #expect(try await at(0.75, 0.75) > 0.5)
        #expect(try await at(0.25, 0.25) < 0.02)
        #expect(try await at(0.5, 0.5) < 0.02)
        p.update(id) { $0.place = Place(); $0.mask = Mask(shape: .rectangle); $0.mask!.feather = 0; $0.mask!.width = 0.3 }
        #expect(try await at(0.5, 0.5) > 0.5)
        #expect(try await at(0.2, 0.5) < 0.02)
        p.update(id) { $0.mask!.onlyLook = true; $0.look.exposure = -3 }      // oscurece solo dentro
        #expect(try await at(0.5, 0.5) < 0.4)
        #expect(try await at(0.2, 0.5) > 0.6)
        _ = l
    }

    @Test func freezeHoldsOneImage() async throws {
        let m = try await Synth.video("sube") { c, f in gray(c, 0.1 + Double(f) / 60 * 0.8) }
        var (p, l) = Synth.project(m)
        p.freeze(at: sec)
        let r = try Render(project: p, library: l)
        let a = Synth.color(try await r.frame(at: sec), 0.5, 0.5).r, b = Synth.color(try await r.frame(at: 3 * sec - p.frame), 0.5, 0.5).r
        let after = Synth.color(try await r.frame(at: 4 * sec - p.frame), 0.5, 0.5).r
        #expect(abs(a - b) < 0.01 && after > b + 0.2 && p.duration == 4 * sec)
        _ = l
    }
}

@Suite struct SteadyTests {
    @Test func measuresKnownMovement() throws {
        let a = Synth.buffer(640, 360) { Synth.texture($0, 640, 360) }
        let b = Synth.buffer(640, 360) { Synth.texture($0, 640, 360, x: 8, y: 5) }
        let move = try #require(SteadyPath.move(from: a, to: b))
        #expect(abs(move.x * 640 - 8) < 1 && abs(move.y * 360 - 5) < 1, "\(move.x * 640) \(move.y * 360)")
        let c = Synth.buffer(640, 360) { Synth.texture($0, 640, 360, angle: 0.03) }
        let turn = try #require(SteadyPath.move(from: a, to: c))
        #expect(abs(turn.z - 0.03) < 0.006, "\(turn.z)")
    }

    /// Quieto, vertical (girado como lo graba un iPhone) y con un paneo de fondo.
    @Test(arguments: [(false, 0.0), (true, 0.0), (true, 1.2)]) func removesShake(turned: Bool, pan: Double) async throws {
        func shake(_ f: Int) -> (Double, Double, Double) {
            (7 * sin(Double(f) * 1.9) + 4 * sin(Double(f) * 0.9), 6 * cos(Double(f) * 1.4), 0.012 * sin(Double(f) * 1.1))
        }
        let m = try await Synth.video("tiembla", seconds: 2, size: (640, 360), turn: turned ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 360, ty: 0) : .identity) { c, f in
            let s = shake(f)
            Synth.texture(c, 640, 360, x: s.0 + pan * Double(f - 30), y: s.1, angle: s.2)
        }
        var (p, l) = Synth.project(m)
        let span = Span(mediaID: p.clips[0].mediaID, start: 0, duration: p.clips[0].duration, factor: 1)
        l.steady[span] = try await SteadyPath.analyze(span, media: m) { _ in }
        func wobble(_ p: Project) async throws -> Float {
            let url = Synth.dir.appendingPathComponent("\(UUID()).mov")
            try await Render(project: p, library: l).export(to: url, format: .prores) { _ in }
            let out = try await Media(url: url)
            let s = try await SteadyPath.analyze(Span(mediaID: UUID(), start: 0, duration: out.duration, factor: 1), media: out) { _ in }.steps
            var sum: Float = 0      // cambios bruscos de velocidad: un paneo parejo no cuenta
            for i in 2..<s.count {
                let x = s[i].x - 2 * s[i - 1].x + s[i - 2].x, y = s[i].y - 2 * s[i - 1].y + s[i - 2].y
                sum += abs(x) + abs(y) + abs(s[i].angle - 2 * s[i - 1].angle + s[i - 2].angle)
            }
            return sum / Float(s.count)
        }
        let before = try await wobble(p)
        p.update(p.clips[0].id) { $0.steady = span; $0.steadiness = 0.8 }
        let after = try await wobble(p)
        #expect(after < before * 0.3, "antes \(before), después \(after)")
    }
}

@Suite struct SoundTests {
    func tone(_ a: Float, _ f: Double = 440) -> (Double) -> Float { { a * Float(sin(2 * .pi * f * $0)) } }

    @Test func reversesPictureAndSound() async throws {
        // Imagen que se aclara y tono solo en la segunda mitad.
        let m = try await Synth.video("ida", tone: { $0 > 1 ? 0.5 * Float(sin(2 * .pi * 440 * $0)) : 0 }) { c, f in gray(c, 0.1 + Double(f) / 60 * 0.8) }
        var (p, l) = Synth.project(m)
        let span = Span(mediaID: p.clips[0].mediaID, start: 0, duration: 2 * sec, factor: 1), url = Synth.dir.appendingPathComponent("rev.mov")
        try await Reversed.generate(span, media: m, to: url) { _ in }
        let copy = try await Media(url: url, copyOf: m)
        #expect(copy.duration == 2 * sec)
        var ref = copy.reference()
        ref.origin = span
        l.media[ref.id] = copy
        let forward = try Render(project: p, library: l)
        p.reverse(p.clips[0].id, using: ref)
        let backward = try Render(project: p, library: l)
        for f in [Ticks(0), 15, 30, 59] {
            let a = Synth.color(try await forward.frame(at: (59 - f) * p.frame), 0.5, 0.5).r, b = Synth.color(try await backward.frame(at: f * p.frame), 0.5, 0.5).r
            #expect(abs(a - b) < 0.015, "cuadro \(f)")
        }
        #expect(try await Synth.level(p, l, 0.1, 0.9) > 0.25)
        #expect(try await Synth.level(p, l, 1.1, 1.9) < 0.01)
    }

    @Test func rampsExportWithSound() async throws {
        let m = try await Synth.video("rampa", tone: tone(0.1)) { c, _ in gray(c, 0.5) }
        for ramp in SpeedRamp.allCases {        // el estirado de macOS se bloqueaba con algunas
            var (p, l) = Synth.project(m)
            p.update(p.clips[0].id) { $0.ramp = ramp.points(for: $0) }
            let length = Double(p.duration) / 60_000, level = try await Synth.level(p, l, 0.05, length - 0.05)
            #expect(abs(level - 0.0707) < 0.012, "\(ramp): \(level)")
            l.media = [:]
        }
    }

    @Test func gainLimiterAndFades() async throws {
        let m = try await Synth.video("tono", tone: tone(0.1)) { c, _ in gray(c, 0.5) }
        var (p, l) = Synth.project(m)
        let id = p.clips[0].id, plain = try await Synth.level(p, l, 0.5, 1.5)
        #expect(abs(plain - 0.0707) < 0.008)
        p.update(id) { $0.sound.gain = 6 }
        #expect(abs(try await Synth.level(p, l, 0.5, 1.5) / plain - 2) < 0.1)
        p.update(id) { $0.sound.gain = 24 }         // 0.1 × 16 saturaría
        let loud = try await Synth.level(p, l, 0.5, 1.5)
        #expect(loud > 0.6 && loud < 0.69)
        p.update(id) { $0.sound.gain = 0; $0.fadeIn = sec; $0.fadeOut = sec }
        #expect(try await Synth.level(p, l, 0, 0.2) < plain * 0.2)
        #expect(try await Synth.level(p, l, 0.9, 1.1) > plain * 0.85)
        #expect(try await Synth.level(p, l, 1.85, 2) < plain * 0.2)
        let level = try #require(try await Sound.leveling(m, from: 0, length: 2 * sec))
        #expect(abs(level - 4) <= 1)        // un tono de 0.1 mide -23 dB
    }

    @Test func toneControls() async throws {
        let m = try await Synth.video("grave", tone: tone(0.1, 70)) { c, _ in gray(c, 0.5) }
        var (p, l) = Synth.project(m)
        let plain = try await Synth.level(p, l, 0.5, 1.5)
        p.update(p.clips[0].id) { $0.sound.bass = 10 }
        #expect(try await Synth.level(p, l, 0.5, 1.5) > plain * 2)
        p.update(p.clips[0].id) { $0.sound.bass = 0; $0.sound.treble = 10 }
        #expect(abs(try await Synth.level(p, l, 0.5, 1.5) / plain - 1) < 0.1)
        _ = l
    }

    @Test func musicDucksUnderSpeech() async throws {
        // Clip mudo en la mezcla (muy bajo), con "voz" marcada en el segundo central.
        let m = try await Synth.video("habla", seconds: 4, tone: tone(0.0001)) { c, _ in gray(c, 0.5) }
        var (p, l) = Synth.project(m)
        let wav = Synth.dir.appendingPathComponent("musica.wav")
        try Synth.sound(wav, seconds: 4, tone(0.4))
        let song = try await Song(url: wav), file = song.reference()
        l.songs[file.id] = song
        l.speech[p.clips[0].mediaID] = [(3 * sec / 2)..<(5 * sec / 2)]
        var music = MusicClip(file: file, at: 0)
        music.fadeOut = 0
        p.music = [music]
        let even = try await Synth.level(p, l, 1.7, 2.3)
        p.music[0].duck = 0.8
        #expect(abs(try await Synth.level(p, l, 1.7, 2.3) / even - 0.2) < 0.03)
        #expect(abs(try await Synth.level(p, l, 0.2, 1) / even - 1) < 0.05)
        #expect(abs(try await Synth.level(p, l, 3.2, 3.8) / even - 1) < 0.05)
    }
}
