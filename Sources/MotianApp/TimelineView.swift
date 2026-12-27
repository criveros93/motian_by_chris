import MotianCore
import SwiftUI

struct TimelineView: View {
    @Bindable var editor: Editor
    @State private var zoom: CGFloat = 40          // puntos por segundo
    @State private var draft: Project?             // resultado provisional mientras se arrastra un borde
    @State private var drag: (id: UUID, x: CGFloat)?

    private let clipHeight: CGFloat = 70
    private let rulerHeight: CGFloat = 22
    private let titleHeight: CGFloat = 24
    private let musicHeight: CGFloat = 36

    private var shown: Project { draft ?? editor.project }
    private func x(_ t: Ticks) -> CGFloat { CGFloat(t) / CGFloat(ticksPerSecond) * zoom }
    private func ticks(_ x: CGFloat) -> Ticks { Ticks(x / zoom * CGFloat(ticksPerSecond)) }

    var body: some View {
        GeometryReader { geo in
            let project = shown, layout = project.layout(), total = layout.last?.end ?? 0
            let end = max(total, project.titles.map { $0.at + $0.duration }.max() ?? 0,
                          project.music.map { $0.at + $0.duration }.max() ?? 0)
            let width = max(x(end) + 200, geo.size.width - 24)
            VStack(spacing: 0) {
                toolbar(width: geo.size.width)
                Divider()
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 5) {
                            ruler(width: width)
                            lane(width: width, height: titleHeight) {
                                ForEach(project.titles) { title in titleView(title) }
                            }
                            ZStack(alignment: .topLeading) {
                                clips(layout)
                                ForEach(layout.dropFirst(), id: \.clip.id) { marker($0) }
                            }
                            .frame(height: clipHeight, alignment: .topLeading)
                            lane(width: width, height: musicHeight) {
                                ForEach(project.music) { song in musicView(song, total: total) }
                            }
                        }
                        if !layout.isEmpty { playhead }
                    }
                    .padding(.horizontal, 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .contentShape(Rectangle())
                    .dropDestination(for: URL.self) { urls, point in
                        guard !editor.busy else { return false }
                        let index = dropIndex(point.x - 12)
                        if let url = urls.first, url.scheme == "motian-media" {
                            guard let id = UUID(uuidString: url.host() ?? "") else { return false }
                            editor.addToTimeline(id, at: index)
                        } else { editor.open(urls.filter(\.isFileURL), at: index) }
                        return true
                    }
                }
                .overlay {
                    if layout.isEmpty {
                        Text("Drag your videos here to join them").foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .background(Color.black.opacity(0.25))
    }

    private func toolbar(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            Group {
                Button { editor.split() } label: { Label("Split", systemImage: "scissors") }
                    .help("Split at Playhead (⌘B)")
                Button { editor.duplicateSelection() } label: { Image(systemName: "plus.square.on.square") }
                    .disabled(editor.selection == nil).help("Duplicate (⌘D)").accessibilityLabel("Duplicate")
                Button { editor.deleteSelection() } label: { Image(systemName: "trash") }
                    .disabled(editor.selection == nil).help("Delete (⌫)").accessibilityLabel("Delete")
                Button { editor.freezeFrame() } label: { Image(systemName: "snowflake") }
                    .help("Freeze Frame at Playhead (⌥⌘F)").accessibilityLabel("Freeze Frame")
                Divider().frame(height: 18)
                Button { editor.addTitle() } label: { Label("Text", systemImage: "textformat") }
                    .help("Add Text at Playhead (⌘T)")
            }
            .disabled(editor.project.clips.isEmpty)
            Button { editor.chooseMusic() } label: { Label("Music", systemImage: "music.note") }
                .help("Add Music (⇧⌘M)")
            Spacer()
            Group {
                Button { editor.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .accessibilityLabel("Previous Frame")
                Button { editor.togglePlay() } label: {
                    Image(systemName: editor.playing ? "pause.fill" : "play.fill").frame(width: 18)
                }
                .accessibilityLabel(editor.playing ? "Pause" : "Play")
                Button { editor.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .accessibilityLabel("Next Frame")
                Text("\(timecode(editor.playhead)) / \(timecode(editor.project.duration))")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                Spacer()
                Button("Fit") {
                    let s = CGFloat(editor.project.duration) / CGFloat(ticksPerSecond)
                    if s > 0 { zoom = min(max((width - 60) / s, 2), 240) }
                }
                .help("Show Entire Project")
                Slider(value: Binding(get: { log2(zoom) }, set: { zoom = exp2($0) }), in: 1...log2(240))
                    .frame(width: 110).accessibilityLabel("Zoom")
            }
            .disabled(editor.project.clips.isEmpty)
        }
        .disabled(editor.busy)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func timecode(_ t: Ticks) -> String {
        let s = t / ticksPerSecond, f = t % ticksPerSecond / editor.project.frame
        return String(format: "%02d:%02d:%02d", s / 60, s % 60, f)
    }

    private func ruler(width: CGFloat) -> some View {
        let step = [1, 2, 5, 10, 30, 60, 120, 300].first { CGFloat($0) * zoom >= 60 } ?? 600
        let cell = CGFloat(step) * zoom
        return LazyHStack(spacing: 0) {
            ForEach(0..<Int(ceil(width / cell)), id: \.self) { i in
                HStack(spacing: 4) {
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 1)
                    Text(String(format: "%d:%02d", i * step / 60, i * step % 60))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize()
                }
                .frame(width: cell, alignment: .leading)
            }
        }
        .frame(width: width, height: rulerHeight, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged {
            editor.player.pause()
            editor.seek(ticks($0.location.x))
        })
    }

    private var playhead: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10))
            Rectangle().frame(width: 2)
        }
        .foregroundStyle(.white)
        .frame(width: 12, height: rulerHeight + titleHeight + clipHeight + musicHeight + 15)
        .offset(x: x(editor.playhead) - 6)
        .allowsHitTesting(false)
    }

    // MARK: Clips

    private func clips(_ layout: [Placed]) -> some View {
        HStack(spacing: 0) {
            ForEach(layout, id: \.clip.id) { placed in
                let dragged = drag?.id == placed.clip.id
                clipView(placed)
                    .padding(.leading, -x(placed.overlap))
                    .offset(x: dragged ? drag!.x : 0)
                    .opacity(dragged ? 0.75 : 1)
                    .zIndex(dragged ? 1 : 0)
            }
        }
        .frame(height: clipHeight)
    }

    /// Botón en cada unión: muestra la transición o invita a poner una.
    private func marker(_ placed: Placed) -> some View {
        let width = max(x(placed.overlap), 20)
        let kind = placed.overlap > 0 ? placed.clip.transition?.kind : nil
        return Button {
            editor.selection = placed.clip.id
            editor.tab = .transition
            editor.player.pause()
            editor.seek(placed.start + placed.overlap / 2)
        } label: {
            Image(systemName: kind?.symbol ?? "plus").font(.system(size: 10, weight: .bold))
                .frame(width: width, height: 20)
                .background(kind == nil ? Color(white: 0.25) : .brandTeal, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(kind == nil ? .white : Color.brandNavy)
        }
        .buttonStyle(.plain)
        .help(kind?.name ?? "Add Transition").accessibilityLabel(kind?.name ?? "Add Transition")
        .offset(x: x(placed.start) + (x(placed.overlap) - width) / 2, y: clipHeight - 23)
        .opacity(drag == nil ? 1 : 0)
        .disabled(editor.busy)
    }

    private func clipView(_ placed: Placed) -> some View {
        let clip = placed.clip
        let width = max(x(placed.length), 2)
        let selected = editor.selection == clip.id
        let ref = editor.project.media.first { $0.id == clip.mediaID }
        let speed = clip.isFrozen ? "  Freeze" : clip.ramp != nil ? "  Ramp" : clip.speed == 1 ? "" : String(format: "  %g×", (clip.speed * 100).rounded() / 100)
        let back = ref?.origin != nil ? "◀ " : ""
        // Una copia en reversa se muestra con el nombre de su original.
        let name = (ref?.origin).flatMap { o in editor.project.media.first { $0.id == o.mediaID }?.name } ?? ref?.name ?? ""
        return ZStack(alignment: .topLeading) {
            filmstrip(placed, total: ref?.duration ?? 1, width: width)
            Text(back + name + speed).font(.caption2).lineLimit(1)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .padding(.leading, 12 + x(placed.overlap)).padding(.top, 5)
                .opacity(width > 60 + x(placed.overlap) ? 1 : 0)
            ForEach(clip.keys.filter { selected && inside($0, placed) }, id: \.t) { key in
                Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(.white).shadow(radius: 1)
                    .frame(width: 10).offset(x: x(placed.time(ofKey: key.t) - placed.start) - 5, y: clipHeight / 2 - 5)
            }
        }
        .frame(width: width, height: clipHeight, alignment: .topLeading)
        .background(Color(red: 0.10, green: 0.30, blue: 0.32))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? Color.brandTeal : .black.opacity(0.6), lineWidth: selected ? 3 : 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { point in
            editor.selection = clip.id
            editor.player.pause()
            editor.seek(placed.start + ticks(point.x))
        }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .onChanged { value in
                guard !editor.busy else { return }
                editor.selection = clip.id
                drag = (clip.id, value.translation.width)
            }
            .onEnded { value in
                defer { drag = nil }
                let index = dropIndex(x(placed.start) + width / 2 + value.translation.width, ignoring: clip.id)
                editor.edit { $0.move(clip.id, to: index) }
            })
        .modifier(Handles(width: width, selected: selected, color: .brandTeal) { leading, dx, ended in
            trim(clip.id, at: leading ? placed.start : placed.end, dx, ended) { p, d in
                p.trim(clip.id, startBy: leading ? d : 0, endBy: leading ? 0 : d)
            }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip \(name)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { editor.selection = clip.id }
        .contextMenu { itemMenu(clip.id) }
    }

    private func inside(_ key: PlaceKey, _ p: Placed) -> Bool {
        p.clip.isFrozen ? key.t >= p.clip.holdOffset && key.t <= p.clip.holdOffset + p.length
            : key.t >= p.clip.start && key.t <= p.clip.start + p.clip.duration
    }

    private func filmstrip(_ placed: Placed, total: Ticks, width: CGFloat) -> some View {
        let clip = placed.clip, images = editor.strips[clip.mediaID] ?? []
        let ratio = images.first.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1
        let tile = max(clipHeight * ratio, 20)
        return LazyHStack(spacing: 0) {
            if !images.isEmpty {
                ForEach(0..<Int(ceil(width / tile)), id: \.self) { i in
                    let t = Double(clip.start + placed.map.source(at: ticks((CGFloat(i) + 0.5) * tile)))
                    let n = min(max(Int(t / Double(total) * Double(images.count)), 0), images.count - 1)
                    Image(decorative: images[n], scale: 1).resizable().frame(width: tile, height: clipHeight)
                }
            }
        }
        .frame(width: width, height: clipHeight, alignment: .leading)
    }

    // MARK: Textos y música

    private func lane<C: View>(width: CGFloat, height: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.03)).frame(width: width, height: height)
            content()
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func titleView(_ title: Title) -> some View {
        laneItem(title.id, at: title.at, duration: title.duration, height: titleHeight, color: .orange) {
            Label(title.text.isEmpty ? "Text" : title.text, systemImage: "textformat").font(.caption2).lineLimit(1)
                .padding(.horizontal, 12).frame(maxHeight: .infinity)
        } move: { p, d in
            p.updateTitle(title.id) { $0.at += d }
        } trim: { p, leading, d in
            let frame = p.frame
            p.updateTitle(title.id) { t in
                let d = leading ? min(max(d, -t.at), t.duration - frame) : d
                if leading { t.at += d; t.duration -= d } else { t.duration += d }
            }
        }
    }

    private func musicView(_ song: MusicClip, total: Ticks) -> some View {
        laneItem(song.id, at: song.at, duration: song.duration, height: musicHeight, color: .purple) {
            ZStack(alignment: .topLeading) {
                waveform(song)
                beatMarks(song)
                // Lo que pasa del final del video no se escucha.
                if song.at + song.duration > total {
                    let visible = x(max(0, total - song.at))
                    Color.black.opacity(0.55).frame(width: max(0, x(song.duration) - visible)).offset(x: visible)
                }
                Label(song.file.name, systemImage: "music.note").font(.caption2).lineLimit(1)
                    .padding(.horizontal, 5).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.leading, 12).padding(.top, 15)
            }
        } move: { p, d in
            p.updateMusic(song.id) { $0.at += d }
        } trim: { p, leading, d in
            let frame = p.frame
            p.updateMusic(song.id) { s in
                let d = leading ? min(max(d, -min(s.at, s.start)), s.duration - frame) : d
                if leading { s.at += d; s.start += d; s.duration -= d } else { s.duration += d }
            }
        }
    }

    /// Rayas en los golpes (más altas al empezar el compás) y rombos en los grandes momentos.
    @ViewBuilder private func beatMarks(_ song: MusicClip) -> some View {
        if let rhythm = editor.rhythms[song.file.id], !rhythm.beats.isEmpty {
            let width = x(song.duration), chunk: CGFloat = 800
            let gap = x(rhythm.beats.last! - rhythm.beats[0]) / CGFloat(max(rhythm.beats.count - 1, 1))
            // Muy alejado, solo lo importante: miles de rayas juntas no se leen.
            let marks = (gap >= 5 ? rhythm.beats.map { ($0, CGFloat(6)) } : []) + (gap >= 1.5 ? rhythm.bars.map { ($0, CGFloat(12)) } : [])
            LazyHStack(spacing: 0) {
                ForEach(0..<max(1, Int(ceil(width / chunk))), id: \.self) { i in
                    SwiftUI.Canvas { context, size in
                        func place(_ t: Ticks) -> CGFloat? {
                            let p = x(t - song.start) - CGFloat(i) * chunk
                            return p >= -5 && p <= size.width + 5 && t >= song.start ? p : nil
                        }
                        for (t, h) in marks {
                            if let p = place(t) { context.fill(Path(CGRect(x: p - 0.5, y: 0, width: 1.5, height: h)), with: .color(.white.opacity(0.8))) }
                        }
                        for t in rhythm.moments {
                            guard let p = place(t) else { continue }
                            context.fill(Path(CGRect(x: p - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.yellow))
                            context.fill(Path { $0.addLines([CGPoint(x: p, y: 0), CGPoint(x: p + 5, y: 5), CGPoint(x: p, y: 10), CGPoint(x: p - 5, y: 5)]) }, with: .color(.yellow))
                        }
                    }
                    .frame(width: min(chunk, width - CGFloat(i) * chunk), height: musicHeight)
                }
            }
            .frame(width: width, height: musicHeight, alignment: .leading)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func waveform(_ song: MusicClip) -> some View {
        let peaks = editor.library.songs[song.file.id]?.peaks ?? []
        let width = x(song.duration), chunk: CGFloat = 800     // en trozos: un dibujo gigante no se mostraría
        return LazyHStack(spacing: 0) {
            ForEach(0..<max(1, Int(ceil(width / chunk))), id: \.self) { i in
                SwiftUI.Canvas { context, size in
                    var path = Path()
                    for px in stride(from: CGFloat(0), to: size.width, by: 3) {
                        let t = Double(song.start + ticks(CGFloat(i) * chunk + px)) / Double(ticksPerSecond)
                        let a = Int(t * Double(Song.peaksPerSecond))
                        let b = max(a + 1, a + Int(3 / zoom * CGFloat(Song.peaksPerSecond)))
                        guard a < peaks.count else { break }
                        let h = max(1, CGFloat(peaks[a..<min(b, peaks.count)].max() ?? 0) * size.height * 0.9)
                        path.addRect(CGRect(x: px, y: size.height - h, width: 2, height: h))
                    }
                    context.fill(path, with: .color(.white.opacity(0.45)))
                }
                .frame(width: min(chunk, width - CGFloat(i) * chunk), height: musicHeight)
            }
        }
        .frame(width: width, height: musicHeight, alignment: .leading)
    }

    private func laneItem<C: View>(_ id: UUID, at: Ticks, duration: Ticks, height: CGFloat, color: Color,
                                   @ViewBuilder content: () -> C, move: @escaping (inout Project, Ticks) -> Void,
                                   trim change: @escaping (inout Project, Bool, Ticks) -> Void) -> some View {
        let width = max(x(duration), 4), selected = editor.selection == id
        return content()
            .frame(width: width, height: height, alignment: .leading)
            .background(color.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? .white : color, lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { editor.selection = id }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { trim(id, at: at, $0.translation.width, false, move) }
                .onEnded { trim(id, at: at, $0.translation.width, true, move) })
            .modifier(Handles(width: width, selected: selected, color: .white) { leading, dx, ended in
                trim(id, at: leading ? at : at + duration, dx, ended) { p, d in change(&p, leading, d) }
            })
            .offset(x: x(at))
            .contextMenu { itemMenu(id) }
    }

    @ViewBuilder private func itemMenu(_ id: UUID) -> some View {
        Button("Duplicate") { editor.selection = id; editor.duplicateSelection() }
        Button("Delete") { editor.selection = id; editor.deleteSelection() }
    }

    /// Arrastre con vista provisional; el cambio real (y su deshacer) ocurre al soltar.
    private func trim(_ id: UUID, at edge: Ticks, _ dx: CGFloat, _ ended: Bool,
                      _ change: (inout Project, Ticks) -> Void) {
        guard !editor.busy else { draft = nil; return }
        editor.selection = id
        // `edge` viene de la vista ya movida: la distancia se mide desde el proyecto real.
        let origin = realEdge(id, matching: edge)
        var d = ticks(dx)
        if abs(x(origin + d - editor.playhead)) < 8 { d = editor.playhead - origin }
        // El inicio de un clip no se mueve al recortarlo, y una canción lleva sus golpes consigo.
        else if editor.project.startOf(id) != origin, !editor.project.music.contains(where: { $0.id == id }),
                let beat = editor.beatTimes.min(by: { abs($0 - origin - d) < abs($1 - origin - d) }), abs(x(origin + d - beat)) < 6 {
            d = beat - origin
        }
        if ended {
            draft = nil
            editor.edit { change(&$0, d) }
        } else {
            var p = editor.project
            change(&p, d)
            draft = p
        }
    }

    private func realEdge(_ id: UUID, matching edge: Ticks) -> Ticks {
        guard let shown = draft, let now = span(id, in: shown), let real = span(id, in: editor.project) else { return edge }
        return edge == now.lowerBound ? real.lowerBound : real.upperBound
    }

    private func span(_ id: UUID, in p: Project) -> ClosedRange<Ticks>? {
        if let c = p.layout().first(where: { $0.clip.id == id }) { return c.start...c.end }
        if let t = p.titles.first(where: { $0.id == id }) { return t.at...(t.at + t.duration) }
        if let m = p.music.first(where: { $0.id == id }) { return m.at...(m.at + m.duration) }
        return nil
    }

    private func dropIndex(_ position: CGFloat, ignoring id: UUID? = nil) -> Int {
        editor.project.layout().count { $0.clip.id != id && x($0.start + $0.length / 2) < position }
    }
}

/// Bordes que se arrastran para recortar.
private struct Handles: ViewModifier {
    let width: CGFloat
    let selected: Bool
    let color: Color
    let action: (_ leading: Bool, _ dx: CGFloat, _ ended: Bool) -> Void

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) { handle(true) }
            .overlay(alignment: .trailing) { handle(false) }
    }

    private func handle(_ leading: Bool) -> some View {
        Rectangle().fill(color.opacity(selected ? 1 : 0.001))
            .overlay { Capsule().fill(Color.brandNavy).frame(width: 2, height: 14).opacity(selected ? 1 : 0) }
            .frame(width: min(9, width / 3))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: leading ? .leading : .trailing))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { action(leading, $0.translation.width, false) }
                .onEnded { action(leading, $0.translation.width, true) })
    }
}
