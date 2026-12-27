import MotianCore
import SwiftUI

/// Sobre el video: marco para mover y agrandar con el ratón lo elegido, y elección de qué seguir.
struct ViewerOverlay: View {
    let editor: Editor
    @State private var begin: (x: Double, y: Double, size: Double)?

    private struct Item { var center: CGPoint, size: CGSize, rotation: Double, values: (x: Double, y: Double, size: Double) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
            if let canvas = Render.canvasSize(editor.project, editor.library) {
                let k = min(geo.size.width / canvas.width, geo.size.height / canvas.height)
                let screen = CGRect(x: (geo.size.width - canvas.width * k) / 2, y: (geo.size.height - canvas.height * k) / 2,
                                    width: canvas.width * k, height: canvas.height * k)
                if editor.picking != nil {
                    Color.black.opacity(0.25).contentShape(Rectangle())
                        .pointerStyle(.rectSelection)
                        .onTapGesture { p in
                            editor.pick(CGPoint(x: (p.x - screen.minX) / screen.width, y: (p.y - screen.minY) / screen.height))
                        }
                        .overlay(alignment: .top) {
                            HStack {
                                Text("Click the person, pet, or object to follow")
                                Button("Cancel") { editor.picking = nil }
                            }
                            .padding(10).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8)).padding(12)
                        }
                } else if !editor.busy, !editor.playing, let item = item(canvas, k) { frame(item, screen) }
            }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(.named("viewer"))
        }
    }

    private func item(_ canvas: CGSize, _ k: CGFloat) -> Item? {
        let now = editor.playhead
        if let t = editor.selectedTitle {
            guard now >= t.at, now < t.at + t.duration, let size = Render.size(of: t, editor.project, editor.library) else { return nil }
            let s = Render.shift(t.follow, editor.project, editor.library, at: now)
            return Item(center: CGPoint(x: t.x + s.x, y: t.y + s.y), size: CGSize(width: size.width * k * s.scale, height: size.height * k * s.scale),
                        rotation: 0, values: (t.x, t.y, t.size))
        }
        guard let o = editor.selectedOverlay, let p = editor.project.placed(o.id), now >= p.start, now < p.end,
              let m = editor.library.media[o.clip.mediaID] else { return nil }
        let place = o.clip.place(at: p.keyTime(at: now)), s = Render.shift(o.follow, editor.project, editor.library, at: now)
        let fit = min(canvas.width / m.size.width, canvas.height / m.size.height) * place.scale * s.scale * k
        let size = o.clip.fill ? CGSize(width: canvas.width * place.scale * s.scale * k, height: canvas.height * place.scale * s.scale * k)
            : CGSize(width: m.size.width * fit, height: m.size.height * fit)
        return Item(center: CGPoint(x: 0.5 + place.x + s.x, y: 0.5 + place.y + s.y), size: size, rotation: place.rotation, values: (place.x, place.y, place.scale))
    }

    private func frame(_ item: Item, _ screen: CGRect) -> some View {
        let center = CGPoint(x: screen.minX + item.center.x * screen.width, y: screen.minY + item.center.y * screen.height)
        return ZStack(alignment: .bottomTrailing) {
            Rectangle().fill(.white.opacity(0.001))
                .overlay { Rectangle().strokeBorder(Color.brandTeal, lineWidth: 2) }
                .contentShape(Rectangle())
                .pointerStyle(.grabIdle)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { v in
                    let from = begin ?? item.values
                    begin = from
                    var x = from.x + v.translation.width / screen.width, y = from.y + v.translation.height / screen.height
                    // Se pega al centro del video.
                    let middle = editor.selectedTitle == nil ? 0.0 : 0.5
                    if abs(x - middle) < 0.012 { x = middle }
                    if abs(y - middle) < 0.012 { y = middle }
                    editor.place(x: x, y: y, size: nil)
                }.onEnded { _ in done() })
            Circle().fill(Color.brandTeal).overlay { Circle().stroke(.white, lineWidth: 1.5) }.frame(width: 14, height: 14)
                .contentShape(Circle().inset(by: -6))
                .pointerStyle(.frameResize(position: .bottomTrailing))
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer")).onChanged { v in
                    let from = begin ?? item.values
                    begin = from
                    let a = hypot(v.startLocation.x - center.x, v.startLocation.y - center.y), b = hypot(v.location.x - center.x, v.location.y - center.y)
                    editor.place(x: nil, y: nil, size: from.size * b / max(a, 4))
                }.onEnded { _ in done() })
                .offset(x: 7, y: 7)
                .accessibilityLabel("Resize")
        }
        .frame(width: max(item.size.width, 12), height: max(item.size.height, 12))
        .rotationEffect(.degrees(item.rotation))
        .position(center)
    }

    private func done() {
        begin = nil
        editor.endGesture()
    }
}

/// Botones para pegar un texto o una capa a algo que se mueve en el video.
struct FollowSection: View {
    let editor: Editor
    let id: UUID
    let follow: Follow?

    var body: some View {
        Text("Follow").font(.headline)
        if let follow {
            Label("Moves with what you picked", systemImage: "checkmark.circle.fill").foregroundStyle(Color.brandTeal)
            Toggle("Grow and shrink with it", isOn: Binding { follow.resize } set: { v in editor.setFollow(id) { $0?.resize = v } })
            HStack {
                Button("Pick Again") { editor.startPicking(id) }
                Button("Stop Following") { editor.setFollow(id) { $0 = nil } }
            }
        } else {
            Button { editor.startPicking(id) } label: {
                Label("Follow Something…", systemImage: "scope").frame(maxWidth: .infinity)
            }
            Text("Click a person, pet, or object in the picture and this moves with it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
