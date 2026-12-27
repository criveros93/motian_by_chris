import AVFoundation
import Metal
import MetalPerformanceShaders
import simd

struct LayerUniform {
    var row0 = SIMD4<Float>(), row1 = SIMD4<Float>()
    var source = SIMD4<Float>(), canvas = SIMD4<Float>(), info = SIMD4<Float>()
}

/// Un video de fondo, repetido hasta cubrir el clip.
struct BackdropVideo {
    let trackID: CMPersistentTrackID
    let kind: ColorKind
    let orientedToSource: CGAffineTransform
    let mediaSize: CGSize
    var photo: Photo?
}

struct LayerSpec {
    let trackID: CMPersistentTrackID
    var echoes: [CMPersistentTrackID] = []
    let recipe: [Float]
    let kind: ColorKind
    let orientedToSource: CGAffineTransform
    let mediaSize: CGSize
    let canvas: CGSize
    let placed: Placed
    var steady: SteadyPath?
    var lut: LUTTexture?
    var curves: [SIMD4<Float>]?
    var behind: BackdropVideo?
    var photo: Photo?
    var matte: CMPersistentTrackID?
    var isOverlay = false
    var follower: Follower?

    var clip: TimelineClip { placed.clip }
    var start: Ticks { placed.start }
    var length: Ticks { placed.length }
    var trackIDs: [CMPersistentTrackID] { [trackID] + echoes + (behind.map { [$0.trackID] } ?? []) + (matte.map { [$0] } ?? []) }

    static func fit(_ size: CGSize, _ canvas: CGSize, fill: Bool, focus: CGPoint? = nil) -> CGAffineTransform {
        let sx = canvas.width / size.width, sy = canvas.height / size.height, s = fill ? max(sx, sy) : min(sx, sy)
        let spare = CGSize(width: canvas.width - size.width * s, height: canvas.height - size.height * s)
        var x = spare.width / 2, y = spare.height / 2
        if fill, let f = focus {
            x = min(0, max(spare.width, canvas.width / 2 - f.x * size.width * s))
            y = min(0, max(spare.height, canvas.height / 2 - f.y * size.height * s))
        }
        return CGAffineTransform(a: 1 / s, b: 0, c: 0, d: 1 / s, tx: -x / s, ty: -y / s)
    }

    /// Del lienzo al original: posición, encuadre (siguiendo al sujeto), giro del video y estabilización.
    func canvasToSource(at local: Ticks, place: CGAffineTransform, fill: Bool) -> CGAffineTransform {
        let t = clip.start + placed.map.source(at: local)
        let focus = clip.focus.flatMap { $0.isEmpty ? nil : FocusPoint.at(t, in: $0) }
        let base = place.concatenating(Self.fit(mediaSize, canvas, fill: fill, focus: focus)).concatenating(orientedToSource)
        return steady.map { base.concatenating($0.correction(at: t, between: clip.isSmooth)) } ?? base
    }

    var needsGlow: Bool {
        [FX.halation, .bloom, .soft, .flare, .rays].contains { recipe[$0.rawValue] > 0 }
    }
    /// Solo los movimientos de cámara: para la imagen "natural" fuera de una máscara.
    var plainRecipe: [Float] {
        FX.allCases.map { FX.camera.contains($0) ? recipe[$0.rawValue] : 0 }
    }
    /// Si algo puede dejar ver lo que hay detrás.
    var isLayered: Bool {
        isOverlay || photo?.hasAlpha == true || matte != nil || clip.chroma != nil || clip.mask != nil || clip.backdrop.kind != .black || !clip.keys.isEmpty || clip.place != Place()
    }
}

final class SegmentInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let layers: [LayerSpec]         // dos durante una transición
    let overlays: [LayerSpec]       // de abajo hacia arriba
    let transition: TransitionKind
    let titles: [TitleSpec]
    let canvas: CGSize              // todo se calcula en este tamaño, aunque se pida otro
    let start: Ticks, length: Ticks // la transición completa, aunque el tramo sea una parte
    var sharp = false               // al exportar más pequeño: dibujar en grande y reducir al final
    let live: Bool                  // es el reproductor: alimenta los monitores

    init(range: Range<Ticks>, start: Ticks, length: Ticks, canvas: CGSize, layers: [LayerSpec], overlays: [LayerSpec],
         transition: TransitionKind, titles: [TitleSpec], live: Bool) {
        self.live = live
        self.canvas = canvas
        self.overlays = overlays
        timeRange = CMTimeRange(start: CMTime(ticks: range.lowerBound), duration: CMTime(ticks: range.upperBound - range.lowerBound))
        self.start = start
        self.length = length
        self.layers = layers
        self.transition = transition
        self.titles = titles.filter { $0.title.at < range.upperBound && $0.title.at + $0.title.duration > range.lowerBound }
        requiredSourceTrackIDs = (layers + overlays).flatMap(\.trackIDs).map { NSNumber(value: $0) }
    }

    func sharpened() -> SegmentInstruction {
        let from = timeRange.start.ticks
        let copy = SegmentInstruction(range: from..<timeRange.end.ticks, start: start, length: length, canvas: canvas, layers: layers,
                                      overlays: overlays, transition: transition, titles: titles, live: live)
        copy.sharp = true
        return copy
    }
}

struct Renderer: @unchecked Sendable {
    let queue: MTLCommandQueue
    private let pipelines: [String: MTLComputePipelineState]

    static let shared = Result { () throws -> Renderer in
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
        else { throw MotianError.message("No Metal-compatible GPU found") }
        let library = try device.makeLibrary(source: shaderSource, options: nil)
        var pipelines: [String: MTLComputePipelineState] = [:]
        for name in library.functionNames {
            pipelines[name] = try device.makeComputePipelineState(function: library.makeFunction(name: name)!)
        }
        return Renderer(queue: queue, pipelines: pipelines)
    }

    func run(_ name: String, _ cmd: MTLCommandBuffer, _ textures: [MTLTexture?], size: (Int, Int),
             _ setup: (MTLComputeCommandEncoder) -> Void = { _ in }) throws {
        guard let enc = cmd.makeComputeCommandEncoder(), let pipeline = pipelines[name]
        else { throw MotianError.message("The GPU didn't respond") }
        enc.setComputePipelineState(pipeline)
        for (i, t) in textures.enumerated() { if let t { enc.setTexture(t, index: i) } }
        setup(enc)
        enc.dispatchThreadgroups(MTLSize(width: (size.0 + 15) / 16, height: (size.1 + 15) / 16, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
    }
}

/// Texturas de Metal sobre los cuadros de video.
final class TextureSource {
    private var cache: CVMetalTextureCache?

    init(_ device: MTLDevice) { CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) }

    /// El CVMetalTexture debe seguir vivo hasta que termine la GPU.
    func make(_ buffer: CVPixelBuffer, plane: Int = 0, _ format: MTLPixelFormat,
              write: Bool = false) throws -> (CVMetalTexture, MTLTexture) {
        let planar = CVPixelBufferIsPlanar(buffer)
        let w = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let h = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        let usage: MTLTextureUsage = write ? [.shaderRead, .shaderWrite] : .shaderRead
        var result: CVMetalTexture?
        guard let cache else { throw MotianError.message("Texture cache unavailable") }
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary, format, w, h, plane, &result)
        guard let result, let texture = CVMetalTextureGetTexture(result)
        else { throw MotianError.message("Couldn't create the texture") }
        return (result, texture)
    }
}

/// Único camino de render: lo usan la vista previa y la exportación.
public final class LookCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Solo para diagnóstico: recibe cada cuadro de origen antes de procesarlo.
    public nonisolated(unsafe) static var sourceProbe: ((CVPixelBuffer?) -> Void)?

    /// Monitores de color: recibe los cuadros del reproductor, ya terminados.
    public nonisolated(unsafe) static var monitor: ((ScopeFrame, Ticks) -> Void)?
    private nonisolated(unsafe) static var lastMonitored = DispatchTime(uptimeNanoseconds: 0)

    public let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    public let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    // Recibir los cuadros Log/HDR intactos, sin conversión previa del sistema.
    public let supportsWideColorSourceFrames = true
    public let supportsHDRSourceFrames = true

    private var textures: TextureSource?
    private let lock = NSLock()
    private var pool: [MTLTexture] = []

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        do { try render(request) } catch { request.finish(with: error) }
    }

    private func borrow(_ w: Int, _ h: Int, _ device: MTLDevice) throws -> MTLTexture {
        let hit: MTLTexture? = lock.withLock {
            pool.firstIndex { $0.width == w && $0.height == h }.map { pool.remove(at: $0) }
        }
        if let hit { return hit }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw MotianError.message("Not enough GPU memory") }
        return t
    }

    private func giveBack(_ used: [MTLTexture]) {
        lock.withLock {
            pool += used
            if pool.count > 32 { pool.removeFirst(pool.count - 32) }
        }
    }

    private func render(_ request: AVAsynchronousVideoCompositionRequest) throws {
        let gpu = try Renderer.shared.get(), device = gpu.queue.device
        guard let ins = request.videoCompositionInstruction as? SegmentInstruction,
              let dst = request.renderContext.newPixelBuffer(), let cmd = gpu.queue.makeCommandBuffer()
        else { throw MotianError.message("Couldn't prepare the frame") }
        let source = textures ?? TextureSource(device)
        textures = source

        let now = request.compositionTime.ticks
        let canvas = ins.canvas
        var w = CVPixelBufferGetWidth(dst), h = CVPixelBufferGetHeight(dst)
        let shrink = ins.sharp && canvas.width > CGFloat(w) * 1.05
        if shrink { (w, h) = (Int(canvas.width), Int(canvas.height)) }
        // La vista previa puede pedir un tamaño reducido: todo se calcula en píxeles del lienzo.
        let scale = SIMD2(Float(canvas.width) / Float(w), Float(canvas.height) / Float(h))
        let (outRef, screen) = try source.make(dst, .rgba16Float, write: true)
        var keep: [Any] = [outRef]
        var borrowed: [MTLTexture] = []
        var out = screen
        if shrink {
            out = try borrow(w, h, device)
            borrowed.append(out)
        }

        func texture(_ w: Int, _ h: Int) throws -> MTLTexture {
            let t = try borrow(w, h, device)
            borrowed.append(t)
            return t
        }
        let w4 = max(w / 4, 8), h4 = max(h / 4, 8)
        var blank: MTLTexture?      // relleno para los efectos que no usan brillo
        func black() throws -> MTLTexture {
            if let blank { return blank }
            let t = try texture(8, 8)
            try gpu.run("black", cmd, [t], size: (8, 8))
            blank = t
            return t
        }

        /// Un cuadro del original, con su color y encuadre, sobre `target`.
        func shade(_ frame: CVPixelBuffer, photo: Photo? = nil, kind: ColorKind, recipe: [Float], matrix m: CGAffineTransform, extra: ExtraUniform,
                   curves: [SIMD4<Float>]?, lut: LUTTexture?, local: Ticks, length: Ticks, glowing: Bool,
                   overlay: Float? = nil, matte: MTLTexture? = nil, into target: MTLTexture) throws {
            let y: MTLTexture, c: MTLTexture
            if let photo { (y, c) = (photo.texture, photo.texture) } else {
                let (yRef, luma) = try source.make(frame, plane: 0, .r16Unorm), (cRef, color) = try source.make(frame, plane: 1, .rg16Unorm)
                keep += [yRef, cRef, frame]
                (y, c) = (luma, color)
            }
            var u = LayerUniform(), x = extra
            u.row0 = SIMD4(Float(m.a), Float(m.c), Float(m.tx), 0)
            u.row1 = SIMD4(Float(m.b), Float(m.d), Float(m.ty), 0)
            // Cuántos píxeles del original caen en uno de salida: al reducir mucho hay que promediarlos.
            u.row0.w = Float(hypot(m.a, m.b)) * Float(canvas.width) / Float(target.width) / (overlay ?? 1)
            u.source = SIMD4(photo.map { Float($0.size.width) } ?? Float(CVPixelBufferGetWidth(frame)), photo.map { Float($0.size.height) } ?? Float(CVPixelBufferGetHeight(frame)),
                             Float(canvas.width) / Float(target.width), Float(canvas.height) / Float(target.height))
            u.canvas = SIMD4(Float(canvas.width), Float(canvas.height), Float(now) / Float(ticksPerSecond),
                             Float(local) / Float(ticksPerSecond))
            u.info = SIMD4(Float(local) / Float(length), Float(kind.rawValue), photo == nil ? 0 : 1, overlay == nil ? 0 : 1)
            if let lut {
                x.lutMin = SIMD4(lut.low, Float(lut.size))
                x.lutMax = SIMD4(lut.high, x.lutMax.w)
            } else { x.lutMax.w = 0 }
            x.flags.z = curves == nil ? 0 : 1
            let bind = { (enc: MTLComputeCommandEncoder) in
                enc.setBytes(&u, length: MemoryLayout<LayerUniform>.stride, index: 0)
                enc.setBytes(recipe, length: recipe.count * MemoryLayout<Float>.stride, index: 1)
                enc.setBytes(&x, length: MemoryLayout<ExtraUniform>.stride, index: 2)
                let table = curves ?? [SIMD4<Float>()]
                enc.setBytes(table, length: table.count * 16, index: 3)
            }
            var glow = try black()
            if glowing {
                let gw = max(Int(canvas.width) / 4, 8), gh = max(Int(canvas.height) / 4, 8), raw = try texture(gw, gh)
                try gpu.run("glowSource", cmd, [y, c, raw], size: (gw, gh), bind)
                glow = try texture(gw, gh)
                let blur = MPSImageGaussianBlur(device: device, sigma: 6 * Float(min(canvas.width, canvas.height)) / 1080)
                blur.edgeMode = .clamp
                blur.encode(commandBuffer: cmd, sourceTexture: raw, destinationTexture: glow)
            }
            try gpu.run("shade", cmd, [y, c, target, glow, lut?.texture, matte], size: (target.width, target.height), bind)
        }

        /// Un clip completo: imagen, estela, máscara y lo que se ve detrás.
        func draw(_ layer: LayerSpec, at now: Ticks, into target: MTLTexture, scale: SIMD2<Float>) throws {
            let frame = request.sourceFrame(byTrackID: layer.trackID)
            Self.sourceProbe?(frame)
            guard let frame else {      // un hueco en el original no debe detener la reproducción
                if layer.isOverlay { return }
                try gpu.run("black", cmd, [target], size: (w, h))
                return
            }
            let clip = layer.clip, local = now - layer.start
            var place = clip.place(at: layer.placed.keyTime(at: now))
            if let s = layer.follower?.shift(at: now) {
                place.x += s.x
                place.y += s.y
                place.scale *= s.scale
            }
            let inverse = place.inverse(canvas)
            // Una capa es un lienzo pequeño: sus efectos se calculan dentro de ella y luego se coloca.
            let matrix = layer.canvasToSource(at: local, place: layer.isOverlay ? .identity : inverse, fill: clip.fill)
            let lookMask = clip.mask.flatMap { $0.onlyLook ? $0 : nil }
            var matte: MTLTexture?
            if let id = layer.matte, let f = request.sourceFrame(byTrackID: id) {
                let (ref, t) = try source.make(f, plane: 0, .r16Unorm)
                keep += [ref, f]
                matte = t
            }
            let cutLook = matte != nil && clip.cutout?.onlyLook == true
            var extra = ExtraUniform(place: inverse)
            extra.flags.x = layer.isLayered ? 1 : 0
            extra.flags.y = Float(place.opacity)
            extra.lutMax.w = Float(clip.look.lut?.intensity ?? 0)
            extra.flags.w = clip.look.lut?.fromLog == true ? 1 : 0
            if let key = clip.chroma { extra.set(key) }
            if let mask = clip.mask, !mask.onlyLook { extra.set(mask, canvas: canvas) }
            if matte != nil, let cut = clip.cutout, !cut.onlyLook { extra.set(cut, layer) }

            func image(_ frame: CVPixelBuffer, _ x: ExtraUniform, plain: Bool = false, into t: MTLTexture) throws {
                try shade(frame, photo: layer.photo, kind: layer.kind, recipe: plain ? layer.plainRecipe : layer.recipe, matrix: matrix, extra: x,
                          curves: plain ? nil : layer.curves, lut: plain ? nil : layer.lut, local: local, length: layer.length,
                          glowing: !plain && layer.needsGlow, overlay: layer.isOverlay ? Float(max(place.scale, 0.01)) : nil, matte: matte, into: t)
            }
            /// La imagen con su estela, si la tiene.
            func trailed(_ x: ExtraUniform, plain: Bool = false, into t: MTLTexture) throws {
                let past = plain ? [] : layer.echoes.enumerated().compactMap { n, id in
                    now >= layer.start + Ticks(n + 1) * Render.echoStep ? request.sourceFrame(byTrackID: id) : nil
                }
                guard !past.isEmpty else { return try image(frame, x, plain: plain, into: t) }
                let first = try texture(w, h)
                try image(frame, x, into: first)
                var all = [first]
                for old in past {
                    let e = try texture(w, h)
                    try image(old, x, into: e)
                    all.append(e)
                }
                let k = min(layer.recipe[FX.echo.rawValue], 1)
                var weights = SIMD4<Float>(1, 0.75 * k, past.count > 1 ? 0.5 * k : 0, past.count > 2 ? 0.3 * k : 0)
                while all.count < 4 { all.append(first) }
                try gpu.run("trails", cmd, all + [t], size: (w, h)) { $0.setBytes(&weights, length: 16, index: 0) }
            }

            guard layer.isLayered else { return try trailed(extra, into: target) }
            var top = try texture(w, h)
            var keepAlpha: Float = 1, opaque: Float = 0
            if lookMask != nil || cutLook {
                // Fuera de la máscara, la imagen natural; dentro, con todos sus efectos.
                let styled = try texture(w, h), base = top
                try image(frame, extra, plain: true, into: base)
                var only = extra
                if let lookMask { only.set(lookMask, canvas: canvas) }
                if cutLook, let cut = clip.cutout { only.set(cut, layer) }
                only.flags.x = 2
                try trailed(only, into: styled)
                top = try texture(w, h)
                try gpu.run("over", cmd, [styled, base, top], size: (w, h)) { $0.setBytes(&keepAlpha, length: 4, index: 0) }
            } else {
                try trailed(extra, into: top)
            }

            if layer.isOverlay { return try gpu.run("lay", cmd, [top, target], size: (w, h)) }

            var back = try black()
            switch clip.backdrop.kind {
            case .black: break
            case .color:
                var color = SIMD4<Float>(Float(clip.backdrop.color.r), Float(clip.backdrop.color.g), Float(clip.backdrop.color.b), 1)
                back = try texture(8, 8)
                try gpu.run("fill", cmd, [back], size: (8, 8)) { $0.setBytes(&color, length: 16, index: 0) }
            case .blur:
                var recipe = layer.recipe
                for fx in FX.camera.union([.grain, .noise, .scan, .bars, .dust, .edges, .halftone]) { recipe[fx.rawValue] = 0 }
                recipe[FX.exposure.rawValue] -= 0.5
                let small = try texture(w4, h4)
                var x = ExtraUniform()
                (x.lutMax.w, x.flags.w) = (extra.lutMax.w, extra.flags.w)
                try shade(frame, photo: layer.photo, kind: layer.kind, recipe: recipe, matrix: layer.canvasToSource(at: local, place: .identity, fill: true),
                          extra: x, curves: layer.curves, lut: layer.lut, local: local, length: layer.length, glowing: false, into: small)
                back = try texture(w4, h4)
                let blur = MPSImageGaussianBlur(device: device, sigma: Float(min(w4, h4)) / 22)
                blur.edgeMode = .clamp
                blur.encode(commandBuffer: cmd, sourceTexture: small, destinationTexture: back)
            case .video:
                guard let v = layer.behind, let f = request.sourceFrame(byTrackID: v.trackID) else { break }
                back = try texture(w, h)
                let m = LayerSpec.fit(v.mediaSize, canvas, fill: true).concatenating(v.orientedToSource)
                try shade(f, photo: v.photo, kind: v.kind, recipe: [Float](repeating: 0, count: FX.allCases.count), matrix: m, extra: ExtraUniform(),
                          curves: nil, lut: nil, local: local, length: layer.length, glowing: false, into: back)
            }
            try gpu.run("over", cmd, [top, back, target], size: (w, h)) { $0.setBytes(&opaque, length: 4, index: 0) }
        }

        var results: [MTLTexture] = []
        for layer in ins.layers {
            var target = out
            if ins.layers.count > 1 {
                target = try borrow(w, h, device)
                borrowed.append(target)
            }
            results.append(target)
            try draw(layer, at: now, into: target, scale: scale)
        }

        if results.count == 2 {
            var info = SIMD4(ins.transition.index, Float(now - ins.start) / Float(ins.length), 0, 0)
            var size = SIMD4(Float(canvas.width), Float(canvas.height), scale.x, scale.y)
            try gpu.run("combine", cmd, [results[0], results[1], out], size: (w, h)) {
                $0.setBytes(&info, length: 16, index: 0)
                $0.setBytes(&size, length: 16, index: 1)
            }
        }
        for layer in ins.overlays where now >= layer.start && now < layer.start + layer.length {
            try draw(layer, at: now, into: out, scale: scale)
        }
        for spec in ins.titles {
            guard let state = spec.state(at: now) else { continue }
            var place = state.place, info = SIMD4(state.alpha, scale.x, scale.y, 0)
            try gpu.run("title", cmd, [state.image.texture, out], size: (w, h)) {
                $0.setBytes(&place, length: 16, index: 0)
                $0.setBytes(&info, length: 16, index: 1)
            }
        }

        if shrink { MPSImageLanczosScale(device: device).encode(commandBuffer: cmd, sourceTexture: out, destinationTexture: screen) }

        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] { CVBufferSetAttachment(dst, key, value, .shouldPropagate) }

        cmd.addCompletedHandler { [self] cmd in
            withExtendedLifetime(keep) {
                giveBack(borrowed)
                if let error = cmd.error { request.finish(with: error) }
                else {
                    if ins.live, let monitor = Self.monitor {
                        let time = DispatchTime.now(), wait = time.uptimeNanoseconds - Self.lastMonitored.uptimeNanoseconds
                        if wait > 60_000_000 {
                            Self.lastMonitored = time
                            if let frame = ScopeFrame(dst) { monitor(frame, now) }
                        }
                    }
                    request.finish(withComposedVideoFrame: dst)
                }
            }
        }
        cmd.commit()
    }
}
