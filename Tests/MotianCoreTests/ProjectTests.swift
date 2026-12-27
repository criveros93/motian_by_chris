import Foundation
import Testing
@testable import MotianCore

@Suite struct ProjectTests {
    /// Dos clips de 10 s y 4 s a 60 fps.
    func sample() -> Project {
        var p = Project()
        p.media = [MediaRef(path: "/a.mov", duration: 600_500), MediaRef(path: "/b.mov", duration: 240_000)]
        p.insert(mediaID: p.media[0].id, sourceFPS: 59.97)
        p.insert(mediaID: p.media[1].id, sourceFPS: 24)
        return p
    }

    @Test func insertUsesFirstClipRateAndWholeFrames() {
        let p = sample()
        #expect(p.fps == 60)
        #expect(p.clips.map(\.duration) == [600_000, 240_000])
    }

    @Test func splitKeepsEveryFrame() {
        var p = sample()
        let right = p.split(at: 180_100)
        #expect(p.clips.count == 3 && p.clips[1].id == right)
        #expect(p.clips[0].duration == 180_000 && p.clips[1].start == 180_000)
        #expect(p.duration == 840_000)
    }

    @Test func splitAtEdgesDoesNothing() {
        var p = sample()
        for t: Ticks in [0, 600_000, 840_000, 900_000] { #expect(p.split(at: t) == nil) }
        #expect(p == p && p.clips.count == 2)
    }

    @Test func trimStaysInsideSource() {
        var p = sample()
        let id = p.clips[0].id
        p.trim(id, startBy: -50_000, endBy: 999_999)
        #expect(p.clips[0].start == 0 && p.clips[0].duration == 600_000)
        p.trim(id, startBy: 60_000, endBy: -60_000)
        #expect(p.clips[0].start == 60_000 && p.clips[0].duration == 480_000)
        p.trim(id, startBy: 9_999_999)
        #expect(p.clips[0].duration == p.frame)
        p.trim(id, endBy: -9_999_999)
        #expect(p.clips[0].duration == p.frame)
    }

    @Test func moveDeleteDuplicate() {
        var p = sample()
        let (a, b) = (p.clips[0].id, p.clips[1].id)
        p.move(a, to: 1)
        #expect(p.clips.map(\.id) == [b, a])
        #expect(p.startOf(a) == 240_000)
        let copy = p.duplicate(b)
        #expect(p.clips.map(\.id) == [b, copy, a])
        p.delete(b)
        #expect(p.clips.map(\.id) == [copy, a])
        p.removeMedia(p.media[1].id)
        #expect(p.clips.map(\.id) == [a] && p.media.count == 1)
    }

    @Test func saveAndLoad() throws {
        var p = sample()
        p.canvas = .square
        p.update(p.clips[0].id) { $0.look.toggle("vhs"); $0.look.exposure = 0.7; $0.fill = true; $0.speed = 0.5 }
        p.applyTransitionToAll(Transition(kind: .whip))
        p.titles = [Title(at: 0)]
        p.music = [MusicClip(file: MediaRef(path: "/c.mp3", duration: 90_000), at: 1000)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).motian")
        defer { try? FileManager.default.removeItem(at: url) }
        try p.save(to: url)
        #expect(try Project.load(url) == p)
        try Data("{}".utf8).write(to: url)
        #expect(throws: MotianError.self) { try Project.load(url) }
        try Data(#"{"version": 99}"#.utf8).write(to: url)
        #expect(throws: MotianError.self) { try Project.load(url) }
    }

    @Test func lookChangesKeepCuts() {
        let p = sample()
        var q = p
        q.update(q.clips[0].id) { $0.look.contrast = 0.5 }
        #expect(q.sameCuts(as: p))
        q.split(at: 60_000)
        #expect(!q.sameCuts(as: p))
    }

    @Test func opensVersionOneProjects() throws {
        let id = UUID(), json = """
        {"version":1,"fps":60,"canvas":"auto","media":[{"id":"\(id)","path":"/a.mov","duration":600000}],
         "clips":[{"id":"\(UUID())","mediaID":"\(id)","start":1000,"duration":60000,"fill":true,
         "look":{"effect":"film35","intensity":0.4,"exposure":0.5,"temperature":0,"brightness":0,"contrast":0,"saturation":0}}]}
        """
        let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(p.version == Project.currentVersion && p.clips[0].speed == 1 && p.clips[0].fill)
        #expect(p.clips[0].look.effects == [.init(id: "film35", intensity: 0.4)])
        #expect(p.clips[0].look.exposure == 0.5)
    }

    @Test func effectIDsAreUniqueAndCombine() {
        #expect(Set(Effect.all.map(\.id)).count == Effect.all.count)
        #expect(Effect.all.count + TransitionKind.allCases.count == 62)
        var look = Look()
        for id in ["noir", "bloom", "zoomIn", "vhs"] { look.toggle(id) }
        #expect(Set(look.effects.map(\.id)) == ["vhs", "bloom", "zoomIn"])
        look.toggle("vhs")
        #expect(!look.has("vhs"))
    }

    @Test func transitionsOverlapWithinLimits() {
        var p = sample()
        p.duplicate(p.clips[1].id)      // 10 s, 4 s, 4 s
        p.applyTransitionToAll(Transition(kind: .zoom, duration: 60_000))
        #expect(p.layout().map(\.start) == [0, 540_000, 720_000])
        #expect(p.duration == 960_000)
        p.applyTransitionToAll(Transition(kind: .zoom, duration: 9_999_000))
        let l = p.layout()
        for i in 1..<l.count { #expect(l[i].start >= l[i - 1].start + l[i - 1].overlap + p.frame) }
        #expect(l.allSatisfy { $0.overlap < $0.length })
    }

    @Test func noSplitInsideTransition() {
        var p = sample()
        p.applyTransitionToAll(Transition(kind: .zoom, duration: 60_000))
        let before = p.duration
        #expect(p.split(at: 560_000) == nil)
        #expect(p.split(at: 540_000) == nil)
        #expect(p.split(at: 300_000) != nil && p.split(at: 650_000) != nil)
        #expect(p.duration == before)
    }

    @Test(arguments: [0.1, 0.25, 0.333, 0.75, 1.5, 4]) func speedKeepsSourceAndSplitsExactly(speed: Double) {
        var p = sample()
        let id = p.clips[0].id
        p.update(id) { $0.speed = speed }
        #expect(abs(Double(p.length(p.clips[0])) - 600_000 / speed) <= Double(p.frame))
        let total = p.duration
        p.split(at: p.snap(p.length(p.clips[0]) / 3))
        #expect(p.clips.count == 3 && p.duration == total)
        #expect(p.clips[0].duration + p.clips[1].duration == 600_000)
        p.trim(id, startBy: -99_999_999, endBy: 99_999_999)
        #expect(p.clips[0].start == 0 && p.clips[0].duration <= 600_000)
        p.update(id) { $0.speed = 1 }
        #expect(p.length(p.clips[0]) == 600_000)
    }

    @Test func musicStaysInsideTheSong() {
        var p = sample()
        p.music = [MusicClip(file: MediaRef(path: "/c.mp3", duration: 120_000), at: 0)]
        let id = p.music[0].id
        p.updateMusic(id) { $0.at = -50; $0.start = 60_000; $0.duration = 999_999 }
        #expect(p.music[0].at == 0 && p.music[0].duration == 60_000)
        p.updateMusic(id) { $0.start = 999_999 }
        #expect(p.music[0].duration == p.frame && p.music[0].start < 120_000)
    }
}
