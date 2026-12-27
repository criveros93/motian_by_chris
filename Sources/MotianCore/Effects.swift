import Foundation

/// Cada parámetro neutro vale 0, así las recetas se pueden atenuar y sumar.
enum FX: Int, CaseIterable, Hashable {
    // Color
    case exposure, temperature, tint, brightness, contrast, saturation, curve, fade, bleach
    case shadowR, shadowG, shadowB, highR, highG, highB, protect
    case mono, warmMono, duo, duoAR, duoAG, duoAB, duoBR, duoBG, duoBB
    // Textura y luz
    case grain, halation, bloom, soft, vignette, chroma, scan, noise, wobble, bleed, glitch
    case dust, leak, flare, fog, rays, bars, posterize, edges, halftone
    // Movimiento
    case zoomIn, zoomOut, pulse, handheld, shake, strobe, sway, pan, spin, bounce, zoomBlur, dolly, echo

    /// Las que mueven la cámara, no el color.
    static let camera: Set<FX> = [.zoomIn, .zoomOut, .pulse, .handheld, .shake, .sway, .pan, .spin, .bounce, .dolly]

    static let metal = allCases.map { "constant int k_\($0) = \($0.rawValue);" }.joined(separator: "\n")
}

public enum EffectCategory: String, CaseIterable, Identifiable, Sendable {
    case cine = "Cinema", popular = "Popular", light = "Light", motion = "Motion"
    public var id: String { rawValue }
    /// Cine y Populares definen el estilo de color: solo puede haber uno a la vez.
    var group: Int { self == .light ? 1 : self == .motion ? 2 : 0 }
}

/// Un efecto es solo una receta de datos: agregar otro no requiere tocar el motor.
public struct Effect: Identifiable, Sendable {
    public let id: String          // se guarda en los proyectos: no renombrar
    public let name: String
    public let category: EffectCategory
    let recipe: [FX: Float]

    private init(_ id: String, _ name: String, _ category: EffectCategory, _ recipe: [FX: Float]) {
        self.id = id
        self.name = name
        self.category = category
        self.recipe = recipe
    }

    public static func find(_ id: String) -> Effect? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static let all: [Effect] = [
        // Cine
        .init("tealOrange", "Teal & Orange", .cine, [.shadowR: -0.055, .shadowG: 0.015, .shadowB: 0.06, .highR: 0.065,
            .highG: 0.012, .highB: -0.06, .protect: 1, .saturation: 0.12, .curve: 0.35]),
        .init("blockbuster", "Blockbuster", .cine, [.shadowR: -0.04, .shadowG: 0.0, .shadowB: 0.05, .highR: 0.04, .highG: 0.01,
            .highB: -0.03, .protect: 1, .curve: 0.6, .contrast: 0.12, .bleach: 0.15, .vignette: 0.25]),
        .init("noir", "Film Noir", .cine, [.mono: 1, .contrast: 0.45, .curve: 0.4, .exposure: -0.15, .vignette: 0.55, .grain: 0.4]),
        .init("film35", "35mm Film", .cine, [.curve: 0.3, .fade: 0.35, .saturation: -0.1, .temperature: 0.08, .grain: 0.5,
            .halation: 0.7, .vignette: 0.2]),
        .init("super8", "Super 8", .cine, [.temperature: 0.45, .tint: 0.1, .fade: 0.6, .saturation: -0.05, .grain: 1, .dust: 0.7,
            .vignette: 0.6, .soft: 0.2, .handheld: 0.3]),
        .init("scifi", "Sci-Fi", .cine, [.temperature: -0.4, .shadowG: 0.03, .shadowB: 0.05, .highG: 0.03, .highB: 0.04,
            .contrast: 0.15, .saturation: -0.2, .flare: 0.5, .bloom: 0.25]),
        .init("horror", "Horror", .cine, [.exposure: -0.5, .temperature: -0.25, .tint: -0.3, .saturation: -0.45, .contrast: 0.25,
            .vignette: 0.8, .grain: 0.5]),
        .init("western", "Western", .cine, [.temperature: 0.5, .highR: 0.05, .highG: 0.02, .highB: -0.06, .saturation: -0.12, .curve: 0.4,
            .fade: 0.2, .vignette: 0.3]),
        .init("romantic", "Romantic", .cine, [.temperature: 0.2, .tint: 0.18, .soft: 0.35, .bloom: 0.35, .fade: 0.3, .contrast: -0.08]),
        .init("golden", "Golden Hour", .cine, [.temperature: 0.55, .highR: 0.05, .highG: 0.015, .highB: -0.04, .bloom: 0.3,
            .saturation: 0.12, .exposure: 0.1]),
        .init("dayNight", "Day for Night", .cine, [.exposure: -1.5, .temperature: -0.85, .saturation: -0.35, .contrast: 0.1, .vignette: 0.45]),
        .init("bleach", "Bleach Bypass", .cine, [.bleach: 0.8, .saturation: -0.35, .grain: 0.3]),
        .init("coldDrama", "Cold Drama", .cine, [.temperature: -0.35, .saturation: -0.3, .curve: 0.35, .shadowB: 0.03, .fade: 0.15]),
        .init("pastel", "Pastel", .cine, [.exposure: 0.35, .contrast: -0.25, .fade: 0.5, .saturation: -0.05, .highR: 0.02, .highB: 0.02, .soft: 0.12]),
        .init("cyberpunk", "Cyberpunk Neon", .cine, [.shadowR: 0.03, .shadowG: -0.04, .shadowB: 0.13, .highR: 0.1, .highG: -0.05, .highB: 0.09,
            .contrast: 0.2, .saturation: 0.3, .bloom: 0.35, .chroma: 0.25]),
        // Populares
        .init("vhs", "VHS", .popular, [.bleed: 1, .wobble: 0.6, .scan: 0.7, .noise: 0.7, .saturation: -0.15, .fade: 0.45, .vignette: 0.2]),
        .init("glitch", "Glitch", .popular, [.glitch: 1, .chroma: 0.5, .scan: 0.3, .contrast: 0.1]),
        .init("retro80", "Retro 80s", .popular, [.highR: 0.08, .highG: -0.02, .highB: 0.05, .shadowR: 0.03, .shadowB: 0.09, .saturation: 0.25,
            .bloom: 0.4, .scan: 0.25, .fade: 0.2]),
        .init("retro90", "Retro 90s", .popular, [.temperature: 0.12, .tint: -0.12, .fade: 0.45, .saturation: 0.08, .contrast: 0.12, .bleed: 0.4,
            .noise: 0.35, .soft: 0.1]),
        .init("oldCamera", "Vintage Camera", .popular, [.mono: 1, .warmMono: 0.5, .dust: 1, .grain: 1, .vignette: 0.9, .contrast: 0.25,
            .handheld: 0.35, .soft: 0.2]),
        .init("bw", "Black & White", .popular, [.mono: 1, .contrast: 0.12, .curve: 0.2]),
        .init("sepia", "Sepia", .popular, [.mono: 1, .warmMono: 1, .fade: 0.25]),
        .init("dream", "Dream", .popular, [.soft: 0.65, .bloom: 0.5, .fade: 0.25, .exposure: 0.15, .saturation: 0.08, .tint: 0.08]),
        .init("duotone", "Duotone", .popular, [.duo: 1, .contrast: 0.2, .duoAR: 0.10, .duoAG: 0.05, .duoAB: 0.35, .duoBR: 1.0, .duoBG: 0.62, .duoBB: 0.45]),
        .init("chromatic", "Chromatic Aberration", .popular, [.chroma: 1]),
        .init("comic", "Comic", .popular, [.edges: 1, .posterize: 0.85, .halftone: 0.5, .saturation: 0.45, .contrast: 0.05, .exposure: 0.6]),
        .init("poster", "Poster", .popular, [.posterize: 1, .saturation: 0.35, .contrast: 0.25]),
        // Luz y textura
        .init("grain", "Film Grain", .light, [.grain: 0.8]),
        .init("halation", "Halation", .light, [.halation: 1.2]),
        .init("bloom", "Glow", .light, [.bloom: 0.8]),
        .init("vignette", "Vignette", .light, [.vignette: 0.8]),
        .init("leaks", "Light Leaks", .light, [.leak: 1]),
        .init("anamorphic", "Anamorphic Flare", .light, [.flare: 1]),
        .init("dust", "Dust & Scratches", .light, [.dust: 1, .grain: 0.25]),
        .init("fog", "Fog", .light, [.fog: 1]),
        .init("bars", "Cinema Bars", .light, [.bars: 1]),
        .init("rays", "Light Rays", .light, [.rays: 1]),
        // Movimiento
        .init("zoomIn", "Slow Zoom In", .motion, [.zoomIn: 1]),
        .init("zoomOut", "Slow Zoom Out", .motion, [.zoomOut: 1]),
        .init("pulse", "Rhythm Pulse", .motion, [.pulse: 1]),
        .init("handheld", "Handheld", .motion, [.handheld: 1]),
        .init("shake", "Shake", .motion, [.shake: 1]),
        .init("strobe", "Soft Flicker", .motion, [.strobe: 1]),
        .init("sway", "Sway", .motion, [.sway: 1]),
        .init("pan", "Side Pan", .motion, [.pan: 1]),
        .init("spin", "Slow Spin", .motion, [.spin: 1]),
        .init("bounce", "Bounce In", .motion, [.bounce: 1]),
        .init("dolly", "Dolly Zoom", .motion, [.dolly: 1]),
        .init("echo", "Echo Trails", .motion, [.echo: 1]),
        .init("speedBlur", "Speed Blur", .motion, [.zoomBlur: 1]),
    ]
}

public enum TransitionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case dissolve, black, flash, whip, zoom, spin, slide, glitch, leak, blur, burn, iris
    public var id: String { rawValue }
    var index: Float { Float(Self.allCases.firstIndex(of: self)!) }
    public var name: String {
        switch self {
        case .dissolve: "Dissolve"
        case .black: "Fade to Black"
        case .flash: "White Flash"
        case .whip: "Whip Pan"
        case .zoom: "Zoom"
        case .spin: "Spin"
        case .slide: "Slide"
        case .glitch: "Glitch"
        case .leak: "Light Leak"
        case .blur: "Blur"
        case .burn: "Burn"
        case .iris: "Circle"
        }
    }
    public var symbol: String {
        switch self {
        case .dissolve: "circle.lefthalf.filled"
        case .black: "moon.fill"
        case .flash: "bolt.fill"
        case .whip: "wind"
        case .zoom: "plus.magnifyingglass"
        case .spin: "arrow.clockwise"
        case .slide: "arrow.left.square"
        case .glitch: "waveform.path"
        case .leak: "sun.max.fill"
        case .blur: "drop.fill"
        case .burn: "flame.fill"
        case .iris: "circle.dashed"
        }
    }
}
