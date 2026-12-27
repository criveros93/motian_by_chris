import AVFoundation
import Speech

/// Subtítulos a partir de la voz. El reconocimiento ocurre en el Mac.
public enum Captions {
    public struct Word: Equatable, Sendable {
        public var text: String
        public var start: Ticks, end: Ticks
        public init(text: String, start: Ticks, end: Ticks) { self.text = text; self.start = start; self.end = end }
    }

    /// De dónde salen las palabras.
    public enum Source: String, CaseIterable, Identifiable, Sendable {
        case speech, lyrics
        public var id: String { rawValue }
        public var name: String { self == .speech ? "People talking in my clips" : "Lyrics of my music" }
    }

    public static func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted {
            (Locale(identifier: "en").localizedString(forIdentifier: $0.identifier) ?? "") <
                (Locale(identifier: "en").localizedString(forIdentifier: $1.identifier) ?? "")
        }
    }

    /// La primera vez con un idioma, macOS descarga su modelo.
    public static func transcribe(_ project: Project, library: Library, language: Locale, source: Source = .speech) async throws -> [Word] {
        var spoken = project, library = library, extra: [URL] = []
        defer { for file in extra { try? FileManager.default.removeItem(at: file) } }
        if source == .lyrics {
            // Los instrumentos confunden al reconocedor: se escucha solo la voz de cada canción.
            var sung: [MusicClip] = []
            for var clip in project.music where clip.isSong && clip.at < project.duration {
                guard let song = library.songs[clip.file.id] else { continue }
                clip.duration = min(clip.duration, project.duration - clip.at)
                let voice = try await VoiceIsolation.vocals(song, from: clip.start, length: clip.duration)
                extra.append(voice.url)
                clip.file = voice.reference()
                library.songs[clip.file.id] = voice
                (clip.start, clip.duration, clip.role) = (0, min(clip.duration, voice.duration), .voice)
                (clip.fadeIn, clip.fadeOut, clip.duck) = (0, 0, nil)
                sung.append(clip)
            }
            guard !sung.isEmpty else { throw MotianError.message("There's no music under your video") }
            spoken.music = sung
            for clip in spoken.allClips { spoken.update(clip.id) { $0.volume = 0 } }
        }
        spoken.music.removeAll { $0.role != .voice }       // la letra de la canción solo sale si se pide
        for i in spoken.music.indices { spoken.music[i].volume = 1 }
        for clip in spoken.allClips { spoken.update(clip.id) { $0.volume = $0.volume == 0 ? 0 : 1 } }
        let render = try Render(project: spoken, library: library)
        guard try await !render.composition.loadTracks(withMediaType: .audio).isEmpty
        else { throw MotianError.message("Your clips have no audio") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("motian-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let session = AVAssetExportSession(asset: render.composition, presetName: AVAssetExportPresetAppleM4A)
        else { throw MotianError.message("Couldn't read the audio") }
        session.audioMix = render.audio
        session.audioTimePitchAlgorithm = .spectral
        try await session.export(to: file, as: .m4a)

        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language)
        else { throw MotianError.message("This language isn't supported for captions") }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let results = Task {
            var words: [Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    // Tras una pausa, la primera palabra llega con el silencio incluido: se recorta a lo que dura decirla.
                    let end = range.end.ticks, longest = ticksPerSecond * Ticks(4 + text.count) / 10
                    words.append(Word(text: text, start: max(range.start.ticks, end - longest), end: end))
                }
            }
            return words
        }
        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: try AVAudioFile(forReading: file)) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else { await analyzer.cancelAndFinishNow() }
            } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
        } catch {
            results.cancel()
            throw error
        }
        return try await results.value
    }

    /// Agrupa palabras en frases cortas, que se lean cómodamente.
    public static func titles(_ words: [Word], project: Project, vertical: Bool, style: CaptionStyle = .classic) -> [Title] {
        let limit = vertical ? 26 : 42
        var groups: [[Word]] = []
        for word in words {
            if let last = groups.last, let end = last.last, let first = last.first {
                let size = last.map(\.text.count).reduce(0, +) + last.count + word.text.count
                let stop = end.text.last.map { ".?!…".contains($0) } ?? false
                if size <= limit, !stop, word.start - end.end < ticksPerSecond * 7 / 10, word.end - first.start < 4 * ticksPerSecond {
                    groups[groups.count - 1].append(word)
                    continue
                }
            }
            groups.append([word])
        }
        let total = project.duration
        return groups.enumerated().compactMap { i, g in
            var t = Title(at: project.snap(g[0].start))
            // Un respiro al final, sin pisar la siguiente frase.
            let next = i + 1 < groups.count ? project.snap(groups[i + 1][0].start) : total
            let end = min(max(g.last!.end + ticksPerSecond * 3 / 10, t.at + ticksPerSecond * 6 / 10), next, total)
            t.duration = project.snap(end - t.at)
            guard t.duration >= project.frame else { return nil }
            t.text = g.map(\.text).joined(separator: " ")
            t.style = .subtitle
            t.animation = .none
            t.y = vertical ? 0.78 : 0.88
            t.isCaption = true
            // Una entrada del reconocedor puede traer varias palabras.
            t.words = g.flatMap { w in Title.wordRanges(w.text).indices.map { _ in max(0, w.start - t.at) } }
            style.apply(to: &t)
            return t
        }
    }
}

/// Aspecto de los subtítulos, listo para elegir con un clic.
public enum CaptionStyle: String, CaseIterable, Identifiable, Sendable {
    case classic, highlight, box, karaoke, oneWord, neon, bold, soft
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .classic: "Classic"
        case .highlight: "Highlight"
        case .box: "Word Box"
        case .karaoke: "Karaoke"
        case .oneWord: "One Word"
        case .neon: "Neon"
        case .bold: "Bold"
        case .soft: "Soft"
        }
    }
    public var recipe: (style: TitleStyle, size: Double, color: RGB, accent: RGB, effect: WordEffect) {
        let white = RGB(1, 1, 1), yellow = RGB(1, 0.85, 0.1), teal = RGB(0.15, 0.85, 0.78)
        switch self {
        case .classic: return (.subtitle, 1, white, yellow, .none)
        case .highlight: return (.impact, 0.55, white, yellow, .color)
        case .box: return (.clean, 0.75, white, teal, .box)
        case .karaoke: return (.clean, 0.75, white, yellow, .fill)
        case .oneWord: return (.impact, 1.1, white, yellow, .single)
        case .neon: return (.neon, 0.62, RGB(0.15, 0.95, 0.85), RGB(1, 0.35, 0.8), .color)
        case .bold: return (.impact, 0.6, yellow, white, .none)
        case .soft: return (.elegant, 0.85, white, RGB(1, 0.72, 0.55), .fill)
        }
    }
    public func apply(to t: inout Title) {
        let r = recipe
        (t.style, t.size, t.color, t.accent, t.effect) = (r.style, r.size, r.color, r.accent, r.effect)
    }
    public func matches(_ t: Title) -> Bool {
        let r = recipe
        return t.style == r.style && t.size == r.size && t.color == r.color && t.accent == r.accent && t.effect == r.effect
    }
}

extension Project {
    public mutating func applyCaptionStyle(_ style: CaptionStyle) {
        for i in titles.indices where titles[i].isCaption { style.apply(to: &titles[i]) }
    }
    /// Copia el aspecto (y la altura) de un subtítulo a los demás.
    public mutating func matchCaptions(to t: Title) {
        for i in titles.indices where titles[i].isCaption {
            (titles[i].style, titles[i].size, titles[i].color, titles[i].accent, titles[i].effect) = (t.style, t.size, t.color, t.accent, t.effect)
            (titles[i].x, titles[i].y, titles[i].animation) = (t.x, t.y, t.animation)
        }
    }
}
