import Foundation
import Testing
@testable import MotianCore

@Suite struct SmartTests {
    /// Golpes secos a `bpm`, con ruido leve de fondo.
    func drums(bpm: Double, seconds: Int) -> [Float] {
        var seed: UInt32 = 7
        func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 16) / 32768 - 1 }
        return (0..<(Beats.rate * seconds)).map { i in
            let b = (Double(i) / Double(Beats.rate)).truncatingRemainder(dividingBy: 60 / bpm)
            return noise() * 0.004 + Float(sin(2 * .pi * 70 * b) * exp(-b * 14)) * 0.6 + noise() * Float(exp(-b * 70)) * 0.3
        }
    }

    @Test(arguments: [84.0, 100, 128, 150]) func beatsLandOnTheDrums(bpm: Double) {
        let beats = Beats.detect(drums(bpm: bpm, seconds: 15)).map { Double($0) / Double(ticksPerSecond) }
        #expect(abs(Double(beats.count) - 15 * bpm / 60) <= 3)
        let errors = beats.map { t in let r = (t * bpm / 60); return abs(r - r.rounded()) * 60 / bpm }.sorted()
        #expect(errors[errors.count * 9 / 10] < 0.05)       // el 90 % a menos de 50 ms
    }

    @Test func noBeatsInSilenceOrSteadyTone() {
        #expect(Beats.detect([Float](repeating: 0, count: Beats.rate * 10)).isEmpty)
        #expect(Beats.detect((0..<(Beats.rate * 10)).map { 0.3 * sin(Float($0) * 0.2) }).isEmpty)
    }

    @Test func silencesAreFound() {
        let rate = 8000
        let audio = (0..<(rate * 6)).map { i -> Float in
            let t = Double(i) / Double(rate)
            return (t < 2 || t > 4 ? 0.3 : 0.001) * sin(Float(i) * 0.5)
        }
        let r = Silence.loud(audio, rate: rate)
        #expect(r.count == 2)
        #expect(abs(r[0].upperBound - 132_000) < 9_000 && abs(r[1].lowerBound - 232_000) < 9_000)
        #expect(Silence.loud([Float](repeating: 0.2, count: rate * 5), rate: rate).isEmpty)
    }

    func library(_ seconds: [Ticks]) -> ([MediaRef], [UUID: (fps: Float, landscape: Bool)], [UUID: Analysis]) {
        let refs = seconds.enumerated().map { MediaRef(path: "/\($0).mov", duration: $1 * ticksPerSecond) }
        var analysis: [UUID: Analysis] = [:]
        for ref in refs {
            analysis[ref.id] = Analysis(samples: stride(from: Ticks(15_000), to: ref.duration, by: 30_000).map { t in
                var s = Analysis.Sample(time: t)
                s.sharpness = Float((t / 30_000 * 7) % 10) / 10 + 0.1
                return s
            })
        }
        return (refs, Dictionary(uniqueKeysWithValues: refs.map { ($0.id, (60, true)) }), analysis)
    }

    @Test(arguments: MovieStyle.all.map(\.id)) func moviesCutOnTheBeat(id: String) throws {
        let style = MovieStyle.find(id)!, (refs, facts, analysis) = library([25, 12, 40])
        let beats = (1...70).map { Ticks($0) * 30_000 + 10_000 }
        let song = MediaRef(path: "/s.mp3", duration: 40 * ticksPerSecond)
        let p = try AutoMovie(style: style, length: 20 * ticksPerSecond, aspect: .vertical, title: "Hi", song: song, beats: beats)
            .build(media: refs, facts: facts, analysis: analysis)
        #expect(p.fps == 30)
        #expect(abs(p.duration - 20 * ticksPerSecond) <= 3 * ticksPerSecond, "\(Double(p.duration) / 60_000)")
        #expect(Set(p.clips.map(\.mediaID)).count == 3)
        let layout = p.layout()
        for l in layout.dropFirst() {      // la mitad de cada transición cae en un pulso
            let cut = l.start + l.overlap / 2
            #expect(beats.contains { abs($0 - cut) <= p.frame }, "corte en \(cut)")
        }
        for c in p.clips {
            let ref = refs.first { $0.id == c.mediaID }!
            #expect(c.start >= 0 && c.start + c.duration <= ref.duration)
            let known = c.look.effects.allSatisfy { Effect.find($0.id) != nil }
            #expect(known && c.fill)
        }
        // Ningún momento se repite y se respeta el orden original.
        for (a, b) in zip(p.clips, p.clips.dropFirst()) where a.mediaID == b.mediaID { #expect(a.start + a.duration <= b.start) }
        #expect(p.music[0].duration == p.duration && p.titles[0].text == "Hi")
        let copy = try JSONDecoder().decode(Project.self, from: try JSONEncoder().encode(p))
        #expect(copy == p)
    }

    @Test func shortMaterialStillMakesAMovie() throws {
        let (refs, facts, analysis) = library([2])
        for style in MovieStyle.all {
            let p = try AutoMovie(style: style, length: 30 * ticksPerSecond, aspect: .auto, title: "")
                .build(media: refs, facts: facts, analysis: analysis)
            #expect(!p.clips.isEmpty && p.duration <= 4 * ticksPerSecond && p.titles.isEmpty)
        }
    }

    @Test func enhancementIsGentle() {
        func one(_ change: (inout Analysis.Sample) -> Void) -> Analysis {
            var s = Analysis.Sample(time: 0)
            change(&s)
            return Analysis(samples: [s])
        }
        let dark = one { $0.middle = 0.15; $0.bright = 0.5 }.enhancement(from: 0, length: 1)
        #expect(dark.exposure > 0.5 && dark.exposure <= 1.2 && dark.contrast > 0)
        let light = one { $0.middle = 0.8; $0.dark = 0.4 }.enhancement(from: 0, length: 1)
        #expect(light.exposure < -0.3)
        let warm = one { $0.red = 0.6; $0.blue = 0.3 }.enhancement(from: 0, length: 1)
        #expect(warm.temperature < 0 && warm.temperature >= -0.18)
        let fine = one { $0.middle = 0.43; $0.dark = 0.1; $0.bright = 0.88 }.enhancement(from: 0, length: 1)
        #expect(fine.exposure == 0 && fine.contrast == 0 && fine.temperature == 0)
    }

    @Test func focusMovesSmoothlyTowardSubject() {
        let samples = (0..<20).map { i -> Analysis.Sample in
            var s = Analysis.Sample(time: Ticks(i) * 30_000)
            if i != 5 { s.subject = CGRect(x: i < 10 ? 0.1 : 0.7, y: 0.4, width: 0.2, height: 0.2) }
            return s
        }
        let path = Analysis(samples: samples).focusPath()
        #expect(path.count == 20 && path[0].x < 0.25 && path[19].x > 0.75)
        for (a, b) in zip(path, path.dropFirst()) { #expect(abs(a.x - b.x) < 0.25) }
        #expect(FocusPoint.at(-5, in: path).x == path[0].x && FocusPoint.at(9_999_999, in: path).x == path[19].x)
    }

    @Test func captionsBreakAtPausesAndSentences() {
        var p = Project()
        p.media = [MediaRef(path: "/a.mov", duration: 1_200_000)]
        p.insert(mediaID: p.media[0].id, sourceFPS: 30)
        let words = ["Hello", "there.", "How", "are", "you"].enumerated().map { i, t in
            Captions.Word(text: t, start: Ticks(i) * 20_000 + (i > 3 ? 120_000 : 0), end: Ticks(i) * 20_000 + 18_000 + (i > 3 ? 120_000 : 0))
        }
        let t = Captions.titles(words, project: p, vertical: true)
        #expect(t.map(\.text) == ["Hello there.", "How are", "you"])
        for (a, b) in zip(t, t.dropFirst()) { #expect(a.at + a.duration <= b.at) }
        #expect(t.filter(\.isCaption).count == 3)
    }

    @Test func keepSplitsAndStylePreservesWork() {
        var p = Project()
        p.media = [MediaRef(path: "/a.mov", duration: 600_000)]
        let id = p.insert(mediaID: p.media[0].id, sourceFPS: 30)!
        p.update(id) { $0.look.exposure = 0.4; $0.volume = 0.6 }
        p.keep([0..<100_000, 200_000..<201_000, 300_000..<900_000], of: id)
        #expect(p.clips.map(\.start) == [0, 300_000] && p.clips.map(\.duration) == [100_000, 300_000])
        p.titles = [Title(at: 0)]
        p.apply(MovieStyle.find("wedding")!)
        #expect(p.clips.allSatisfy { $0.look.exposure == 0.4 && $0.volume == 0.6 && $0.look.has("romantic") })
        #expect(p.clips[0].transition == nil && p.clips[1].transition?.kind == .dissolve && p.titles[0].style == .elegant)
    }

    @Test func opensVersionTwoTitles() throws {
        let json = #"{"id":"\#(UUID())","text":"Hola","at":0,"duration":60000,"style":"neon","animation":"pop","color":{"r":1,"g":0,"b":0},"size":1,"x":0.5,"y":0.5}"#
        let t = try JSONDecoder().decode(Title.self, from: Data(json.utf8))
        #expect(t.style == .neon && !t.isCaption)
    }
}
