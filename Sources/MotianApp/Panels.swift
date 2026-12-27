import AVKit
import MotianCore
import SwiftUI

extension Color {
    static let brandNavy = Color(red: 16 / 255, green: 27 / 255, blue: 43 / 255)
    static let brandTeal = Color(red: 37 / 255, green: 197 / 255, blue: 181 / 255)
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

struct LogoMark: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 46, height: 46).accessibilityHidden(true)
    }
}

struct LibraryView: View {
    let editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                LogoMark()
                Text("Motian").font(.system(size: 24, weight: .semibold, design: .rounded))
            }
            HStack {
                Text("Library").font(.headline)
                Spacer()
                Button("Import…", action: editor.chooseMedia).disabled(editor.busy)
            }
            if editor.project.media.isEmpty {
                Text("Import your videos and photos, and drag them to the timeline.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(editor.project.media.filter { $0.origin == nil && !$0.isSticker }) { ref in row(ref) }
                }
            }
            SmartPanel(editor: editor)
        }
        .padding(14)
    }

    private func row(_ ref: MediaRef) -> some View {
        let m = editor.library.media[ref.id]
        let seconds = ref.duration / ticksPerSecond
        return HStack(spacing: 10) {
            ZStack {
                Color.black
                if let image = editor.strips[ref.id]?.first {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                }
            }
            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.name).lineLimit(1).truncationMode(.middle)
                Text(ref.isPhoto ? "Photo" : String(format: "%d:%02d", seconds / 60, seconds % 60) + " · \(m?.kind.name ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { editor.addToTimeline(ref.id) } label: { Image(systemName: "plus.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(Color.brandTeal).font(.title3)
                .help("Add to End").accessibilityLabel("Add \(ref.name) to End")
        }
        .padding(6)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .draggable(URL(string: "motian-media://\(ref.id.uuidString)")!)
        .help(m.map { $0.isPhoto ? "\(Int($0.size.width))×\(Int($0.size.height))" : "\($0.codec) · \(Int($0.size.width))×\(Int($0.size.height)) · \(Int($0.fps.rounded())) fps" } ?? "")
        .contextMenu {
            Button("Add to End") { editor.addToTimeline(ref.id) }
            Button("Add as Layer at Playhead") { editor.addLayer(ref.id) }.disabled(editor.project.clips.isEmpty)
            Divider()
            Button("Remove from Project") { editor.edit { $0.removeMedia(ref.id) } }
        }
        .disabled(editor.busy)
    }
}


/// Aviso de que el micrófono está grabando.
struct RecordingBadge: View {
    let started: Ticks
    let editor: Editor

    var body: some View {
        let s = max(0, editor.playhead - started) / ticksPerSecond
        HStack(spacing: 10) {
            Circle().fill(.red).frame(width: 12, height: 12)
            Text(String(format: "Recording %d:%02d", s / 60, s % 60)).monospacedDigit()
            Button("Stop", action: editor.stopRecording).buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(10).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8))
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
