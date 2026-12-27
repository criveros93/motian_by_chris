import MotianCore
import SwiftUI

extension RGB {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    init?(_ color: Color) {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(c.redComponent, c.greenComponent, c.blueComponent)
    }
}

/// Gráfica con puntos que se arrastran. Clic en un hueco: punto nuevo. Sacar un punto de la gráfica: se borra.
struct GraphEditor: View {
    let points: [CurvePoint]            // 0...1, ordenados
    let curve: (Double, [CurvePoint]) -> Double
    var color = Color.brandTeal
    var guides: [(Double, String)] = []
    var live = false                    // avisar mientras se arrastra, no solo al soltar
    let change: ([CurvePoint], _ ended: Bool) -> Void

    @State private var draft: [CurvePoint]?
    @State private var active: Int?

    var body: some View {
        GeometryReader { geo in
            let shown = draft ?? points, size = geo.size
            SwiftUI.Canvas { context, size in
                for i in 1..<4 {
                    let x = size.width * CGFloat(i) / 4
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(.white.opacity(0.08)))
                }
                for (y, text) in guides {
                    let h = size.height * (1 - y)
                    context.stroke(Path { $0.move(to: CGPoint(x: 0, y: h)); $0.addLine(to: CGPoint(x: size.width, y: h)) }, with: .color(.white.opacity(0.15)))
                    context.draw(Text(text).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: 4, y: h - 7), anchor: .leading)
                }
                var path = Path()
                for px in stride(from: CGFloat(0), through: size.width, by: 2) {
                    let p = CGPoint(x: px, y: size.height * (1 - curve(px / size.width, shown)))
                    if px == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(color), lineWidth: 2)
                for (i, p) in shown.enumerated() {
                    let c = CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height), r: CGFloat = i == active ? 7 : 5
                    context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
                }
            }
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag($0.location, size) }
                .onEnded { _ in
                    if let draft { change(draft, true) }
                    draft = nil
                    active = nil
                })
        }
        .frame(height: 150)
    }

    private func drag(_ at: CGPoint, _ size: CGSize) {
        var p = draft ?? points
        let x = min(max(at.x / size.width, 0), 1), y = min(max(1 - at.y / size.height, 0), 1)
        if active == nil {
            let near = p.indices.min { distance(p[$0], at, size) < distance(p[$1], at, size) }
            if let near, distance(p[near], at, size) < 14 { active = near }
            else {
                let i = p.firstIndex { $0.x > x } ?? p.count
                p.insert(CurvePoint(x, y), at: i)
                active = i
            }
        }
        guard let i = active, p.indices.contains(i) else { return }
        let middle = i > 0 && i < p.count - 1
        if middle, at.y < -30 || at.y > size.height + 30 {
            p.remove(at: i)
            draft = p
            active = -1         // el resto del arrastre ya no hace nada
            if live { change(p, false) }
            return
        }
        p[i].y = y
        if middle {
            let low = p[i - 1].x + 0.02, high = p[i + 1].x - 0.02
            if low < high { p[i].x = min(max(x, low), high) }
        }
        draft = p
        if live { change(p, false) }
    }

    private func distance(_ p: CurvePoint, _ at: CGPoint, _ size: CGSize) -> CGFloat {
        hypot(p.x * size.width - at.x, (1 - p.y) * size.height - at.y)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.headline).padding(.top, 4) }
}

/// Lo común a las secciones del inspector: cada cambio pasa por el editor y se puede deshacer.
@MainActor protocol ClipSection: View {
    var editor: Editor { get }
    var clip: TimelineClip { get }
}

extension ClipSection {
    func change(_ key: String? = nil, _ body: @escaping (inout TimelineClip) -> Void) {
        editor.edit(key.map { "\(clip.id)/\($0)" }) { $0.update(clip.id, body) }
    }

    func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ text: @escaping (Double) -> String,
                _ set: @escaping (inout TimelineClip, Double) -> Void) -> some View {
        ValueSlider(title: title, value: Binding { value } set: { v in change(title) { set(&$0, v) } }, range: range, text: text,
                    done: editor.endGesture)
    }

    func picker(_ title: String, _ color: RGB, _ set: @escaping (inout TimelineClip, RGB) -> Void) -> some View {
        ColorPicker(title, selection: Binding { color.color } set: { v in
            if let c = RGB(v) { change(title) { set(&$0, c) } }
        }, supportsOpacity: false)
    }

    func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

// MARK: Color

struct CurveSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip
    @State private var channel = 0

    private static let channels: [(String, WritableKeyPath<Curves, [CurvePoint]>, Color)] =
        [("All", \.all, .white), ("Red", \.red, .red), ("Green", \.green, .green), ("Blue", \.blue, .blue)]

    var body: some View {
        let curves = clip.look.curves ?? Curves(), (_, path, color) = Self.channels[channel]
        SectionTitle("Curves")
        LazyVGrid(columns: [GridItem(), GridItem(), GridItem()], spacing: 6) {
            ForEach(Curves.presets, id: \.name) { preset in
                let on = clip.look.curves == preset.curves
                Button { change { $0.look.curves = on ? nil : preset.curves } } label: {
                    Text(preset.name).font(.callout).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(on ? Color.brandTeal : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(on ? Color.brandNavy : .white)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        Picker("Channel", selection: $channel) { ForEach(0..<4, id: \.self) { Text(Self.channels[$0].0).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
        GraphEditor(points: curves[keyPath: path], curve: Curves.value, color: color, live: true) { points, ended in
            change("curve") {
                var c = $0.look.curves ?? Curves()
                c[keyPath: path] = points
                $0.look.curves = c == Curves() ? nil : c
            }
            if ended { editor.endGesture() }
        }
        .id(channel)
        .accessibilityLabel("Color curve")
        HStack {
            Text("Click to add a point. Drag it out to remove it.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Reset") { change { $0.look.curves = nil } }.disabled(clip.look.curves == nil)
        }
    }
}

struct LUTSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    var body: some View {
        SectionTitle("LUT")
        HStack {
            Picker("LUT", selection: Binding { clip.look.lut?.file ?? "" } set: { file in
                change { $0.look.lut = file.isEmpty ? nil : LUTRef(file: file, fromLog: $0.look.lut?.fromLog ?? false) }
            }) {
                Text("None").tag("")
                ForEach(LUT.installed(), id: \.self) { Text(($0 as NSString).deletingPathExtension).tag($0) }
                if let file = clip.look.lut?.file, !LUT.exists(file) { Text("\(file) (missing)").tag(file) }
            }
            .labelsHidden()
            Button("Import…") { editor.chooseLUT(for: clip) }.help("Add color looks from .cube files")
        }
        if let lut = clip.look.lut {
            slider("LUT Intensity", lut.intensity, 0...1, percent) { $0.look.lut?.intensity = $1 }
            Toggle("Made for Apple Log", isOn: Binding { lut.fromLog } set: { v in change { $0.look.lut?.fromLog = v } })
                .help("Turn on if the LUT converts Log footage. Leave off for creative looks.")
        }
    }
}

// MARK: Movimiento

struct MotionSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    var body: some View {
        let t = editor.keyTime(clip), place = clip.place(at: t), key = editor.keyIndex(clip)
        SectionTitle("Quick Moves")
        LazyVGrid(columns: [GridItem(), GridItem(), GridItem()], spacing: 6) {
            ForEach(Move.allCases) { move in
                Button { editor.apply(move, to: clip) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: move.symbol).frame(height: 16)
                        Text(move.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        HStack {
            SectionTitle("Position")
            Spacer()
            Button { editor.jumpToKey(clip, forward: false) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous Keyframe").disabled(clip.keys.isEmpty)
            Button { editor.toggleKey(clip) } label: {
                Image(systemName: key == nil ? "diamond" : "diamond.fill").foregroundStyle(key == nil ? .white : Color.brandTeal)
            }
            .help("Add or remove a keyframe at the playhead (⌥⌘K)").accessibilityLabel(key == nil ? "Add Keyframe" : "Remove Keyframe")
            Button { editor.jumpToKey(clip, forward: true) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next Keyframe").disabled(clip.keys.isEmpty)
        }
        Text(clip.keys.isEmpty ? "To animate: add a keyframe ◇, move the playhead, and change a value."
             : "\(clip.keys.count) keyframe\(clip.keys.count == 1 ? "" : "s"). Changes apply at the playhead.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        placeSlider("Horizontal", place, \.x, -1...1, percent)
        placeSlider("Vertical", place, \.y, -1...1, percent)
        ValueSlider(title: "Scale", value: Binding { log2(place.scale) } set: { v in setPlace("scale") { $0.scale = exp2(v) } },
                    range: -3.3...2, text: { percent(exp2($0)) }, done: editor.endGesture)
        placeSlider("Rotation", place, \.rotation, -180...180) { "\(Int($0.rounded()))°" }
        placeSlider("Opacity", place, \.opacity, 0...1, percent)
        HStack {
            if let key {
                Toggle("Smooth start and stop", isOn: Binding { clip.keys[key].ease } set: { v in change { $0.keys[key].ease = v } })
            }
            Spacer()
            Button("Reset") { change { $0.place = Place(); $0.keys = [] } }.disabled(clip.keys.isEmpty && clip.place == Place())
        }
        Divider()
        SectionTitle("Framing")
        Toggle("Fill frame (crops edges)", isOn: Binding { clip.fill } set: { v in
            change { $0.fill = v; if !v { $0.focus = nil } }
        })
        if clip.fill {
            Toggle("Follow the subject", isOn: Binding { clip.focus != nil } set: { v in
                if v { editor.followSubject(clip) } else { change { $0.focus = nil } }
            })
            .help("Keeps people, faces, or pets in view when edges are cropped")
        }
        Divider()
        SectionTitle("Stabilization")
        if clip.isSteady {
            Toggle("Stabilize", isOn: Binding { true } set: { _ in change { $0.steady = nil } })
            slider("Strength", clip.steadiness, 0.1...1, percent) { $0.steadiness = $1 }
        } else {
            Button { editor.stabilize(clip) } label: { Label("Stabilize Clip", systemImage: "gyroscope").frame(maxWidth: .infinity) }
                .disabled(clip.isFrozen)
            Text("Removes hand shake. Crops the edges a little.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setPlace(_ key: String, _ body: @escaping (inout Place) -> Void) {
        let t = editor.keyTime(clip), frame = editor.project.frame
        change("place/\(key)/\(t)") {
            var p = $0.place(at: t)
            body(&p)
            $0.setPlace(p, at: t, frame: frame)
        }
    }

    private func placeSlider(_ title: String, _ place: Place, _ path: WritableKeyPath<Place, Double>, _ range: ClosedRange<Double>,
                             _ text: @escaping (Double) -> String) -> some View {
        ValueSlider(title: title, value: Binding { place[keyPath: path] } set: { v in setPlace(title) { $0[keyPath: path] = v } },
                    range: range, text: text, done: editor.endGesture)
    }
}

// MARK: Recorte

struct CutoutSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip
    @State private var sampler = NSColorSampler()

    var body: some View {
        SectionTitle("Green Screen")
        if let key = clip.chroma {
            HStack {
                picker("Screen color", key.color) { $0.chroma?.color = $1 }
                Button {
                    sampler.show { color in
                        if let color, let c = RGB(Color(nsColor: color)) { change { $0.chroma?.color = c } }
                    }
                } label: { Image(systemName: "eyedropper") }
                .help("Pick the color from the picture").accessibilityLabel("Eyedropper")
                Button("Detect") { editor.findKeyColor(clip) }
            }
            slider("Strength", key.strength, 0.05...1.2, percent) { $0.chroma?.strength = $1 }
            slider("Edge Softness", key.softness, 0...0.8, percent) { $0.chroma?.softness = $1 }
            slider("Remove Color Spill", key.spill, 0...1, percent) { $0.chroma?.spill = $1 }
            Button("Turn Off") { change { $0.chroma = nil } }
        } else {
            Button { editor.findKeyColor(clip) } label: {
                Label("Remove Green or Blue Screen", systemImage: "person.crop.rectangle").frame(maxWidth: .infinity)
            }
            Button("Choose Another Color") { change { $0.chroma = ChromaKey() } }
        }
        Divider()
        SectionTitle("Mask")
        Picker("Shape", selection: Binding { clip.mask?.shape } set: { v in
            change { if let v { if $0.mask == nil { $0.mask = Mask(shape: v) } else { $0.mask!.shape = v } } else { $0.mask = nil } }
        }) {
            Text("None").tag(Mask.Shape?.none)
            ForEach(Mask.Shape.allCases) { Text($0.name).tag(Mask.Shape?.some($0)) }
        }
        .pickerStyle(.segmented).labelsHidden()
        if let mask = clip.mask {
            Picker("Use to", selection: Binding { mask.onlyLook } set: { v in change { $0.mask?.onlyLook = v } }) {
                Text("Cut the picture").tag(false)
                Text("Limit effects and color").tag(true)
            }
            Toggle("Invert", isOn: Binding { mask.invert } set: { v in change { $0.mask?.invert = v } })
            slider("Mask Horizontal", mask.x, 0...1, percent) { $0.mask?.x = $1 }
            slider("Mask Vertical", mask.y, 0...1, percent) { $0.mask?.y = $1 }
            if mask.shape != .line {
                slider("Mask Width", mask.width, 0.02...1.5, percent) { $0.mask?.width = $1 }
                slider("Mask Height", mask.height, 0.02...1.5, percent) { $0.mask?.height = $1 }
            }
            slider("Mask Rotation", mask.rotation, -180...180, { "\(Int($0.rounded()))°" }) { $0.mask?.rotation = $1 }
            slider("Feather", mask.feather, 0...1, percent) { $0.mask?.feather = $1 }
        }
        // Detrás de una capa siempre está el video.
        if editor.project.overlay(clip.id) == nil { background }
    }

    @ViewBuilder private var background: some View {
        Divider()
        SectionTitle("Background")
        Picker("Background", selection: Binding { clip.backdrop.kind } set: { kind in
            let first = editor.project.media.first { $0.origin == nil && $0.id != clip.mediaID }?.id ?? clip.mediaID
            change { $0.backdrop.kind = kind; if kind == .video { $0.backdrop.mediaID = $0.backdrop.mediaID ?? first } }
        }) { ForEach(Backdrop.Kind.allCases) { Text($0.name).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
        if clip.backdrop.kind == .color { picker("Background color", clip.backdrop.color) { $0.backdrop.color = $1 } }
        if clip.backdrop.kind == .video {
            Picker("Video", selection: Binding { clip.backdrop.mediaID } set: { id in change { $0.backdrop.mediaID = id } }) {
                ForEach(editor.project.media.filter { $0.origin == nil }) { Text($0.name).tag(UUID?.some($0.id)) }
            }
        }
        Text("Shows wherever the picture is transparent, cropped, or smaller than the frame.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Velocidad

struct RampSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    // De 0.1× a 8×, en escala logarítmica.
    private static let low = log2(0.1), high = 3.0
    private static func height(_ v: Double) -> Double { min(max((log2(v) - low) / (high - low), 0), 1) }
    private static func speed(_ y: Double) -> Double { exp2(low + y * (high - low)) }

    var body: some View {
        SectionTitle("Speed Ramp")
        LazyVGrid(columns: [GridItem(), GridItem(), GridItem(), GridItem()], spacing: 6) {
            chip("None", clip.ramp == nil) { $0.ramp = nil }
            ForEach(SpeedRamp.allCases) { ramp in
                chip(ramp.name, clip.ramp == ramp.points(for: clip)) { $0.ramp = ramp.points(for: $0) }
            }
        }
        if clip.ramp != nil {
            GraphEditor(points: shown, curve: { x, points in
                var c = clip
                c.speed = 1
                c.ramp = Self.ramp(points, clip)
                return Self.height(c.speed(at: clip.start + Ticks(x * Double(clip.duration))))
            }, guides: [(Self.height(0.25), "25%"), (Self.height(1), "Normal"), (Self.height(4), "4×")]) { points, ended in
                if ended { change { $0.ramp = Self.ramp(points, $0) } }
            }
            .accessibilityLabel("Speed curve")
            Text("Up is faster, down is slower. Click to add a point.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Los puntos del tramo visible, con sus extremos.
    private var shown: [CurvePoint] {
        var c = clip
        c.speed = 1
        let end = clip.start + clip.duration
        let inside = (clip.ramp ?? []).filter { $0.t > clip.start && $0.t < end }.map(\.t)
        return ([clip.start] + inside + [end]).map {
            CurvePoint(Double($0 - clip.start) / Double(clip.duration), Self.height(c.speed(at: $0)))
        }
    }

    private static func ramp(_ points: [CurvePoint], _ clip: TimelineClip) -> [SpeedPoint] {
        points.map { SpeedPoint(t: clip.start + Ticks($0.x * Double(clip.duration)), v: speed($0.y)) }
    }

    private func chip(_ name: String, _ on: Bool, _ set: @escaping (inout TimelineClip) -> Void) -> some View {
        Button { change(nil, set) } label: {
            Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).padding(.vertical, 6).padding(.horizontal, 2)
                .background(on ? Color.brandTeal : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(on ? Color.brandNavy : .white)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Audio

struct AudioSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    private func decibels(_ v: Double) -> String { String(format: "%+.0f dB", v) }

    var body: some View {
        if clip.isFrozen || editor.library.media[clip.mediaID]?.hasAudio == false {
            Text(clip.isFrozen && editor.library.media[clip.mediaID]?.isPhoto != true ? "A freeze frame has no sound." : "This clip has no sound.").foregroundStyle(.secondary)
        } else {
            SectionTitle("Volume")
            slider("Volume", Double(clip.volume), 0...1, percent) { $0.volume = Float($1) }
            slider("Boost", Double(clip.sound.gain), -12...24, decibels) { $0.sound.gain = Float($1) }
            HStack {
                Button(clip.volume == 0 ? "Unmute" : "Mute") { change { $0.volume = $0.volume == 0 ? 1 : 0 } }
                Button("Auto Level") { editor.levelAudio(clip) }.help("Sets a comfortable volume for this clip")
            }
            slider("Fade In", Double(clip.fadeIn) / Double(ticksPerSecond), 0...5, seconds) { $0.fadeIn = Ticks($1 * Double(ticksPerSecond)) }
            slider("Fade Out", Double(clip.fadeOut) / Double(ticksPerSecond), 0...5, seconds) { $0.fadeOut = Ticks($1 * Double(ticksPerSecond)) }
            Divider()
            SectionTitle("Voice")
            if clip.isVoiceOnly {
                Toggle("Voice isolated from noise", isOn: Binding { true } set: { _ in change { $0.voiceOnly = nil } })
            } else {
                Button { editor.isolateVoice(clip) } label: {
                    Label("Isolate Voice", systemImage: "person.wave.2").frame(maxWidth: .infinity)
                }
                .help("Removes wind, traffic, and background noise")
            }
            slider("Voice Clarity", Double(clip.sound.voice), 0...1, percent) { $0.sound.voice = Float($1) }
            if editor.project.overlay(clip.id) == nil {
                Button("Remove Silences") { editor.removeSilences(clip) }.help("Cuts out the pauses in this clip")
            }
            Divider()
            SectionTitle("Tone")
            slider("Bass", Double(clip.sound.bass), -12...12, decibels) { $0.sound.bass = Float($1) }
            slider("Treble", Double(clip.sound.treble), -12...12, decibels) { $0.sound.treble = Float($1) }
            Button("Reset Audio") { change { $0.sound = Sound(); $0.fadeIn = 0; $0.fadeOut = 0; $0.volume = 1; $0.voiceOnly = nil } }
        }
    }

    private func seconds(_ v: Double) -> String { String(format: "%.1f s", v) }
}

// MARK: Monitores

struct ScopeView: View {
    let editor: Editor

    var body: some View {
        if let kind = editor.scope {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Picker("Scope", selection: Binding { kind } set: { editor.scope = $0 }) {
                        ForEach(ScopeKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Spacer()
                    Button { editor.scope = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Hide Scopes")
                }
                ZStack {
                    Color.black
                    if let image = editor.scopeImage { Image(decorative: image, scale: 1).resizable().interpolation(.high) }
                    if kind == .vectorscope {
                        Circle().stroke(.white.opacity(0.2)).padding(6)
                        Path { p in p.move(to: CGPoint(x: 0, y: 75)); p.addLine(to: CGPoint(x: 150, y: 75)); p.move(to: CGPoint(x: 75, y: 0)); p.addLine(to: CGPoint(x: 75, y: 150)) }
                            .stroke(.white.opacity(0.15))
                    }
                }
                .frame(width: kind == .vectorscope ? 150 : 250, height: kind == .vectorscope ? 150 : 120)
                .accessibilityLabel(kind.rawValue)
            }
            .frame(width: 250)
            .padding(8)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
            .padding(10)
        }
    }
}
