import AVFoundation
import AppKit
import MotianCore
import UniformTypeIdentifiers

enum InspectorTab: String, CaseIterable, Identifiable {
    case effects = "Effects", color = "Color", motion = "Motion", cutout = "Cutout", speed = "Speed", audio = "Audio", transition = "Transition"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .effects: "sparkles"
        case .color: "slider.horizontal.3"
        case .motion: "move.3d"
        case .cutout: "person.crop.rectangle"
        case .speed: "gauge.with.needle"
        case .audio: "waveform"
        case .transition: "circle.lefthalf.filled"
        }
    }
}

enum SmartSheet: String, Identifiable {
    case movie, styles, captions
    var id: String { rawValue }
}

extension UTType {
    static var motian: UTType { UTType(filenameExtension: "motian") ?? .json }
}

@MainActor @Observable
final class Editor {
    let player = AVPlayer()
    private(set) var project = Project()
    private(set) var library = Library()
    private(set) var strips: [UUID: [CGImage]] = [:]
    private(set) var playhead: Ticks = 0
    private(set) var playing = false
    private(set) var fileURL: URL?
    private(set) var dirty = false
    private(set) var loading = false { didSet { if !loading { openPending() } } }
    var progress: Double?
    var selection: UUID?        // un clip, un texto o una canción
    var tab = InspectorTab.effects
    private(set) var smoothing: (clip: UUID, progress: Double)?
    private var smoothTask: Task<Void, Never>?
    var sheet: SmartSheet?
    private(set) var work: (label: String, progress: Double)?
    private var workTask: Task<Void, Never>?
    private var analyses: [UUID: Analysis] = [:]
    private(set) var rhythms: [UUID: Rhythm] = [:]      // por canción
    private var findingBeats = false
    private var previews: [String: CGImage] = [:]
    private var previewQueue: Task<Void, Never>?
    var scope: ScopeKind? { didSet { watchScope() } }
    private(set) var scopeImage: CGImage?
    private var listening = false
    var format = ExportFormat.hevc
    var message: String?

    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private var lastKey: String?
    private var seeking = false
    private var pendingSeek: Ticks?
    private var trailer: (end: Ticks, waiting: Bool)?   // muestra de una transición: dónde parar y si aún no arranca
    private var exportTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var started = false
    private var recovering = false
    private var pendingOpen: [URL] = []
    private let recoveryURL: URL

    var busy: Bool { progress != nil || loading }
    var canUndo: Bool { !undoStack.isEmpty && !busy }
    var canRedo: Bool { !redoStack.isEmpty && !busy }
    var title: String {
        (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + (dirty ? " — unsaved" : "")
    }
    /// El clip elegido o, si no hay, el que se está viendo.
    var current: TimelineClip? {
        project.clips.first { $0.id == selection } ?? project.clip(at: playhead)?.clip
    }
    var selectedTitle: Title? { project.titles.first { $0.id == selection } }
    var selectedMusic: MusicClip? { project.music.first { $0.id == selection } }

    init(recoveryURL: URL = Editor.defaultRecoveryURL) {
        self.recoveryURL = recoveryURL
        player.actionAtItemEnd = .pause
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playing = self.player.rate != 0
                if self.playing && !self.seeking { self.playhead = min(max(0, time.ticks), self.project.duration) }
                if self.playing, !self.seeking, let t = self.trailer, !t.waiting, self.playhead >= t.end {
                    self.player.pause()
                    self.playing = false
                    self.seek(t.end)
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeRecovery() }
        }
    }

    // MARK: Edición

    /// Todo cambio pasa por aquí. Los cambios seguidos con la misma `key` se deshacen juntos.
    func edit(_ key: String? = nil, _ change: (inout Project) -> Void) {
        guard !busy else { return }
        var next = project
        change(&next)
        guard next != project else { return }
        if key == nil || key != lastKey { undoStack.append(project) }
        lastKey = key
        redoStack = []
        apply(next)
        touch()
    }

    func endGesture() { lastKey = nil }

    func undo() {
        guard canUndo else { return }
        redoStack.append(project)
        lastKey = nil
        apply(undoStack.removeLast())
        touch()
    }

    func redo() {
        guard canRedo else { return }
        undoStack.append(project)
        lastKey = nil
        apply(redoStack.removeLast())
        touch()
    }

    private func apply(_ next: Project) {
        let sameCuts = next.sameCuts(as: project)
        project = next
        if let selection, project.index(selection) == nil, selectedTitle == nil, selectedMusic == nil {
            self.selection = nil
        }
        do {
            if sameCuts, let item = player.currentItem {
                try Render.refresh(item, project: project, library: library)
            } else if project.clips.isEmpty {
                player.pause()
                player.replaceCurrentItem(with: nil)
                playhead = 0
            } else {
                player.pause()
                player.replaceCurrentItem(with: try Render(project: project, library: library).playerItem())
                seek(playhead)
            }
        } catch { message = error.localizedDescription }
        listen()
        findBeats()
    }

    func split() {
        message = nil
        edit { p in if let right = p.split(at: playhead) { selection = right } }
        if project.layout().contains(where: { playhead >= $0.start && playhead <= $0.start + $0.overlap && $0.overlap > 0 }) {
            message = "You can't split inside a transition."
        }
    }
    func deleteSelection() {
        guard let selection else { return }
        edit { $0.delete(selection) }
    }
    func duplicateSelection() {
        guard let selection else { return }
        edit { p in self.selection = p.duplicate(selection) }
    }
    func addToTimeline(_ mediaID: UUID, at index: Int? = nil) {
        guard let m = library.media[mediaID] else { return }
        edit { p in selection = p.insert(mediaID: mediaID, at: index, sourceFPS: m.fps) }
        if let selection, let start = project.startOf(selection) { seek(start) }
    }

    // MARK: Textos y música

    func addTitle() {
        guard !project.clips.isEmpty else { return }
        var title = Title(at: playhead)
        title.duration = min(title.duration, max(project.frame, project.duration - playhead))
        edit { p in
            p.titles.append(title)
            selection = title.id
        }
    }

    func chooseMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addMusic(panel.urls) }
    }

    /// Las canciones se colocan una tras otra, desde el inicio.
    func addMusic(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        loading = true
        message = nil
        Task {
            var new: [MusicClip] = [], errors: [String] = []
            var at = project.music.map { $0.at + $0.duration }.max() ?? 0
            for url in urls {
                do {
                    let song = try await Song(url: url)
                    let file = song.reference()
                    library.songs[file.id] = song
                    new.append(MusicClip(file: file, at: at))
                    at += file.duration
                } catch { errors.append(error.localizedDescription) }
            }
            loading = false
            edit { p in
                p.music += new
                if let last = new.last { selection = last.id }
            }
            if !errors.isEmpty { message = errors.joined(separator: "\n") }
        }
    }

    // MARK: Cámara lenta fluida

    /// Cuántos cuadros por cada uno original hacen falta; 1 si ya es fluido.
    func smoothFactor(_ clip: TimelineClip) -> Int {
        guard let m = library.media[clip.mediaID], clip.slowest < 1, !clip.isFrozen else { return 1 }
        return min(8, Int((Double(project.fps) / (Double(m.fps) * clip.slowest) - 0.05).rounded(.up)))
    }

    func isSmoothed(_ clip: TimelineClip) -> Bool {
        clip.isSmooth && clip.smooth.map { library.smooth[$0] != nil } == true
    }

    /// Trabaja en segundo plano: se puede seguir editando.
    func smooth(_ clip: TimelineClip) {
        let factor = smoothFactor(clip)
        guard smoothing == nil, factor > 1, let m = library.media[clip.mediaID] else { return }
        let ref = SmoothRef(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: factor)
        smoothing = (clip.id, 0)
        message = nil
        smoothTask = Task {
            defer { smoothing = nil }
            do {
                let file = SmoothVideo.cacheURL(ref, media: m)
                if !FileManager.default.fileExists(atPath: file.path) {
                    // `generate` no está atada al hilo principal, así que no traba la interfaz.
                    try await SmoothVideo.generate(ref, media: m, to: file) { [weak self] value in
                        Task { @MainActor in if self?.smoothing != nil { self?.smoothing?.progress = value } }
                    }
                }
                library.smooth[ref] = try await SmoothVideo(url: file)
                while busy { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
                if project.clips.contains(where: { $0.id == clip.id && $0.smooth == ref }) {
                    reload()        // se regeneró un archivo borrado: el proyecto no cambia
                } else {
                    edit { $0.update(clip.id) { $0.smooth = ref } }
                }
            } catch {
                message = Task.isCancelled ? "Smoothing canceled" : error.localizedDescription
            }
        }
    }

    func cancelSmooth() { smoothTask?.cancel() }

    private func reload() {
        guard !project.clips.isEmpty else { return }
        do {
            player.pause()
            player.replaceCurrentItem(with: try Render(project: project, library: library).playerItem())
            seek(playhead)
        } catch { message = error.localizedDescription }
    }

    // MARK: Herramientas inteligentes

    /// Trabajo largo: bloquea la edición, muestra avance y aplica el resultado como un solo cambio.
    private func run(_ label: String, _ body: @escaping () async throws -> ((inout Project) -> Void)?) {
        guard !busy else { return }
        player.pause()
        loading = true
        message = nil
        work = (label, 0)
        workTask = Task {
            var change: ((inout Project) -> Void)?
            do {
                change = try await body()
                try Task.checkCancellation()
            } catch {
                change = nil
                message = Task.isCancelled ? "\(label) canceled" : error.localizedDescription
            }
            work = nil
            loading = false
            if let change { edit(nil, change) }
        }
    }

    func cancelWork() { workTask?.cancel() }

    private func setProgress(_ value: Double) { if work != nil { work?.progress = value } }

    private func analyze(_ ids: [UUID]) async throws {
        let todo = Set(ids).filter { analyses[$0] == nil }
        for (n, id) in todo.enumerated() {
            guard let m = library.media[id] else { continue }
            analyses[id] = try await Analysis.run(m) { [weak self] value in
                Task { @MainActor in self?.setProgress((Double(n) + value) / Double(todo.count)) }
            }
        }
    }

    /// Un clip, o todos si es nil.
    func enhance(_ clip: TimelineClip?) {
        let clips = clip.map { [$0] } ?? project.clips
        run("Auto Enhance") { [self] in
            try await analyze(clips.map(\.mediaID))
            let found = analyses
            message = clips.count == 1 ? "Enhanced. Fine-tune it in Color." : "Enhanced \(clips.count) clips. Fine-tune them in Color."
            return { p in
                for c in clips {
                    guard let e = found[c.mediaID]?.enhancement(from: c.start, length: c.duration) else { continue }
                    p.update(c.id) {
                        ($0.look.exposure, $0.look.temperature) = (e.exposure, e.temperature)
                        ($0.look.contrast, $0.look.saturation) = (e.contrast, e.saturation)
                        $0.look.brightness = 0
                    }
                }
            }
        }
    }

    func followSubject(_ clip: TimelineClip) {
        run("Finding the subject") { [self] in
            try await analyze([clip.mediaID])
            guard let path = analyses[clip.mediaID]?.focusPath(), !path.isEmpty
            else { throw MotianError.message("No clear subject found in this video") }
            return { $0.update(clip.id) { $0.fill = true; $0.focus = path } }
        }
    }

    func applyStyle(_ style: MovieStyle) {
        edit { $0.apply(style) }
        message = "\(style.name) style applied. Press ⌘Z to undo."
    }

    func makeMovie(style: MovieStyle, seconds: Int?, aspect: Aspect, title: String, song: URL?) {
        let refs = project.media.filter { $0.origin == nil }
        run("Auto Movie") { [self] in
            try await analyze(refs.map(\.id))
            var file: MediaRef?
            if let song {
                let known = project.music.first { $0.file.path == song.path && library.songs[$0.file.id] != nil }?.file
                let ref: MediaRef
                if let known { ref = known } else {
                    let loaded = try await Song(url: song)
                    ref = loaded.reference()
                    library.songs[ref.id] = loaded
                }
                if rhythms[ref.id] == nil, let s = library.songs[ref.id] { rhythms[ref.id] = try await Beats.find(s) }
                file = ref
            }
            let facts = library.media.mapValues { (fps: $0.fps, landscape: $0.size.width > $0.size.height) }
            let movie = try AutoMovie(style: style, length: seconds.map { Ticks($0) * ticksPerSecond }, aspect: aspect, title: title,
                                      song: file, beats: file.flatMap { rhythms[$0.id] }.map { $0.isSteady ? $0.beats : [] } ?? [])
                .build(media: refs, facts: facts, analysis: analyses)
            let made = Int((Double(movie.duration) / Double(ticksPerSecond)).rounded())
            message = "Created a \(made)-second movie from \(movie.clips.count) moments. Everything is editable; press ⌘Z to go back."
            playhead = 0
            selection = nil
            return { $0 = movie }
        }
    }

    func makeCaptions(language: Locale) {
        run("Captions") { [self] in
            work?.progress = -1     // sin avance conocido
            let words = try await Captions.transcribe(project, library: library, language: language)
            let vertical = Render.canvasSize(project, library).map { $0.height > $0.width } ?? false
            let titles = Captions.titles(words, project: project, vertical: vertical)
            guard !titles.isEmpty else { throw MotianError.message("No speech found in your clips") }
            message = "Added \(titles.count) captions. Click one in the timeline to edit it."
            return { p in
                p.titles.removeAll(where: \.isCaption)
                p.titles += titles
            }
        }
    }

    var hasCaptions: Bool { project.titles.contains(where: \.isCaption) }
    func removeCaptions() { edit { $0.titles.removeAll(where: \.isCaption) } }

    /// Un clip, o todos si es nil.
    func removeSilences(_ clip: TimelineClip?) {
        let clips = (clip.map { [$0] } ?? project.clips).filter { !$0.isFrozen }
        run("Remove Silences") { [self] in
            var keep: [(UUID, [Range<Ticks>])] = []
            for (n, c) in clips.enumerated() {
                guard let m = library.media[c.mediaID] else { continue }
                let ranges = try await Silence.speech(in: m, from: c.start, length: c.duration)
                if !ranges.isEmpty { keep.append((c.id, ranges)) }
                setProgress(Double(n + 1) / Double(clips.count))
            }
            guard !keep.isEmpty else { throw MotianError.message("No clear pauses between sounds found, so nothing was removed") }
            var after = project
            for (id, ranges) in keep { after.keep(ranges, of: id) }
            let saved = Double(project.duration - after.duration) / Double(ticksPerSecond)
            message = saved < 0.1 ? "No silences to remove." : String(format: "Removed %.1f seconds of silence.", saved)
            return { $0 = after }
        }
    }

    // MARK: Herramientas de clip

    func freezeFrame() {
        message = nil
        var made: UUID?
        edit { p in made = p.freeze(at: playhead) }
        if let made { selection = made; tab = .speed } else { message = "You can't freeze a frame inside a transition or another freeze." }
    }

    /// Pone el clip al revés, o de vuelta al derecho.
    func reverse(_ clip: TimelineClip) {
        if project.isReversed(clip) { return edit { $0.reverse(clip.id) } }
        guard let m = library.media[clip.mediaID], !clip.isFrozen else { return }
        run("Reversing") { [self] in
            let span = Span(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: 1)
            // Si ya se había hecho para este tramo, se reutiliza.
            if let known = project.media.first(where: { $0.origin == span }) { return { $0.reverse(clip.id, using: known) } }
            let file = Reversed.url(span, media: m)
            if !FileManager.default.fileExists(atPath: file.path) {
                try await Reversed.generate(span, media: m, to: file) { [weak self] value in Task { @MainActor in self?.setProgress(value) } }
            }
            let copy = try await Media(url: file, copyOf: m)
            var ref = copy.reference()
            ref.origin = span
            library.media[ref.id] = copy
            makeStrips([ref.id])
            return { $0.reverse(clip.id, using: ref) }
        }
    }

    func stabilize(_ clip: TimelineClip) {
        guard let m = library.media[clip.mediaID] else { return }
        run("Stabilizing") { [self] in
            // Un congelado usa un solo instante: no hay nada que analizar alrededor.
            let span = Span(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: 1)
            let path = try await SteadyPath.analyze(span, media: m) { [weak self] value in Task { @MainActor in self?.setProgress(value) } }
            guard !path.isAlreadySteady else { throw MotianError.message("This clip is already steady, so it was left as is.") }
            library.steady[span] = path
            return { $0.update(clip.id) { $0.steady = span } }
        }
    }

    func isolateVoice(_ clip: TimelineClip) {
        guard let m = library.media[clip.mediaID] else { return }
        run("Isolating Voice") { [self] in
            let span = Span(mediaID: clip.mediaID, start: clip.start, duration: clip.duration, factor: 1)
            library.voices[span] = try await VoiceIsolation.make(span, media: m) { [weak self] value in
                Task { @MainActor in self?.setProgress(value) }
            }
            return { $0.update(clip.id) { $0.voiceOnly = span } }
        }
    }

    /// Un clip, o todos si es nil: que se oigan a un volumen parecido.
    func levelAudio(_ clip: TimelineClip?) {
        let clips = (clip.map { [$0] } ?? project.clips).filter { !$0.isFrozen }
        run("Auto Level") { [self] in
            var gains: [UUID: Float] = [:]
            for (n, c) in clips.enumerated() {
                if let m = library.media[c.mediaID] { gains[c.id] = try await Sound.leveling(m, from: c.start, length: c.duration) }
                setProgress(Double(n + 1) / Double(clips.count))
            }
            guard !gains.isEmpty else { throw MotianError.message("No sound found to level.") }
            message = gains.count == 1 ? String(format: "Volume adjusted by %+.0f dB.", gains.first!.value) : "Leveled \(gains.count) clips."
            return { p in for (id, gain) in gains { p.update(id) { $0.sound.gain = gain } } }
        }
    }

    func findKeyColor(_ clip: TimelineClip) {
        run("Finding the screen color") { [self] in
            var p = project
            p.update(clip.id) { c in
                (c.look, c.chroma, c.mask, c.backdrop, c.place, c.keys) = (Look(), nil, nil, Backdrop(), Place(), [])
            }
            guard let placed = p.layout().first(where: { $0.clip.id == clip.id }) else { return nil }
            let inside = playhead >= placed.start + placed.overlap && playhead < placed.end
            let image = try await Render(project: p, library: library).frame(at: inside ? playhead : placed.start + placed.length / 2)
            guard let color = ChromaKey.detect(in: image)
            else { throw MotianError.message("No green or blue screen found around the edges. You can pick the color yourself.") }
            return { $0.update(clip.id) { c in
                if c.chroma == nil { c.chroma = ChromaKey(color: color) } else { c.chroma!.color = color }
            } }
        }
    }

    func chooseLUT(for clip: TimelineClip) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        do {
            let names = try panel.urls.map(LUT.install)
            if let last = names.last { edit { $0.update(clip.id) { $0.look.lut = LUTRef(file: last) } } }
        } catch { message = error.localizedDescription }
    }

    // MARK: Fotogramas clave

    private func placed(_ clip: TimelineClip) -> Placed? { project.layout().first { $0.clip.id == clip.id } }
    func keyTime(_ clip: TimelineClip) -> Ticks { placed(clip)?.keyTime(at: playhead) ?? clip.start }
    func keyIndex(_ clip: TimelineClip) -> Int? { clip.key(at: keyTime(clip), frame: project.frame) }

    func toggleKey(_ clip: TimelineClip) {
        let t = keyTime(clip), frame = project.frame
        edit { $0.update(clip.id) { c in
            if let i = c.key(at: t, frame: frame) { c.removeKey(i) } else { c.addKey(at: t, frame: frame) }
        } }
    }

    func jumpToKey(_ clip: TimelineClip, forward: Bool) {
        guard let p = placed(clip) else { return }
        let times = clip.keys.map { project.snap(p.time(ofKey: $0.t)) }
        if let t = forward ? times.first(where: { $0 > playhead }) : times.last(where: { $0 < playhead }) {
            player.pause()
            seek(t)
        }
    }

    func apply(_ move: Move, to clip: TimelineClip) {
        guard let keys = placed(clip)?.keys(for: move) else { return }
        edit { $0.update(clip.id) { $0.keys = keys } }
    }

    // MARK: Ritmo

    /// Busca los golpes de las canciones nuevas, en segundo plano.
    private func findBeats() {
        guard !findingBeats, let id = project.music.map(\.file.id).first(where: { rhythms[$0] == nil && library.songs[$0] != nil }),
              let song = library.songs[id] else { return }
        findingBeats = true
        Task {
            let found = (try? await Beats.find(song)) ?? Rhythm()
            // Mientras tanto pudo abrirse otro proyecto.
            if library.songs[id] != nil { rhythms[id] = found }
            findingBeats = false
            findBeats()
        }
    }

    func cutToBeat(_ song: MusicClip, pace: BeatPace, zoom: Bool) {
        guard let times = rhythms[song.file.id]?.times(pace) else { return }
        var made = 0
        edit { made = $0.cut(at: song.onTimeline(times), zoom: zoom) }
        message = made == 0 ? "No new cuts fit here. Make sure the song plays under your video." : "Made \(made) cuts on the music. Press ⌘Z to undo."
    }

    func alignCuts(_ song: MusicClip, pace: BeatPace) {
        guard let times = rhythms[song.file.id]?.times(pace) else { return }
        guard project.clips.count > 1 else { return message = "Add at least two clips, or use Cut Video to Music." }
        var moved = 0
        edit { moved = $0.align(to: song.onTimeline(times)) }
        message = moved == 0 ? "Your cuts already match the music." : "Moved \(moved) cuts to the music. Press ⌘Z to undo."
    }

    /// Golpes de todas las canciones en la línea de tiempo: los bordes se pegan a ellos al arrastrar.
    var beatTimes: [Ticks] {
        project.music.flatMap { song in rhythms[song.file.id].map { song.onTimeline($0.beats + $0.moments) } ?? [] }
    }

    // MARK: Música y voz

    /// Si alguna canción debe bajar al hablar, escucha los videos que falten (en segundo plano).
    private func listen() {
        guard !listening, project.music.contains(where: { ($0.duck ?? 0) > 0 }) else { return }
        let todo = Set(project.clips.map(\.mediaID)).filter { library.speech[$0] == nil && library.media[$0] != nil }
        guard !todo.isEmpty else { return }
        listening = true
        Task {
            for id in todo {
                guard let m = library.media[id] else { continue }
                library.speech[id] = (try? await Silence.speech(in: m, from: 0, length: m.duration)) ?? []
            }
            listening = false
            if let item = player.currentItem { try? Render.refresh(item, project: project, library: library) }
            listen()        // por si se agregó otro video mientras tanto
        }
    }

    // MARK: Monitores

    private func watchScope() {
        guard let kind = scope else {
            LookCompositor.monitor = nil
            scopeImage = nil
            return
        }
        LookCompositor.monitor = { [weak self] frame, _ in
            let image = frame.image(kind)
            Task { @MainActor in if self?.scope == kind { self?.scopeImage = image } }
        }
        // En pausa hay que volver a dibujar el cuadro para medirlo.
        if let item = player.currentItem { try? Render.refresh(item, project: project, library: library) }
    }

    // MARK: Galería

    func preview(_ effect: String?, of mediaID: UUID) -> CGImage? { previews["\(mediaID)/\(effect ?? "")"] }

    /// Las miniaturas se generan de una en una para no trabar la reproducción.
    func requestPreview(_ effect: String?, of mediaID: UUID) {
        let key = "\(mediaID)/\(effect ?? "")"
        guard previews[key] == nil, let m = library.media[mediaID] else { return }
        let before = previewQueue
        previewQueue = Task {
            await before?.value
            guard previews[key] == nil, library.media[mediaID] != nil else { return }
            previews[key] = try? await m.preview(effect: effect, at: m.duration / 2)
        }
    }

    // MARK: Reproducción

    func togglePlay() {
        guard player.currentItem != nil, !busy else { return }
        if player.rate != 0 {
            player.pause()
            playing = false
            seek(playhead)
        } else {
            trailer = nil
            if playhead >= project.duration - project.frame { seek(0) }
            player.play()
        }
    }

    func step(_ frames: Int) {
        player.pause()
        seek(playhead + Ticks(frames) * project.frame)
    }

    /// Pone (o quita) la transición con el clip anterior y la muestra en el visor.
    func setTransition(_ kind: TransitionKind?, on clip: TimelineClip) {
        guard !busy else { return }
        edit { $0.update(clip.id) { c in
            c.transition = kind.map { Transition(kind: $0, duration: c.transition?.duration ?? ticksPerSecond / 2) }
        } }
        previewTransition(clip.id)
    }

    /// Reproduce solo la unión: un poco antes, la transición y un poco después.
    func previewTransition(_ id: UUID) {
        guard !busy, let placed = project.layout().first(where: { $0.clip.id == id }), placed.start > 0 else { return }
        message = placed.clip.transition != nil && placed.overlap == 0 ? "These clips are too short for a transition." : nil
        // Sin esto, al empezar en el clip anterior el panel pasaría a ese clip.
        selection = id
        let margin = ticksPerSecond * 4 / 5
        player.pause()
        seek(placed.start - margin)
        trailer = (min(project.snap(placed.start + placed.overlap + margin), project.duration - project.frame), true)
    }

    /// Mientras se arrastra solo se atiende la última posición pedida.
    func seek(_ t: Ticks) {
        guard player.currentItem != nil else { return }
        trailer = nil
        playhead = min(max(0, project.snap(t)), max(0, project.duration - project.frame))
        pendingSeek = playhead
        runSeek()
    }

    private func runSeek() {
        guard !seeking, let target = pendingSeek else { return }
        pendingSeek = nil
        seeking = true
        player.seek(to: CMTime(ticks: target), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                self.seeking = false
                self.runSeek()
                if !self.seeking, !self.busy, self.trailer?.waiting == true {
                    self.trailer?.waiting = false
                    self.player.play()
                }
            }
        }
    }

    // MARK: Biblioteca

    func chooseMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { importMedia(panel.urls) }
    }

    func importMedia(_ urls: [URL], addAt index: Int? = nil, addToTimeline add: Bool = false) {
        guard !busy, !urls.isEmpty else { return }
        loading = true
        message = nil
        Task {
            var ids: [UUID] = [], new: [MediaRef] = [], errors: [String] = []
            for url in urls {
                if let known = (project.media + new).first(where: { $0.path == url.path }) {
                    ids.append(known.id)
                    continue
                }
                do {
                    let m = try await Media(url: url)
                    let ref = m.reference()
                    library.media[ref.id] = m
                    new.append(ref)
                    ids.append(ref.id)
                } catch { errors.append(error.localizedDescription) }
            }
            loading = false
            edit { p in
                p.media += new
                guard add else { return }
                for (n, id) in ids.enumerated() {
                    selection = p.insert(mediaID: id, at: index.map { $0 + n }, sourceFPS: library.media[id]?.fps ?? 30)
                }
            }
            if !errors.isEmpty { message = errors.joined(separator: "\n") }
            makeStrips(new.map(\.id))
        }
    }

    private func makeStrips(_ ids: [UUID]) {
        Task {
            for id in ids where strips[id] == nil {
                guard let m = library.media[id] else { continue }
                let count = min(max(Int(m.duration / ticksPerSecond), 4), 24)
                strips[id] = try? await m.thumbnails(count: count)
            }
        }
    }

    // MARK: Proyectos

    /// Abre un proyecto o importa videos, según lo que reciba.
    func open(_ urls: [URL], at index: Int? = nil) {
        start()     // primero recuperar el trabajo anterior, para no pisarlo
        if loading {        // Finder entrega cada archivo por separado
            pendingOpen += urls
            return
        }
        guard !busy else { return }
        if let file = urls.first(where: { $0.pathExtension.lowercased() == "motian" }) {
            if confirmDiscard() { load(file) }
            return
        }
        let songs = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true }
        addMusic(songs)
        let videos = urls.filter { !songs.contains($0) }
        if loading { pendingOpen += videos } else { importMedia(videos, addAt: index, addToTimeline: true) }
    }

    private func openPending() {
        guard !pendingOpen.isEmpty else { return }
        let urls = pendingOpen
        pendingOpen = []
        Task { open(urls) }
    }

    func newProject() {
        guard !busy, confirmDiscard() else { return }
        replace(with: Project(), library: Library(), file: nil, dirty: false)
    }

    func chooseProject() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.motian]
        if panel.runModal() == .OK, let url = panel.url, confirmDiscard() { load(url) }
    }

    @discardableResult
    func save(as newFile: Bool = false) -> Bool {
        guard !busy else { return false }
        var target = fileURL
        if newFile || target == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.motian]
            panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "My Video") + ".motian"
            guard panel.runModal() == .OK else { return false }
            target = panel.url
        }
        guard let target else { return false }
        do {
            try project.save(to: target)
            fileURL = target
            dirty = false
            writeRecovery()
            message = "Saved: \(target.lastPathComponent)"
            return true
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
            return false
        }
    }

    private func confirmDiscard() -> Bool {
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes to the current project?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    private func load(_ url: URL, recovering saved: Recovery? = nil) {
        recovering = saved != nil
        loading = true
        message = nil
        Task {
            defer {
                self.recovering = false
                loading = false
            }
            do {
                var p = try saved?.project ?? Project.load(url)
                var loaded = Library()
                for i in p.media.indices {
                    if let origin = p.media[i].origin, let source = loaded.media[origin.mediaID] {
                        // Copia en reversa: si falta, se vuelve a generar.
                        var file = URL(fileURLWithPath: p.media[i].path)
                        if !FileManager.default.fileExists(atPath: file.path) {
                            file = Reversed.url(origin, media: source)
                            if !FileManager.default.fileExists(atPath: file.path) {
                                try await Reversed.generate(origin, media: source, to: file) { _ in }
                            }
                        }
                        loaded.media[p.media[i].id] = try await Media(url: file, copyOf: source)
                        p.media[i].path = file.path
                        continue
                    }
                    guard let found = locate(p.media[i], near: url) else {
                        throw MotianError.message("Couldn't open the project: “\(p.media[i].name)” is missing")
                    }
                    let m = try await Media(url: found)
                    guard p.clips.allSatisfy({
                        $0.mediaID != p.media[i].id || $0.start + $0.duration <= m.duration
                    }) else { throw MotianError.message("“\(found.lastPathComponent)” is shorter than the original video") }
                    loaded.media[p.media[i].id] = m
                    p.media[i].path = found.path
                    p.media[i].bookmark = try? found.bookmarkData()
                    p.media[i].duration = m.duration
                }
                for i in p.music.indices {
                    let ref = p.music[i].file
                    if let known = loaded.songs[ref.id] {       // la misma canción usada dos veces
                        p.music[i].file.path = known.url.path
                        continue
                    }
                    guard let found = locate(ref, near: url, type: .audio) else {
                        throw MotianError.message("Couldn't open the project: the song “\(ref.name)” is missing")
                    }
                    let song = try await Song(url: found)
                    guard p.music.allSatisfy({ $0.file.id != ref.id || $0.start < song.duration }) else {
                        throw MotianError.message("“\(found.lastPathComponent)” is shorter than the original song")
                    }
                    loaded.songs[ref.id] = song
                    p.music[i].file.path = found.path
                    p.music[i].file.bookmark = try? found.bookmarkData()
                }
                for ref in Set(p.clips.compactMap(\.smooth)) {
                    // Si se borró de la caché, el clip se ve sin suavizar y se puede regenerar.
                    guard let m = loaded.media[ref.mediaID] else { continue }
                    let file = SmoothVideo.cacheURL(ref, media: m)
                    if FileManager.default.fileExists(atPath: file.path) { loaded.smooth[ref] = try? await SmoothVideo(url: file) }
                }
                // Se guardan en la caché; si se borraron, se rehacen.
                for ref in Set(p.clips.compactMap(\.steady)) {
                    if let m = loaded.media[ref.mediaID] { loaded.steady[ref] = try? await SteadyPath.analyze(ref, media: m) { _ in } }
                }
                for ref in Set(p.clips.compactMap(\.voiceOnly)) {
                    if let m = loaded.media[ref.mediaID] { loaded.voices[ref] = try? await VoiceIsolation.make(ref, media: m) { _ in } }
                }
                let lost = Set(p.clips.compactMap(\.look.lut?.file)).filter { !LUT.exists($0) }
                if !lost.isEmpty { message = "Missing LUT: \(lost.sorted().joined(separator: ", ")). Import it again to see its colors." }
                replace(with: p, library: loaded, file: saved == nil ? url : saved?.file,
                        dirty: saved?.dirty ?? false)
            } catch {
                message = error.localizedDescription
                if saved != nil {      // conservar el respaldo: el próximo cambio lo sobrescribiría
                    let kept = url.deletingLastPathComponent().appendingPathComponent(
                        "Recovered \(Int(Date().timeIntervalSince1970)).motian")
                    try? saved?.project.save(to: kept)
                    message! += "\nYour work was saved at \(kept.path)"
                }
            }
        }
    }

    private func locate(_ ref: MediaRef, near project: URL, type: UTType = .movie) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: ref.path) { return URL(fileURLWithPath: ref.path) }
        var stale = false
        if let data = ref.bookmark,
           let url = try? URL(resolvingBookmarkData: data, options: .withoutUI, bookmarkDataIsStale: &stale),
           fm.fileExists(atPath: url.path) { return url }
        let sibling = project.deletingLastPathComponent()
            .appendingPathComponent(URL(fileURLWithPath: ref.path).lastPathComponent)
        if fm.fileExists(atPath: sibling.path) { return sibling }
        let panel = NSOpenPanel()
        panel.message = "Can't find “\(URL(fileURLWithPath: ref.path).lastPathComponent)”. Choose where it is."
        panel.allowedContentTypes = [type]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func replace(with p: Project, library l: Library, file: URL?, dirty d: Bool) {
        smoothTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        undoStack = []; redoStack = []; lastKey = nil
        selection = nil
        playhead = 0
        strips = [:]
        project = Project()
        library = l
        previews = [:]
        analyses = [:]
        rhythms = [:]
        fileURL = file
        apply(p)
        dirty = d
        recovering = false
        writeRecovery()
        makeStrips(p.media.map(\.id))
    }

    // MARK: Autoguardado

    /// Copia de seguridad del trabajo actual; el archivo del usuario solo cambia con Guardar.
    private struct Recovery: Codable {
        var project: Project
        var file: URL?
        var dirty: Bool
    }

    nonisolated static let defaultRecoveryURL: URL = {
        // Para probar sin tocar el trabajo real.
        if let path = ProcessInfo.processInfo.environment["MOTIAN_AUTOSAVE"] { return URL(fileURLWithPath: path) }
        let dir = URL.applicationSupportDirectory.appendingPathComponent("Motian")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("autoguardado.json")
    }()

    private func touch() {
        dirty = true
        recoveryTask?.cancel()
        recoveryTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { writeRecovery() }
        }
    }

    private func writeRecovery() {
        guard started, !recovering else { return }
        do {
            let data = try JSONEncoder().encode(Recovery(project: project, file: fileURL, dirty: dirty))
            try data.write(to: recoveryURL, options: .atomic)
        } catch { message = "Autosave failed: \(error.localizedDescription)" }
    }

    func start() {
        guard !started else { return }
        started = true
        guard !busy, project.media.isEmpty, let data = try? Data(contentsOf: recoveryURL),
              let saved = try? JSONDecoder().decode(Recovery.self, from: data), !saved.project.media.isEmpty
        else { return }
        load(recoveryURL, recovering: saved)
    }

    // MARK: Exportación

    func export() {
        guard !busy, !project.clips.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "My Video") + ".mov"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        player.pause()
        progress = 0
        message = nil
        exportTask = Task {
            do {
                try await Render(project: project, library: library).export(to: url, format: format) { value in
                    Task { @MainActor in if self.progress != nil { self.progress = value } }
                }
                message = "Exported: \(url.lastPathComponent)"
            } catch {
                message = Task.isCancelled ? "Export canceled" : error.localizedDescription
            }
            progress = nil
        }
    }

    func cancelExport() { exportTask?.cancel() }
}
