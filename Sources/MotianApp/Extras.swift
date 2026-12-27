import MotianCore
import SwiftUI

extension TitleStyle {
    /// Letra parecida a la del estilo, para mostrarla en los botones.
    func sample(_ k: CGFloat = 1) -> Font {
        switch self {
        case .clean: .system(size: 24 * k, weight: .semibold)
        case .cinema: .system(size: 20 * k, weight: .light)
        case .impact: .system(size: 28 * k, weight: .black)
        case .subtitle: .system(size: 16 * k, weight: .medium)
        case .neon: .custom("AvenirNext-Bold", size: 24 * k)
        case .elegant: .custom("Didot-Italic", size: 26 * k)
        case .typewriter: .custom("AmericanTypewriter", size: 22 * k)
        case .retro: .custom("Futura-CondensedExtraBold", size: 28 * k)
        }
    }
}

struct CaptionStyleGrid: View {
    let selected: (CaptionStyle) -> Bool
    let pick: (CaptionStyle) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(spacing: 8), count: 4), spacing: 6) {
            ForEach(CaptionStyle.allCases) { style in
                Tile(name: style.name, selected: selected(style)) { pick(style) } content: { sample(style) }
            }
        }
    }

    private func sample(_ style: CaptionStyle) -> some View {
        let r = style.recipe, font = r.style.sample(0.58)
        return HStack(spacing: 3) {
            if r.effect != .single { Text("Hey").foregroundStyle(r.effect == .fill ? r.accent.color : r.color.color) }
            Text(r.effect == .single ? "One" : "you")
                .foregroundStyle(r.effect == .color ? r.accent.color : r.color.color)
                .padding(.horizontal, r.effect == .box ? 3 : 0)
                .background(r.effect == .box ? r.accent.color : .clear, in: RoundedRectangle(cornerRadius: 3))
        }
        .font(font).lineLimit(1).minimumScaleFactor(0.6)
    }
}

// MARK: Capas

struct LayerSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    var body: some View {
        SectionTitle("Place")
        LazyVGrid(columns: Array(repeating: GridItem(spacing: 6), count: 4), spacing: 6) {
            ForEach(LayerSpot.allCases) { spot in
                Button { put(spot) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: spot.symbol).font(.system(size: 17)).frame(height: 18)
                        Text(spot.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        Text("You can also drag it in the picture. Pull the corner to resize. Use Motion to rotate, fade, or animate it.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        SectionTitle("Order")
        HStack {
            Button("Bring Forward") { editor.edit { $0.reorderOverlay(clip.id, forward: true) } }
            Button("Send Backward") { editor.edit { $0.reorderOverlay(clip.id, forward: false) } }
        }
        Button("Move to Main Video") { editor.edit { $0.lower(clip.id) } }
            .help("Makes this a regular clip, joined with the others")
        Divider()
        FollowSection(editor: editor, id: clip.id, follow: editor.selectedOverlay?.follow)
        Divider()
        Button("Delete Layer", role: .destructive, action: editor.deleteSelection)
    }

    private func put(_ spot: LayerSpot) {
        guard let size = editor.library.media[clip.mediaID]?.size, let canvas = Render.canvasSize(editor.project, editor.library) else { return }
        change { c in
            let old = c.place(at: c.start)
            c.keys = []
            c.place = spot.place(size, canvas: canvas)
            (c.place.rotation, c.place.opacity) = (old.rotation, c.place.opacity)
        }
    }
}

// MARK: Quitar el fondo

struct SubjectSection: ClipSection {
    let editor: Editor
    let clip: TimelineClip

    var body: some View {
        SectionTitle("Remove Background")
        if clip.isCut, let cut = clip.cutout {
            Picker("Look for", selection: Binding { cut.target } set: { editor.cutOut(clip, $0) }) {
                ForEach(Cutout.Target.allCases) { Text($0.name).tag($0) }
            }
            Picker("Use to", selection: Binding { cut.onlyLook } set: { v in change { $0.cutout?.onlyLook = v } }) {
                Text("Remove the background").tag(false)
                Text("Limit effects and color").tag(true)
            }
            Toggle(cut.onlyLook ? "Apply to the background instead" : "Keep the background instead",
                   isOn: Binding { cut.invert } set: { v in change { $0.cutout?.invert = v } })
            slider("Edge Smoothness", cut.softness, 0...1, percent) { $0.cutout?.softness = $1 }
            slider("Grow or Shrink", cut.shift, -1...1, percent) { $0.cutout?.shift = $1 }
            Button("Turn Off") { change { $0.cutout = nil } }
        } else {
            Button { editor.cutOut(clip, clip.cutout?.target ?? .auto) } label: {
                Label(clip.cutout == nil ? "Remove Background" : "Update for This Clip's New Length", systemImage: "person.and.background.dotted")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Text("Works with people, pets, and objects. No green screen needed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Galerías

struct StickerPicker: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Sticker.all, id: \.0) { group, items in
                    Text(group).font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(spacing: 4), count: 8), spacing: 4) {
                        ForEach(items, id: \.self) { emoji in
                            Button {
                                dismiss()
                                editor.addSticker(emoji)
                            } label: { Text(emoji).font(.system(size: 26)).frame(width: 38, height: 38).contentShape(Rectangle()) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 370, height: 380)
    }
}

struct SoundPicker: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sound Effects").font(.headline)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(SoundEffect.allCases) { effect in
                        HStack {
                            Button { editor.listen(to: effect) } label: {
                                Label(effect.name, systemImage: effect.symbol).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("Click to listen")
                            Button("Add") {
                                dismiss()
                                editor.add(effect)
                            }
                            .accessibilityLabel("Add \(effect.name)")
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(.trailing, 10)
            }
            Divider()
            Button("Choose a Sound File…") {
                dismiss()
                editor.chooseSound()
            }
            .frame(maxWidth: .infinity)
        }
        .padding(14)
        .frame(width: 270, height: 400)
    }
}
