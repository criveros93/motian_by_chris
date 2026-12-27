import MotianCore
import SwiftUI
import UniformTypeIdentifiers

struct TimelineView: View {
    @Bindable var editor: Editor
    @State private var zoom: CGFloat = 40          // puntos por segundo
    @State private var draft: Project?             // resultado provisional mientras se arrastra un borde
    @State private var drag: (id: UUID, x: CGFloat)?

    private let clipHeight: CGFloat = 70
    private let rulerHeight: CGFloat = 22
    private let titleHeight: CGFloat = 24
    private let musicHeight: CGFloat = 36
    private let layerHeight: CGFloat = 34
    private let gap: CGFloat = 5
    @State private var showStickers = false
    @State private var showSounds = false

    private var shown: Project { draft ?? editor.project }
    private func x(_ t: Ticks) -> CGFloat { CGFloat(t) / CGFloat(ticksPerSecond) * zoom }
    private func ticks(_ x: CGFloat) -> Ticks { Ticks(x / zoom * CGFloat(ticksPerSecond)) }

    var body: some View {
        GeometryReader { geo in
            let project = shown, layout = project.layout(), total = layout.last?.end ?? 0
            let layers = project.overlayLayout(), layerRows = project.overlayRows()
            let titleRows = stackedRows(project.titles.map { $0.at..<($0.at + $0.duration) })
            let musicRows = stackedRows(project.music.map { $0.at..<($0.at + $0.duration) })
            let above = (titleRows.max() ?? 0) + 1, middle = (layerRows.max() ?? -1) + 1, below = (musicRows.max() ?? 0) + 1
            let clipsTop = rulerHeight + gap + CGFloat(above) * (titleHeight + gap) + CGFloat(middle) * (layerHeight + gap)
            let height = clipsTop + clipHeight + CGFloat(below) * (musicHeight + gap)
            let end = max(total, layers.map(\.end).max() ?? 0, project.titles.map { $0.at + $0.duration }.max() ?? 0,
                          project.music.map { $0.at + $0.duration }.max() ?? 0)
            let width = max(x(end) + 200, geo.size.width - 24)
            VStack(spacing: 0) {
                toolbar(width: geo.size.width)
                Divider()
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: gap) {
                            ruler(width: width)
                            // Lo que queda más arriba en la pantalla se ve delante.
                            ForEach((0..<above).reversed(), id: \.self) { row in
                                lane(width: width, height: titleHeight) {
                                    ForEach(zip(project.titles, titleRows).filter { $0.1 == row }.map(\.0)) { titleView($0) }
                                }
                            }
                            ForEach((0..<middle).reversed(), id: \.self) { row in
                                lane(width: width, height: layerHeight) {
                                    ForEach(zip(layers, layerRows).filter { $0.1 == row }.map(\.0), id: \.clip.id) { layerView($0) }
                                }
                            }
                            ZStack(alignment: .topLeading) {
                                clips(layout)
                                ForEach(layout.dropFirst(), id: \.clip.id) { marker($0) }
                            }
                            .frame(height: clipHeight, alignment: .topLeading)
                            ForEach(0..<below, id: \.self) { row in
                                lane(width: width, height: musicHeight) {
                                    ForEach(zip(project.music, musicRows).filter { $0.1 == row }.map(\.0)) { musicView($0, total: total) }
                                }
                            }
                        }
                        if !layout.isEmpty { Playhead(editor: editor, zoom: zoom, height: height) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .frame(minHeight: max(0, geo.size.height - 48), alignment: .top)
                    .contentShape(Rectangle())
                    .dropDestination(for: URL.self) { urls, point in
                        guard !editor.busy else { return false }
                        let index = dropIndex(point.x - 12)
                        // Soltar por encima de los clips lo pone como capa.
                        let onTop = !layout.isEmpty && point.y > rulerHeight && point.y < clipsTop, at = ticks(max(0, point.x - 12))
                        if let url = urls.first, url.scheme == "motian-media" {
                            guard let id = UUID(uuidString: url.host() ?? "") else { return false }
                            if onTop { editor.addLayer(id, at: at) } else { editor.addToTimeline(id, at: index) }
                        } else if onTop, urls.allSatisfy(isPicture) {
                            editor.importMedia(urls, asLayer: true, at: at)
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
            Group {
                Button { editor.chooseLayer() } label: { Label("Layer", systemImage: "square.stack.3d.up") }
                    .help("Put a Photo or Video on Top (⇧⌘L)")
                Button { showStickers = true } label: { Label("Sticker", systemImage: "face.smiling") }
                    .help("Add a Sticker at Playhead").popover(isPresented: $showStickers) { StickerPicker(editor: editor) }
            }
            .disabled(editor.project.clips.isEmpty)
            Divider().frame(height: 18)
            Button { editor.chooseMusic() } label: { Label("Music", systemImage: "music.note") }
                .help("Add Music (⇧⌘M)")
            Group {
                Button { showSounds = true } label: { Label("Sounds", systemImage: "speaker.wave.2") }
                    .help("Add a Sound Effect at Playhead").popover(isPresented: $showSounds) { SoundPicker(editor: editor) }
                Button { editor.toggleRecording() } label: { Label("Record", systemImage: "mic.fill") }
                    .help("Record Your Voice from the Playhead (⇧⌘R)")
            }
            .disabled(editor.project.clips.isEmpty)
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
                Timecode(editor: editor)
                Spacer()
                Button("Fit") {
                    let s = CGFloat(editor.project.duration) / CGFloat(ticksPerSecond)
                    if s > 0 { zoom = min(max((width - 60) / s, 2), 240) }
                }
                .help("Show Entire Project")
                Slider(value: Binding(get: { log2(zoom) }, set: { zoom = exp2($0) }), in: 1...log2(240))
                    .frame(width: 80).accessibilityLabel("Zoom")
            }
            .disabled(editor.project.clips.isEmpty)
        }
        .disabled(editor.busy)
        .modifier(Compact(on: width < 1330))
        .padding(.horizontal, 12).padding(.vertical, 8)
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
        let speed = ref?.isPhoto == true ? "" : clip.isFrozen ? "  Freeze" : clip.ramp != nil ? "  Ramp" : clip.speed == 1 ? "" : String(format: "  %g×", (clip.speed * 100).rounded() / 100)
        let back = ref?.origin != nil ? "◀ " : ""
        // Una copia en reversa se muestra con el nombre de su original.
        let name = (ref?.origin).flatMap { o in editor.project.media.first { $0.id == o.mediaID }?.name } ?? ref?.name ?? ""
        return ZStack(alignment: .topLeading) {
            filmstrip(placed, total: ref?.duration ?? 1, width: width, height: clipHeight)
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

    private func filmstrip(_ placed: Placed, total: Ticks, width: CGFloat, height: CGFloat) -> some View {
        let clip = placed.clip, images = editor.strips[clip.mediaID] ?? []
        let ratio = images.first.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1
        let tile = max(height * ratio, 20)
        return LazyHStack(spacing: 0) {
            if !images.isEmpty {
                ForEach(0..<Int(ceil(width / tile)), id: \.self) { i in
                    let t = Double(clip.start + placed.map.source(at: ticks((CGFloat(i) + 0.5) * tile)))
                    let n = min(max(Int(t / Double(total) * Double(images.count)), 0), images.count - 1)
                    Image(decorative: images[n], scale: 1).resizable().frame(width: tile, height: height)
                }
            }
        }
        .frame(width: width, height: height, alignment: .leading)
    }

    // MARK: Capas, textos y sonidos

    private func layerView(_ placed: Placed) -> some View {
        let clip = placed.clip, ref = editor.project.media.first { $0.id == clip.mediaID }
        let name = (ref?.origin).flatMap { o in editor.project.media.first { $0.id == o.mediaID }?.name } ?? ref?.name ?? ""
        let sticker = ref?.isSticker == true
        return laneItem(clip.id, at: placed.start, duration: placed.length, height: layerHeight, color: .teal) {
            ZStack(alignment: .leading) {
                filmstrip(placed, total: ref?.duration ?? 1, width: max(x(placed.length), 4), height: layerHeight)
                Label(sticker ? "Sticker" : name, systemImage: sticker ? "face.smiling" : ref?.isPhoto == true ? "photo" : "film").font(.caption2).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.leading, 12)
            }
        } move: { p, d in p.moveOverlay(clip.id, by: d) } trim: { p, leading, d in
            p.trim(clip.id, startBy: leading ? d : 0, endBy: leading ? 0 : d)
        }
    }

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
            p.trimTitle(title.id, startBy: leading ? d : 0, endBy: leading ? 0 : d)
        }
    }

    private func musicView(_ song: MusicClip, total: Ticks) -> some View {
        laneItem(song.id, at: song.at, duration: song.duration, height: musicHeight, color: song.isSong ? .purple : song.role == .voice ? .pink : .blue) {
            ZStack(alignment: .topLeading) {
                waveform(song)
                beatMarks(song)
                // Lo que pasa del final del video no se escucha.
                if song.at + song.duration > total {
                    let visible = x(max(0, total - song.at))
                    Color.black.opacity(0.55).frame(width: max(0, x(song.duration) - visible)).offset(x: visible)
                }
                Label(song.role == .voice ? "Voice" : song.file.name, systemImage: song.isSong ? "music.note" : song.role == .voice ? "mic.fill" : "speaker.wave.2.fill").font(.caption2).lineLimit(1)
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
            .onTapGesture {
                editor.selection = id
                if editor.project.overlay(id) != nil { editor.tab = editor.tab == .transition ? .layer : editor.tab; editor.showSelection() }
            }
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
        if editor.project.overlay(id) != nil {
            Button("Bring Forward") { editor.edit { $0.reorderOverlay(id, forward: true) } }
            Button("Send Backward") { editor.edit { $0.reorderOverlay(id, forward: false) } }
            Button("Move to Main Video") { editor.edit { $0.lower(id) } }
            Divider()
        } else if editor.project.index(id) != nil {
            Button("Move to a Layer on Top") { editor.selection = id; editor.liftToLayer(id) }.disabled(editor.project.clips.count < 2)
            Divider()
        }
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

    private func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension).map { $0.conforms(to: .image) || $0.conforms(to: .movie) } == true
    }

    private func realEdge(_ id: UUID, matching edge: Ticks) -> Ticks {
        guard let shown = draft, let now = span(id, in: shown), let real = span(id, in: editor.project) else { return edge }
        return edge == now.lowerBound ? real.lowerBound : real.upperBound
    }

    private func span(_ id: UUID, in p: Project) -> ClosedRange<Ticks>? {
        if let c = p.placed(id) { return c.start...c.end }
        if let t = p.titles.first(where: { $0.id == id }) { return t.at...(t.at + t.duration) }
        if let m = p.music.first(where: { $0.id == id }) { return m.at...(m.at + m.duration) }
        return nil
    }

    private func dropIndex(_ position: CGFloat, ignoring id: UUID? = nil) -> Int {
        editor.project.layout().count { $0.clip.id != id && x($0.start + $0.length / 2) < position }
    }
}

/// Aparte, para que al reproducir no se vuelva a dibujar toda la línea de tiempo.
private struct Playhead: View {
    let editor: Editor
    let zoom: CGFloat
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10))
            Rectangle().frame(width: 2)
        }
        .foregroundStyle(.white)
        .frame(width: 12, height: height)
        .offset(x: CGFloat(editor.playhead) / CGFloat(ticksPerSecond) * zoom - 6)
        .allowsHitTesting(false)
    }
}

private struct Timecode: View {
    let editor: Editor

    var body: some View {
        Text("\(text(editor.playhead)) / \(text(editor.project.duration))").monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }

    private func text(_ t: Ticks) -> String {
        let s = t / ticksPerSecond, f = t % ticksPerSecond / editor.project.frame
        return String(format: "%02d:%02d:%02d", s / 60, s % 60, f)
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

/// En ventanas angostas los botones muestran solo su símbolo.
private struct Compact: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.labelStyle(.iconOnly) } else { content.labelStyle(.titleAndIcon) }
    }
}
