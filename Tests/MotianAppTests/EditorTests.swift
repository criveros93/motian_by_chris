import AVFoundation
import Testing
@testable import MotianApp
@testable import MotianCore

/// Usa el mismo Editor que la app, con videos pequeños generados al momento.
@MainActor @Suite(.serialized) struct EditorTests {
    let dir: URL
    var recovery: URL { dir.appendingPathComponent("auto.json") }

    init() throws {
        Support.root = FileManager.default.temporaryDirectory.appendingPathComponent("motian-pruebas-\(getpid())")   // nunca la carpeta real
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("motian-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func video(_ name: String, seconds: Int = 2) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer)
        for f in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        return url
    }

    func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done(), "tiempo agotado: \(what)")
    }

    @Test func opensSeveralFilesDeliveredSeparately() async throws {
        let e = Editor(recoveryURL: recovery)
        for name in ["a.mov", "b.mov", "c.mov"] { e.open([try await video(name)]) }
        e.open([dir.appendingPathComponent("a.mov")])
        try await wait("cuatro clips") { e.project.clips.count == 4 && !e.loading }
        #expect(e.project.media.count == 3)
        #expect(e.project.duration == 8 * ticksPerSecond)
    }

    @Test func splitDeleteUndoRedo() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov")])
        try await wait("clip") { !e.project.clips.isEmpty }
        let original = e.project
        e.seek(ticksPerSecond)
        e.split()
        #expect(e.project.clips.count == 2 && e.selection == e.project.clips[1].id)
        e.deleteSelection()
        #expect(e.project.duration == ticksPerSecond && e.selection == nil)
        e.undo(); e.undo()
        #expect(e.project == original)
        e.redo(); e.redo()
        #expect(e.project.duration == ticksPerSecond)
        #expect(e.playhead < e.project.duration)
        #expect(!e.canRedo)
    }

    @Test func sliderDragIsOneUndo() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov")])
        try await wait("clip") { !e.project.clips.isEmpty }
        let id = e.project.clips[0].id, item = e.player.currentItem
        for v in 1...10 { e.edit("exposure") { $0.update(id) { $0.look.exposure = Float(v) / 10 } } }
        e.endGesture()
        #expect(e.project.clips[0].look.exposure == 1)
        #expect(e.player.currentItem === item)      // cambiar color no reinicia el reproductor
        e.undo()
        #expect(e.project.clips[0].look.exposure == 0)
    }

    @Test func recoversUnsavedWorkEvenWhenOpeningAFile() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov")])
        try await wait("clip") { !e.project.clips.isEmpty }
        e.seek(ticksPerSecond)
        e.split()
        try await Task.sleep(for: .seconds(1))      // espera del autoguardado
        let b = try await video("b.mov")
        let again = Editor(recoveryURL: recovery)
        again.open([b])
        try await wait("recuperado y agregado") { again.project.clips.count == 3 }
        #expect(again.dirty)
        #expect(Array(again.project.clips.prefix(2)) == e.project.clips)
    }

    @Test func opensProjectAfterItsVideoMoved() async throws {
        let e = Editor(recoveryURL: recovery)
        let a = try await video("a.mov")
        e.open([a])
        try await wait("clip") { !e.project.clips.isEmpty }
        let file = dir.appendingPathComponent("p.motian"), moved = dir.appendingPathComponent("movido.mov")
        try e.project.save(to: file)
        try FileManager.default.moveItem(at: a, to: moved)
        let other = Editor(recoveryURL: dir.appendingPathComponent("otro.json"))
        other.open([file])
        try await wait("proyecto") { !other.project.clips.isEmpty }
        #expect(!other.dirty && other.fileURL == file)
        #expect(other.project.media[0].name == "movido")
    }

    @Test func refusesToOverwriteOriginal() async throws {
        let e = Editor(recoveryURL: recovery)
        let a = try await video("a.mov")
        e.open([a])
        try await wait("clip") { !e.project.clips.isEmpty }
        let render = try Render(project: e.project, library: e.library)
        await #expect(throws: MotianError.self) { try await render.export(to: a, format: .hevc) { _ in } }
        let out = dir.appendingPathComponent("out.mov")
        try await render.export(to: out, format: .hevc) { _ in }
        #expect(try await Media(url: out).duration == 2 * ticksPerSecond)
    }

    @Test func badFileShowsMessage() async throws {
        let e = Editor(recoveryURL: recovery)
        let bad = dir.appendingPathComponent("malo.mov")
        try Data("hola".utf8).write(to: bad)
        e.open([bad])
        try await wait("mensaje") { e.message != nil && !e.loading }
        #expect(e.project.media.isEmpty)
    }

    /// Tono de 440 Hz a media amplitud.
    func tone(_ name: String, seconds: Double) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        let n = Int(seconds * 48_000), buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
        buffer.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { buffer.floatChannelData![0][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / 48_000) }
        try file.write(from: buffer)
        return url
    }

    @Test func musicFollowsVolumeFadesAndVideoLength() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov", seconds: 4), try tone("cancion.wav", seconds: 20)])
        try await wait("video y canción") { !e.project.clips.isEmpty && e.project.music.count == 1 && !e.loading }
        #expect(e.selectedMusic != nil || e.selection != nil)
        let id = e.project.music[0].id
        e.edit { $0.updateMusic(id) { $0.at = ticksPerSecond; $0.volume = 0.5; $0.fadeOut = ticksPerSecond } }
        let out = dir.appendingPathComponent("out.mov")
        try await Render(project: e.project, library: e.library).export(to: out, format: .prores) { _ in }
        #expect(try await Media(url: out).duration == 4 * ticksPerSecond)
        let peaks = try await Song(url: out).peaks          // 25 por segundo
        #expect(peaks[2..<23].max()! < 0.01)                // aún no empieza
        #expect(abs(peaks[40..<70].max()! - 0.25) < 0.03)   // mitad de volumen
        #expect(peaks[94..<98].max()! < 0.08)               // termina bajando
    }

    @Test func transitionsSpeedAndTitlesExportFullLength() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov"), try await video("b.mov"), try await video("c.mov")])
        try await wait("clips") { e.project.clips.count == 3 && !e.loading }
        e.edit { $0.applyTransitionToAll(Transition(kind: .iris)) }
        let slow = e.project.clips[1].id
        e.edit { $0.update(slow) { $0.speed = 0.5 } }
        e.seek(0)
        e.addTitle()
        #expect(e.selectedTitle != nil)
        #expect(e.project.duration == 7 * ticksPerSecond)       // 2 + 4 + 2 - 0.5 - 0.5
        let out = dir.appendingPathComponent("out.mov")
        try await Render(project: e.project, library: e.library).export(to: out, format: .hevc) { _ in }
        #expect(try await Media(url: out).duration == 7 * ticksPerSecond)
        e.deleteSelection()
        #expect(e.project.titles.isEmpty && e.project.clips.count == 3)
    }

    @Test func smoothSlowMotionKeepsWorkingAfterReopening() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov", seconds: 1)])
        try await wait("clip") { !e.project.clips.isEmpty && !e.loading }
        let id = e.project.clips[0].id
        #expect(e.smoothFactor(e.project.clips[0]) == 1)
        e.edit { $0.update(id) { $0.speed = 0.5 } }
        #expect(e.smoothFactor(e.project.clips[0]) == 2)
        e.smooth(e.project.clips[0])
        try await wait("suavizado") { e.smoothing == nil }
        try #require(e.isSmoothed(e.project.clips[0]), "\(e.message ?? "")")
        let ref = e.project.clips[0].smooth!, cached = SmoothVideo.cacheURL(ref, media: e.library.media[ref.mediaID]!)
        defer { try? FileManager.default.removeItem(at: cached) }
        let track = try await AVURLAsset(url: cached).loadTracks(withMediaType: .video)[0]
        #expect(abs(try await track.load(.nominalFrameRate) - 60) < 1.5)
        let file = dir.appendingPathComponent("p.motian")
        try e.project.save(to: file)
        let other = Editor(recoveryURL: dir.appendingPathComponent("otro.json"))
        other.open([file])
        try await wait("proyecto") { !other.project.clips.isEmpty }
        #expect(other.isSmoothed(other.project.clips[0]))
        e.edit { $0.update(id) { $0.speed = 0.25 } }
        #expect(e.smoothFactor(e.project.clips[0]) == 4)
    }

    @Test func smartToolsAreOneUndoEach() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov", seconds: 6), try await video("b.mov", seconds: 5)])
        try await wait("clips") { e.project.clips.count == 2 && !e.loading }
        let before = e.project
        e.makeMovie(style: MovieStyle.find("reel")!, seconds: 8, aspect: .vertical, title: "Test", song: try tone("s.wav", seconds: 12))
        try await wait("película") { !e.busy && e.project != before }
        #expect(e.project.clips.count > 4 && e.project.music.count == 1 && e.project.canvas == .vertical)
        let out = dir.appendingPathComponent("out.mov")
        try await Render(project: e.project, library: e.library).export(to: out, format: .hevc) { _ in }
        #expect(try await Media(url: out).duration == e.project.duration)
        #expect(try await Media(url: out).size == CGSize(width: 180, height: 320))
        e.undo()
        #expect(e.project == before)
        e.enhance(nil)
        try await wait("mejora") { !e.busy }
        #expect(e.project.clips.allSatisfy { $0.look.exposure > 0 })       // los videos de prueba son oscuros
        e.undo()
        #expect(e.project == before)
        e.removeSilences(nil)       // no tienen audio
        try await wait("silencios") { !e.busy }
        #expect(e.project == before && e.message != nil)
    }

    @Test func cancelingLeavesProjectUntouched() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov", seconds: 6)])
        try await wait("clip") { !e.project.clips.isEmpty && !e.loading }
        let before = e.project
        e.enhance(nil)
        e.cancelWork()
        try await wait("cancelado") { !e.busy }
        #expect(e.project == before && e.work == nil)
    }

    // MARK: Fase 4

    @Test func reversesReloadsAndRegenerates() async throws {
        let e = Editor(recoveryURL: recovery)
        e.start()
        e.open([try await video("a.mov")])
        try await wait("clip") { e.project.clips.count == 1 && !e.loading }
        let original = e.project.clips[0]
        e.reverse(original)
        try await wait("reversa") { !e.busy }
        #expect(e.message == nil && e.project.isReversed(e.project.clips[0]) && e.project.duration == 2 * ticksPerSecond)
        let copy = try #require(e.project.media.first { $0.origin != nil })
        #expect(copy.path.hasPrefix(Support.root.path))
        try await wait("respaldo") { (try? String(contentsOf: recovery, encoding: .utf8))?.contains("origin") == true }

        // Si la copia desaparece, se rehace sola al abrir.
        try FileManager.default.removeItem(atPath: copy.path)
        let again = Editor(recoveryURL: recovery)
        again.start()
        try await wait("reabierto") { again.project.clips.count == 1 && !again.loading }
        #expect(again.message == nil && FileManager.default.fileExists(atPath: copy.path))
        again.reverse(again.project.clips[0])
        #expect(again.project.clips[0].mediaID == original.mediaID && again.project.clips[0].start == original.start)
        again.undo()
        #expect(again.project.isReversed(again.project.clips[0]))
    }

    @Test func freezesAnimatesAndUndoes() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov")])
        try await wait("clip") { e.project.clips.count == 1 && !e.loading }
        let before = e.project
        e.seek(ticksPerSecond)
        e.freezeFrame()
        #expect(e.project.clips.count == 3 && e.current?.isFrozen == true && e.project.duration == 4 * ticksPerSecond)
        e.undo()
        #expect(e.project == before)

        let clip = e.project.clips[0]
        e.selection = clip.id
        e.seek(0)
        e.toggleKey(clip)
        e.seek(ticksPerSecond)
        e.toggleKey(e.project.clips[0])
        #expect(e.project.clips[0].keys.count == 2 && e.keyIndex(e.project.clips[0]) == 1)
        e.jumpToKey(e.project.clips[0], forward: false)
        #expect(e.playhead == 0)
        e.toggleKey(e.project.clips[0])
        #expect(e.project.clips[0].keys.count == 1)
        for move in Move.allCases {
            e.apply(move, to: e.project.clips[0])
            #expect(e.project.clips[0].keys.count >= 2, "\(move)")
        }
    }

    @Test func smartToolsExplainWhenThereIsNothingToDo() async throws {
        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov")])      // imagen fija y sin sonido
        try await wait("clip") { e.project.clips.count == 1 && !e.loading }
        let before = e.project, clip = e.project.clips[0]
        let actions: [() -> Void] = [{ e.stabilize(clip) }, { e.isolateVoice(clip) }, { e.levelAudio(clip) }, { e.findKeyColor(clip) }]
        for action in actions {
            e.message = nil
            action()
            try await wait("fin") { !e.busy }
            #expect(e.message != nil && e.project == before)
        }
    }

    @Test func cutsVideoToTheSong() async throws {
        // Un golpe cada medio segundo.
        let url = dir.appendingPathComponent("ritmo.wav"), rate = 44_100.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 8))!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let t = (Double(i) / rate).truncatingRemainder(dividingBy: 0.5)
            buffer.floatChannelData![0][i] = Float(sin(2 * .pi * 80 * t) * exp(-t * 15)) * 0.7
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)

        let e = Editor(recoveryURL: recovery)
        e.open([try await video("a.mov", seconds: 6)])
        try await wait("clip") { e.project.clips.count == 1 && !e.loading }
        e.addMusic([url])
        try await wait("ritmo") { !e.rhythms.isEmpty }
        let song = e.project.music[0], before = e.project
        #expect(e.rhythms[song.file.id]?.tempo.map { abs($0 - 120) <= 2 } == true && !e.beatTimes.isEmpty)
        e.cutToBeat(song, pace: .two, zoom: true)
        #expect(e.project.clips.count >= 5 && e.project.duration == before.duration)
        e.undo()
        #expect(e.project == before)
        e.alignCuts(song, pace: .beat)          // con un solo clip no hay cortes que mover
        #expect(e.project == before && e.message != nil)
    }

    @Test func pickingATransitionPlaysJustThatCut() async throws {
        let e = Editor(recoveryURL: recovery)
        for name in ["a.mov", "b.mov"] { e.open([try await video(name, seconds: 3)]) }
        try await wait("clips") { e.project.clips.count == 2 && !e.loading }
        let before = e.project, second = e.project.clips[1]
        e.selection = nil

        /// Reproduce hasta que se detiene sola; devuelve por dónde pasó.
        func watch(_ what: String) async throws -> (from: Ticks, to: Ticks) {
            let from = e.playhead
            #expect(e.selection == second.id)
            try await wait("\(what): arranca") { e.player.rate != 0 }
            try await wait("\(what): se detiene") { e.player.rate == 0 }
            try await Task.sleep(for: .milliseconds(200))
            #expect(e.player.rate == 0 && abs(e.player.currentTime().ticks - e.playhead) <= e.project.frame)
            return (from, e.playhead)
        }
        for kind in [TransitionKind.whip, .burn] {       // la segunda solo cambia el tipo
            e.setTransition(kind, on: e.project.clips[1])
            let cut = e.project.layout()[1], seen = try await watch(kind.name)
            #expect(cut.clip.transition?.kind == kind && cut.overlap > 0)
            #expect(seen.from < cut.start && seen.to > cut.start + cut.overlap && seen.to < e.project.duration - ticksPerSecond)
        }
        e.setTransition(nil, on: e.project.clips[1])     // el corte seco también se muestra
        #expect(try await watch("corte").to > e.project.layout()[1].start)
        e.undo(); e.undo(); e.undo()
        #expect(e.project == before)

        // Si la persona toma el control, la muestra ya no detiene la reproducción.
        e.previewTransition(second.id)
        try await wait("arranca") { e.player.rate != 0 }
        let stop = e.project.layout()[1].start + ticksPerSecond
        e.togglePlay(); e.togglePlay()
        try await wait("sigue") { e.playhead > stop + ticksPerSecond / 4 }
        #expect(e.player.rate != 0)
        e.player.pause()
        e.previewTransition(e.project.clips[0].id)       // el primero no tiene unión
        #expect(e.player.rate == 0)
    }
}
