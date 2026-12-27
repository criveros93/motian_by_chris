import MotianCore
import SwiftUI

struct ContentView: View {
    let editor: Editor

    var body: some View {
        VSplitView {
            HStack(spacing: 0) {
                LibraryView(editor: editor).frame(width: 240)
                ZStack {
                    Color.black
                    if editor.project.clips.isEmpty {
                        Button("Import Videos or Photos…", action: editor.chooseMedia).controlSize(.large)
                            .disabled(editor.busy)
                    } else {
                        PlayerView(player: editor.player)
                        ViewerOverlay(editor: editor)
                        if let r = editor.recording { RecordingBadge(started: r.at, editor: editor) }
                        ScopeView(editor: editor).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                }
                .frame(minWidth: 320)
                InspectorView(editor: editor).frame(width: 320)
            }
            .frame(minHeight: 450)
            TimelineView(editor: editor).frame(minHeight: 225, idealHeight: 270, maxHeight: 520)
        }
        .frame(minWidth: 1120, minHeight: 730)
        .background(Color.brandNavy)
        .tint(.brandTeal)
        .preferredColorScheme(.dark)
        .navigationTitle(editor.title)
        .sheet(item: Bindable(editor).sheet) { sheet in
            Group {
                switch sheet {
                case .movie: MovieSheet(editor: editor)
                case .styles: StyleSheet(editor: editor)
                case .captions: CaptionSheet(editor: editor)
                }
            }
            .preferredColorScheme(.dark).tint(.brandTeal)
        }
        .alert("Motian", isPresented: Binding { editor.problem != nil } set: { if !$0 { editor.problem = nil } }) {
            Button("OK") {}
        } message: { Text(editor.problem ?? "") }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !editor.busy, !files.isEmpty else { return false }
            editor.open(files)
            return true
        }
        .task {
            NSApp.activate()
            editor.start()
        }
    }
}

/// SwiftUI (`onOpenURL`) solo entrega uno de los archivos abiertos desde Finder; AppKit, todos.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let editor = Editor()
    func application(_ application: NSApplication, open urls: [URL]) { editor.open(urls) }

    /// Teclas sin ⌘. Como atajos de menú robarían los espacios y borrados al escribir un texto.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [editor] event in
            MainActor.assumeIsolated {
                guard let window = event.window, window === NSApp.mainWindow, window.attachedSheet == nil,
                      !(window.firstResponder is NSText),
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                else { return event }
                switch event.keyCode {
                case 49: if !event.isARepeat { editor.togglePlay() }
                case 53: if editor.picking != nil { editor.picking = nil } else { return event }
                case 51, 117: editor.deleteSelection()
                case 123: editor.step(-1)
                case 124: editor.step(1)
                default: return event
                }
                return nil
            }
        }
    }
}

@main
struct MotianApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var editor: Editor { delegate.editor }

    var body: some Scene {
        Window("Motian by Chris", id: "main") { ContentView(editor: editor) }
            .defaultSize(width: 1360, height: 860)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("New Project", action: editor.newProject).keyboardShortcut("n")
                    Button("Open Project…", action: editor.chooseProject).keyboardShortcut("o")
                    Button("Import Videos or Photos…", action: editor.chooseMedia).keyboardShortcut("i")
                }
                CommandGroup(replacing: .saveItem) {
                    Button("Save") { editor.save() }.keyboardShortcut("s")
                    Button("Save As…") { editor.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                    Button("Export…", action: editor.export).keyboardShortcut("e")
                        .disabled(editor.project.clips.isEmpty || editor.busy)
                }
                CommandGroup(replacing: .undoRedo) {
                    Button("Undo", action: editor.undo).keyboardShortcut("z").disabled(!editor.canUndo)
                    Button("Redo", action: editor.redo).keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(!editor.canRedo)
                }
                CommandGroup(after: .toolbar) {
                    Button(editor.scope == nil ? "Show Scopes" : "Hide Scopes") { editor.scope = editor.scope == nil ? .waveform : nil }
                        .keyboardShortcut("s", modifiers: [.command, .option])
                }
                CommandMenu("Smart") {
                    Button("Auto Movie…") { editor.sheet = .movie }.keyboardShortcut("a", modifiers: [.command, .option])
                        .disabled(editor.project.media.isEmpty || editor.busy)
                    Group {
                        Button("Styles…") { editor.sheet = .styles }
                        Button("Auto Enhance All Clips") { editor.enhance(nil) }
                        Button("Captions…") { editor.sheet = .captions }
                        Button("Remove Captions", action: editor.removeCaptions).disabled(!editor.hasCaptions)
                        Button("Remove Silences from All Clips") { editor.removeSilences(nil) }
                        Button("Auto Level All Clips") { editor.levelAudio(nil) }
                    }
                    .disabled(editor.project.clips.isEmpty || editor.busy)
                }
                CommandMenu("Clip") {
                    Button("Play/Pause", action: editor.togglePlay)
                    Button("Previous Frame") { editor.step(-1) }
                    Button("Next Frame") { editor.step(1) }
                    Divider()
                    Button("Add Text", action: editor.addTitle).keyboardShortcut("t")
                        .disabled(editor.project.clips.isEmpty || editor.busy)
                    Button("Add Layer…", action: editor.chooseLayer).keyboardShortcut("l", modifiers: [.command, .shift])
                        .disabled(editor.project.clips.isEmpty || editor.busy)
                    Button(editor.recording == nil ? "Record Voice" : "Stop Recording", action: editor.toggleRecording)
                        .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(editor.project.clips.isEmpty || editor.busy && editor.recording == nil)
                    Button("Add Music…", action: editor.chooseMusic).keyboardShortcut("m", modifiers: [.command, .shift])
                        .disabled(editor.busy)
                    Divider()
                    Button("Split at Playhead", action: editor.split).keyboardShortcut("b")
                    Button("Freeze Frame", action: editor.freezeFrame).keyboardShortcut("f", modifiers: [.command, .option])
                        .disabled(editor.project.clips.isEmpty || editor.busy)
                    Button("Reverse") { if let clip = editor.current { editor.reverse(clip) } }.keyboardShortcut("r", modifiers: [.command, .option])
                        .disabled(editor.current == nil || editor.busy)
                    Button("Add or Remove Keyframe") { if let clip = editor.current { editor.toggleKey(clip) } }
                        .keyboardShortcut("k", modifiers: [.command, .option]).disabled(editor.current == nil || editor.busy)
                    Divider()
                    Button("Duplicate", action: editor.duplicateSelection).keyboardShortcut("d")
                        .disabled(editor.selection == nil)
                    Button("Delete", action: editor.deleteSelection)
                        .disabled(editor.selection == nil)
                }
            }
    }
}
