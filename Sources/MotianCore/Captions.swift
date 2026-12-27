import AVFoundation
import Speech

/// Subtítulos a partir de la voz. El reconocimiento ocurre en el Mac.
public enum Captions {
    public struct Word: Equatable, Sendable {
        public var text: String
        public var start: Ticks, end: Ticks
        public init(text: String, start: Ticks, end: Ticks) { self.text = text; self.start = start; self.end = end }
    }

    public static func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted {
            (Locale(identifier: "en").localizedString(forIdentifier: $0.identifier) ?? "") <
                (Locale(identifier: "en").localizedString(forIdentifier: $1.identifier) ?? "")
        }
    }

    /// La primera vez con un idioma, macOS descarga su modelo.
    public static func transcribe(_ project: Project, library: Library, language: Locale) async throws -> [Word] {
        var spoken = project
        spoken.music = []       // la letra de la canción no debe salir como subtítulo
        for clip in spoken.clips { spoken.update(clip.id) { $0.volume = $0.volume == 0 ? 0 : 1 } }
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
    public static func titles(_ words: [Word], project: Project, vertical: Bool) -> [Title] {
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
            return t
        }
    }
}
