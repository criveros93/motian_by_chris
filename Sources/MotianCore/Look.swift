/// Receta de ajustes de un clip. Nunca modifica el archivo original.
public struct Look: Codable, Equatable, Sendable {
    public struct Applied: Codable, Equatable, Sendable {
        public var id: String
        public var intensity: Float = 1     // 0...1
    }

    public var exposure: Float = 0      // pasos de luz, -3...3
    public var temperature: Float = 0   // -1 (frío)...1 (cálido)
    public var brightness: Float = 0    // -1...1
    public var contrast: Float = 0      // -1...1
    public var saturation: Float = 0    // -1...1
    public var curves: Curves?
    public var lut: LUTRef?
    /// Uno de estilo, uno de luz y uno de movimiento como máximo.
    public private(set) var effects: [Applied] = []

    public init() {}

    private enum Keys: String, CodingKey {
        case exposure, temperature, brightness, contrast, saturation, effects, curves, lut
        case effect, intensity      // versión 1
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        exposure = try c.decodeIfPresent(Float.self, forKey: .exposure) ?? 0
        temperature = try c.decodeIfPresent(Float.self, forKey: .temperature) ?? 0
        brightness = try c.decodeIfPresent(Float.self, forKey: .brightness) ?? 0
        contrast = try c.decodeIfPresent(Float.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Float.self, forKey: .saturation) ?? 0
        effects = try c.decodeIfPresent([Applied].self, forKey: .effects) ?? []
        curves = try c.decodeIfPresent(Curves.self, forKey: .curves)
        lut = try c.decodeIfPresent(LUTRef.self, forKey: .lut)
        if let old = try c.decodeIfPresent(String.self, forKey: .effect), Effect.find(old) != nil {
            effects = [Applied(id: old, intensity: try c.decodeIfPresent(Float.self, forKey: .intensity) ?? 1)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(exposure, forKey: .exposure)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(brightness, forKey: .brightness)
        try c.encode(contrast, forKey: .contrast)
        try c.encode(saturation, forKey: .saturation)
        try c.encode(effects, forKey: .effects)
        try c.encodeIfPresent(curves, forKey: .curves)
        try c.encodeIfPresent(lut, forKey: .lut)
    }

    var hasEcho: Bool { effects.contains { Effect.find($0.id)?.recipe[.echo] != nil } }
    public func has(_ id: String) -> Bool { effects.contains { $0.id == id } }

    /// Pone el efecto (reemplaza al de su mismo grupo) o lo quita si ya estaba.
    public mutating func toggle(_ id: String) {
        guard let effect = Effect.find(id) else { return }
        let had = has(id)
        effects.removeAll { Effect.find($0.id)?.category.group == effect.category.group }
        if !had { effects.append(Applied(id: id)) }
    }

    public mutating func clearEffects() { effects = [] }

    public mutating func setIntensity(_ value: Float, of id: String) {
        if let i = effects.firstIndex(where: { $0.id == id }) { effects[i].intensity = value }
    }

    /// Suma de los ajustes manuales y las recetas, lista para la GPU.
    var parameters: [Float] {
        var p = [Float](repeating: 0, count: FX.allCases.count)
        for applied in effects {
            for (key, value) in Effect.find(applied.id)?.recipe ?? [:] {
                // Los dos colores del duotono no se atenúan: ya lo hace su mezcla.
                let isColor = (FX.duoAR.rawValue...FX.duoBB.rawValue).contains(key.rawValue)
                p[key.rawValue] += isColor ? value : value * applied.intensity
            }
        }
        p[FX.exposure.rawValue] += exposure
        p[FX.temperature.rawValue] += temperature
        p[FX.brightness.rawValue] += brightness
        p[FX.contrast.rawValue] += contrast
        p[FX.saturation.rawValue] += saturation
        return p
    }
}
