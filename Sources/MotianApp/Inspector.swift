import MotianCore
import SwiftUI

struct Tile<Content: View>: View {
    let name: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                content.frame(maxWidth: .infinity).frame(height: 62)
                    .background(.white.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(selected ? Color.brandTeal : .white.opacity(0.1), lineWidth: selected ? 3 : 1)
                    }
                Text(name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                    .frame(height: 26, alignment: .top)
                    .foregroundStyle(selected ? Color.brandTeal : .primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var text: (Double) -> String = { String(format: "%.2f", $0) }
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range) { editing in if !editing { done() } }.accessibilityLabel(title)
        }
    }
}

private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
private func seconds(_ v: Double) -> String { String(format: "%.1f s", v) }
private let columns = [GridItem(spacing: 8), GridItem(spacing: 8), GridItem(spacing: 8)]

struct InspectorView: View {
    @Bindable var editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let title = editor.selectedTitle { TitleInspector(editor: editor, title: title) }
                else if let song = editor.selectedMusic { MusicInspector(editor: editor, song: song) }
                else if let clip = editor.current { ClipInspector(editor: editor, clip: clip) }
                else {
                    Text("Add a video to start editing.").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .disabled(editor.busy)
            Divider()
            output
        }
        .padding(14)
    }

    @ViewBuilder private var output: some View {
        if let message = editor.message {
            Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let progress = editor.progress {
            ProgressView(value: progress)
            Button("Cancel", action: editor.cancelExport)
        } else {
            HStack {
                Picker("Format", selection: Binding { editor.project.canvas } set: { value in
                    editor.edit { $0.canvas = value }
                }) { ForEach(Aspect.allCases) { Text($0.name).tag($0) } }
                    .help("Shape of the finished video").disabled(editor.busy)
                Picker("Quality", selection: $editor.format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                .help("Quality of the exported file")
            }
            .labelsHidden()
            Button(action: editor.export) { Text("Export…").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(editor.project.clips.isEmpty || editor.busy)
        }
    }
}

struct ClipInspector: View {
    @Bindable var editor: Editor
    let clip: TimelineClip
    @State private var category = EffectCategory.cine

    private func change(_ key: String? = nil, _ body: @escaping (inout TimelineClip) -> Void) {
        editor.edit(key.map { "\(clip.id)/\($0)" }) { $0.update(clip.id, body) }
    }

    private func slider(_ title: String, _ path: WritableKeyPath<Look, Float>, _ limit: Double) -> some View {
        ValueSlider(title: title, value: Binding { Double(clip.look[keyPath: path]) } set: { v in
            change("\(path)") { $0.look[keyPath: path] = Float(v) }
        }, range: -limit...limit, done: editor.endGesture)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { tab in
                let on = editor.tab == tab
                Button { editor.tab = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol).font(.system(size: 15)).frame(height: 18)
                        Text(tab.rawValue).font(.system(size: 9)).lineLimit(1).fixedSize()
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(on ? Color.brandTeal.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(on ? Color.brandTeal : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(tab.rawValue).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch editor.tab {
                case .effects: effects
                case .color:
                    adjust
                    Divider()
                    CurveSection(editor: editor, clip: clip)
                    Divider()
                    LUTSection(editor: editor, clip: clip)
                    Divider()
                    lookButtons
                case .motion: MotionSection(editor: editor, clip: clip)
                case .cutout: CutoutSection(editor: editor, clip: clip)
                case .speed: speed
                case .audio: AudioSection(editor: editor, clip: clip)
                case .transition: transition
                }
            }
            .padding(.trailing, 8)
        }
    }

    @ViewBuilder private var effects: some View {
        Picker("Category", selection: $category) {
            ForEach(EffectCategory.allCases) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(Effect.all.filter { $0.category == category }) { effect in
                Tile(name: effect.name, selected: clip.look.has(effect.id)) {
                    change { $0.look.toggle(effect.id) }
                } content: {
                    ZStack {
                        if let image = editor.preview(effect.id, of: clip.mediaID) {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        }
                    }
                }
                .onAppear { editor.requestPreview(effect.id, of: clip.mediaID) }
                .onChange(of: clip.mediaID) { editor.requestPreview(effect.id, of: clip.mediaID) }
            }
        }
        if clip.look.effects.isEmpty {
            Text("Click an effect to apply it. You can combine one color, one light, and one motion effect.")
                .font(.callout).foregroundStyle(.secondary)
        }
        ForEach(clip.look.effects, id: \.id) { applied in
            HStack(alignment: .bottom) {
                ValueSlider(title: Effect.find(applied.id)?.name ?? applied.id,
                            value: Binding { Double(applied.intensity) } set: { v in
                                change(applied.id) { $0.look.setIntensity(Float(v), of: applied.id) }
                            }, range: 0...1, text: percent, done: editor.endGesture)
                Button { change { $0.look.toggle(applied.id) } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove")
            }
        }
        lookButtons
    }

    @ViewBuilder private var adjust: some View {
        Button { editor.enhance(clip) } label: {
            Label("Auto Enhance", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        slider("Exposure", \.exposure, 3)
        slider("Temperature", \.temperature, 1)
        slider("Brightness", \.brightness, 1)
        slider("Contrast", \.contrast, 1)
        slider("Saturation", \.saturation, 1)
        Toggle("Show scopes", isOn: Binding { editor.scope != nil } set: { editor.scope = $0 ? .waveform : nil })
            .help("Graphs that measure light and color")
    }

    private var lookButtons: some View {
        HStack {
            Button("Reset") { change { $0.look = Look() } }
            Button("Apply to All") { editor.edit { $0.applyLookToAll(clip.look) } }
                .help("Copy these effects and adjustments to every clip")
        }
    }

    @ViewBuilder private var speed: some View {
        if let hold = clip.hold {
            Text("Freeze Frame").font(.headline)
            ValueSlider(title: "Duration", value: Binding { Double(hold) / Double(ticksPerSecond) } set: { v in
                change("hold") { $0.hold = Ticks(v * Double(ticksPerSecond)) }
            }, range: 0.1...10, text: seconds, done: editor.endGesture)
        } else { moving }
    }

    @ViewBuilder private var moving: some View {
        Text("Speed").font(.headline)
        LazyVGrid(columns: [GridItem(), GridItem(), GridItem(), GridItem()]) {
            ForEach([0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 4], id: \.self) { value in
                let selected = abs(clip.speed - value) < 0.001
                Button { change { $0.speed = value } } label: {
                    Text(value < 1 ? percent(value) : String(format: "%g×", value)).frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(selected ? Color.brandTeal : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(selected ? Color.brandNavy : .white)
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        ValueSlider(title: "Fine-tune", value: Binding { log2(clip.speed) } set: { v in
            change("speed") { $0.speed = exp2(v) }
        }, range: log2(0.1)...2, text: { percent(exp2($0)) }, done: editor.endGesture)
        if clip.slowest < 1 { smooth }
        Divider()
        RampSection(editor: editor, clip: clip)
        Divider()
        HStack {
            Button { editor.reverse(clip) } label: {
                Label(editor.project.isReversed(clip) ? "Play Forward" : "Reverse", systemImage: "backward.fill").frame(maxWidth: .infinity)
            }
            Button(action: editor.freezeFrame) { Label("Freeze Frame", systemImage: "snowflake").frame(maxWidth: .infinity) }
                .help("Holds the picture at the playhead (⌥⌘F)")
        }
    }

    @ViewBuilder private var smooth: some View {
        if let job = editor.smoothing {
            Text(job.clip == clip.id ? "Generating frames… you can keep editing." : "Smoothing another clip…").font(.callout)
            ProgressView(value: job.progress)
            Button("Cancel", action: editor.cancelSmooth)
        } else if editor.isSmoothed(clip) && editor.smoothFactor(clip) <= clip.smooth?.factor ?? 1 {
            Label("Smooth slow motion ready", systemImage: "checkmark.circle.fill").foregroundStyle(Color.brandTeal)
        } else if editor.smoothFactor(clip) > 1 {
            Button("Smooth Slow Motion") { editor.smooth(clip) }
                .buttonStyle(.borderedProminent)
            Text("Creates in-between frames so motion doesn't look choppy. This can take a while; trim the clip first to speed it up.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Text("This video already has enough frames to look smooth.").font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var transition: some View {
        if editor.project.clips.first?.id == clip.id {
            Text("This is the first clip. Select another one to add a transition from the clip before it.")
                .foregroundStyle(.secondary)
        } else {
            Text("Transition from Previous Clip").font(.headline)
            LazyVGrid(columns: columns, spacing: 6) {
                Tile(name: "None", selected: clip.transition == nil) { editor.setTransition(nil, on: clip) } content: {
                    Image(systemName: "nosign").font(.title2)
                }
                ForEach(TransitionKind.allCases) { kind in
                    Tile(name: kind.name, selected: clip.transition?.kind == kind) {
                        editor.setTransition(kind, on: clip)
                    } content: { Image(systemName: kind.symbol).font(.title2) }
                }
            }
            if let t = clip.transition {
                ValueSlider(title: "Duration", value: Binding { Double(t.duration) / Double(ticksPerSecond) } set: { v in
                    change("transition") { $0.transition?.duration = Ticks(v * Double(ticksPerSecond)) }
                }, range: 0.1...2, text: seconds, done: {
                    editor.endGesture()
                    editor.previewTransition(clip.id)
                })
            }
            Button("Preview", systemImage: "play.fill") { editor.previewTransition(clip.id) }
                .help("Play just this cut")
            Button("Apply to All Cuts") { editor.edit { $0.applyTransitionToAll(clip.transition) } }
        }
    }
}

struct TitleInspector: View {
    let editor: Editor
    let title: Title

    private func change(_ key: String? = nil, _ body: @escaping (inout Title) -> Void) {
        editor.edit(key.map { "\(title.id)/\($0)" }) { $0.updateTitle(title.id, body) }
    }
    private func slider(_ name: String, _ path: WritableKeyPath<Title, Double>, _ range: ClosedRange<Double>) -> some View {
        ValueSlider(title: name, value: Binding { title[keyPath: path] } set: { v in change("\(path)") { $0[keyPath: path] = v } },
                    range: range, text: percent, done: editor.endGesture)
    }

    var body: some View {
        Text("Text").font(.headline)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Type here", text: Binding { title.text } set: { v in change("text") { $0.text = v } }, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...5)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(TitleStyle.allCases) { style in
                        Tile(name: style.name, selected: title.style == style) {
                            change {
                                $0.style = style
                                if style == .subtitle { $0.y = 0.86 }
                                if style == .neon && $0.color == RGB(1, 1, 1) { $0.color = RGB(0.15, 0.95, 0.85) }
                            }
                        } content: { Text("Aa").font(sample(style)) }
                    }
                }
                Picker("Animation", selection: Binding { title.animation } set: { v in change { $0.animation = v } }) {
                    ForEach(TitleAnimation.allCases) { Text($0.name).tag($0) }
                }
                ColorPicker("Color", selection: Binding {
                    Color(.sRGB, red: title.color.r, green: title.color.g, blue: title.color.b)
                } set: { v in
                    guard let c = NSColor(v).usingColorSpace(.sRGB) else { return }
                    change("color") { $0.color = RGB(c.redComponent, c.greenComponent, c.blueComponent) }
                }, supportsOpacity: false)
                slider("Size", \.size, 0.3...3)
                slider("Horizontal", \.x, 0...1)
                slider("Vertical", \.y, 0...1)
                Button("Delete Text", role: .destructive, action: editor.deleteSelection)
            }
            .padding(.trailing, 8)
        }
    }

    private func sample(_ style: TitleStyle) -> Font {
        switch style {
        case .clean: .system(size: 24, weight: .semibold)
        case .cinema: .system(size: 20, weight: .light)
        case .impact: .system(size: 28, weight: .black)
        case .subtitle: .system(size: 16, weight: .medium)
        case .neon: .custom("AvenirNext-Bold", size: 24)
        case .elegant: .custom("Didot-Italic", size: 26)
        case .typewriter: .custom("AmericanTypewriter", size: 22)
        case .retro: .custom("Futura-CondensedExtraBold", size: 28)
        }
    }
}

struct MusicInspector: View {
    let editor: Editor
    let song: MusicClip
    @State private var pace = BeatPace.bar
    @State private var zoom = true

    private func change(_ key: String, _ body: @escaping (inout MusicClip) -> Void) {
        editor.edit("\(song.id)/\(key)") { $0.updateMusic(song.id, body) }
    }
    private func fade(_ name: String, _ path: WritableKeyPath<MusicClip, Ticks>) -> some View {
        ValueSlider(title: name, value: Binding { Double(song[keyPath: path]) / Double(ticksPerSecond) } set: { v in
            change("\(path)") { $0[keyPath: path] = Ticks(v * Double(ticksPerSecond)) }
        }, range: 0...5, text: seconds, done: editor.endGesture)
    }

    var body: some View {
        Text("Music").font(.headline)
        Text(song.file.name).foregroundStyle(.secondary).lineLimit(2)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                beat
                Divider()
                sound
            }
            .padding(.trailing, 8)
        }
    }

    @ViewBuilder private var beat: some View {
        Text("Cut to the Music").font(.headline)
        if let rhythm = editor.rhythms[song.file.id] {
            if rhythm.beats.isEmpty {
                Text("No clear beats found in this song.").foregroundStyle(.secondary)
            } else {
                Text(summary(rhythm)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Cut on", selection: $pace) {
                    ForEach(BeatPace.allCases) { p in Text("\(p.name) (\(song.onTimeline(rhythm.times(p)).count { $0 < editor.project.duration }))").tag(p) }
                }
                Toggle("Alternate zoom", isOn: $zoom).help("Zooms in on every other piece, so each cut is easy to see")
                Button { editor.cutToBeat(song, pace: pace, zoom: zoom) } label: {
                    Label("Cut Video to Music", systemImage: "scissors").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button { editor.alignCuts(song, pace: pace) } label: {
                    Label("Move My Cuts to the Music", systemImage: "arrow.left.and.right").frame(maxWidth: .infinity)
                }
                .help("Trims your clips so each existing cut lands on the music")
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Listening to the song…").foregroundStyle(.secondary) }
        }
    }

    private func summary(_ r: Rhythm) -> String {
        let moments = r.moments.count == 1 ? "1 big moment" : "\(r.moments.count) big moments"
        return r.tempo.map { "\($0) beats per minute · \(moments)" } ?? "No steady beat, so the clearest hits are used · \(moments)"
    }

    @ViewBuilder private var sound: some View {
        Text("Sound").font(.headline)
        ValueSlider(title: "Volume", value: Binding { Double(song.volume) } set: { v in change("volume") { $0.volume = Float(v) } },
                    range: 0...1, text: percent, done: editor.endGesture)
        fade("Fade In", \.fadeIn)
        fade("Fade Out", \.fadeOut)
        Toggle("Lower when someone speaks", isOn: Binding { (song.duck ?? 0) > 0 } set: { v in change("duck") { $0.duck = v ? 0.75 : nil } })
        if let duck = song.duck {
            ValueSlider(title: "Lower By", value: Binding { Double(duck) } set: { v in change("duck") { $0.duck = Float(v) } },
                        range: 0.1...1, text: percent, done: editor.endGesture)
        }
        Button("Mute All Video Clips") {
            editor.edit { p in for clip in p.clips { p.update(clip.id) { $0.volume = 0 } } }
        }
        Button("Delete Song", role: .destructive, action: editor.deleteSelection)
    }
}
