import MotianCore
import SwiftUI
import UniformTypeIdentifiers

/// Accesos a las herramientas inteligentes, bajo la biblioteca.
struct SmartPanel: View {
    let editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            if let work = editor.work {
                Text("\(work.label)…").font(.callout)
                if work.progress < 0 { ProgressView().progressViewStyle(.linear) } else { ProgressView(value: min(work.progress, 1)) }
                Button("Cancel", action: editor.cancelWork)
            } else if editor.loading {
                ProgressView().controlSize(.small)
            } else {
                Button { editor.sheet = .movie } label: {
                    Label("Auto Movie", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(editor.project.media.isEmpty || editor.busy)
                .help("Builds a first cut from the best moments of your videos")
                Group {
                    row("Styles", "paintpalette") { editor.sheet = .styles }
                    row("Enhance All", "wand.and.stars") { editor.enhance(nil) }
                    row("Captions", "captions.bubble") { editor.sheet = .captions }
                    row("Remove Silences", "waveform.badge.minus") { editor.removeSilences(nil) }
                }
                .disabled(editor.project.clips.isEmpty || editor.busy)
            }
        }
    }

    private func row(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(name, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

/// Mosaico de estilos con una vista previa del propio video.
struct StyleGrid: View {
    let editor: Editor
    let selected: String?
    let action: (MovieStyle) -> Void

    var body: some View {
        let media = editor.project.clips.first?.mediaID ?? editor.project.media.first?.id
        LazyVGrid(columns: Array(repeating: GridItem(spacing: 12), count: 4), spacing: 12) {
            ForEach(MovieStyle.all) { style in
                Button { action(style) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        ZStack {
                            Color.black
                            if let media, let image = editor.preview(style.previewEffect, of: media) {
                                Image(decorative: image, scale: 1).resizable().scaledToFill()
                                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                            }
                        }
                        .frame(height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(selected == style.id ? Color.brandTeal : .white.opacity(0.12), lineWidth: selected == style.id ? 3 : 1)
                        }
                        Text(style.name).font(.headline).foregroundStyle(selected == style.id ? Color.brandTeal : .primary)
                        Text(style.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == style.id ? .isSelected : [])
                .onAppear { if let media { editor.requestPreview(style.previewEffect, of: media) } }
            }
        }
    }
}

struct MovieSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var style = MovieStyle.all[0]
    @State private var seconds = 30
    @State private var aspect = Aspect.auto
    @State private var title = ""
    @State private var song: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Auto Movie").font(.title2.bold())
            Text("Motian picks the best moments from your library, cuts them to the music, and applies a style. You can edit everything afterward.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            StyleGrid(editor: editor, selected: style.id) {
                style = $0
                aspect = $0.aspect
            }
            Form {
                TextField("Title", text: $title, prompt: Text("Optional"))
                Picker("Length", selection: $seconds) {
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("As long as possible").tag(0)
                }
                Picker("Format", selection: $aspect) { ForEach(Aspect.allCases) { Text($0.name).tag($0) } }
                LabeledContent("Music") {
                    HStack {
                        Text(song?.deletingPathExtension().lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseSong)
                        if song != nil { Button("Remove") { song = nil } }
                    }
                }
            }
            if !editor.project.clips.isEmpty {
                Text("This replaces the current timeline. You can undo it with ⌘Z.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Movie") {
                    dismiss()
                    editor.makeMovie(style: style, seconds: seconds == 0 ? nil : seconds, aspect: aspect, title: title, song: song)
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 680)
        .onAppear { song = editor.project.music.first(where: \.isSong).map { URL(fileURLWithPath: $0.file.path) } }
    }

    private func chooseSong() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK { song = panel.url }
    }
}

struct StyleSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Styles").font(.title2.bold())
            Text("Changes the effects, transitions, and text style of the whole project. Your cuts, color adjustments, and sound stay the same.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            StyleGrid(editor: editor, selected: nil) {
                editor.applyStyle($0)
                dismiss()
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 680)
    }
}

struct CaptionSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var languages: [Locale] = []
    @State private var source = Captions.Source.speech
    @AppStorage("captionLanguage") private var language = ""
    @AppStorage("captionStyle") private var style = CaptionStyle.highlight

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Captions").font(.title2.bold())
            Text("Motian listens to your clips and writes the captions. This happens on your Mac; the first time you use a language, macOS may need to download it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if editor.project.music.contains(where: \.isSong) {
                Picker("Listen to", selection: $source) { ForEach(Captions.Source.allCases) { Text($0.name).tag($0) } }
                if source == .lyrics {
                    Text("Sung words are hard to recognize, so some may be missing or wrong. You can edit them afterward.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker("Spoken language", selection: $language) {
                ForEach(languages, id: \.identifier) { l in
                    Text(Locale(identifier: "en").localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                }
            }
            Text("Style")
            CaptionStyleGrid { $0 == style } pick: { style = $0 }
            if editor.hasCaptions {
                Text("This replaces the captions you already have.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Captions") {
                    dismiss()
                    editor.makeCaptions(language: Locale(identifier: language), style: style, source: source)
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(!languages.contains { $0.identifier == language })
            }
        }
        .padding(22)
        .frame(width: 440)
        .task {
            languages = await Captions.languages()
            guard !languages.contains(where: { $0.identifier == language }) else { return }
            let mine = languages.first { $0.identifier == Locale.current.identifier }
                ?? languages.first { $0.language.languageCode == Locale.current.language.languageCode }
            language = (mine ?? languages.first { $0.identifier.hasPrefix("en") } ?? languages.first)?.identifier ?? ""
        }
    }
}
