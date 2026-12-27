/// Se compila al iniciar: SwiftPM no compila archivos .metal desde la terminal.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;
\(FX.metal)

struct Layer {
    float4 row0, row1;      // lienzo -> pixel de origen
    float4 source;          // ancho, alto, escala x, escala y
    float4 canvas;          // ancho, alto, tiempo, tiempo dentro del clip
    float4 info;            // avance 0..1, tipo de color, foto, capa
};
typedef constant float *Recipe;
struct Extra {              // mismo orden que ExtraUniform
    float4 place0, place1;  // lienzo -> imagen sin colocar
    float4 key, keyTune;
    float4 mask, maskTune;
    float4 lutMin, lutMax;
    float4 flags;           // alfa, opacidad, curvas, LUT sobre Log
    float4 matte0, matte1;  // pixel de origen -> silueta
};

constexpr sampler smp(filter::linear, address::clamp_to_edge);
constexpr sampler mip(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler mirror(filter::linear, address::mirrored_repeat);

static float hash(float2 p, float t) {
    float3 q = fract(float3(p.xyx) * 0.1031 + fract(t * 0.731));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i, 0), hash(i + float2(1, 0), 0), f.x),
               mix(hash(i + float2(0, 1), 0), hash(i + 1.0, 0), f.x), f.y);
}
static float fbm(float2 p) {
    return valueNoise(p) * 0.55 + valueNoise(p * 2.1 + 7.3) * 0.3 + valueNoise(p * 4.3 + 1.7) * 0.15;
}
static float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// Apple Log -> luz lineal
static float logToLinear(float p) {
    const float R0 = -0.05641088, Rt = 0.01, c = 47.28711236;
    const float beta = 0.00964052, gamma = 0.08550479, delta = 0.69336945;
    float Pt = c * (Rt - R0) * (Rt - R0);
    if (p >= Pt) return exp2((p - delta) / gamma) - beta;
    if (p >= 0) return sqrt(p / c) + R0;
    return R0;
}
static float linearToLog(float r) {
    const float R0 = -0.05641088, Rt = 0.01, c = 47.28711236;
    if (r >= Rt) return 0.08550479 * log2(r + 0.00964052) + 0.69336945;
    return r >= R0 ? c * (r - R0) * (r - R0) : 0.0;
}
// HLG -> luz lineal, escalada para que el gris medio quede en 0.18
static float hlgToLinear(float e) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    e = clamp(e, 0.0f, 1.0f);
    float v = e <= 0.5 ? e * e / 3.0 : (exp((e - c) / a) + b) / 12.0;
    return v * 3.74;
}
// Curva filmica (Lottes): conserva el gris medio y comprime las luces.
static float3 toneMap(float3 x) {
    const float a = 1.25, mid = 0.18, peak = 8.0;
    float ma = pow(mid, a), pa = pow(peak, a), k = (pa - ma) * mid;
    float b = (pa * mid - ma) / k;
    float c = pa * ma * (1 - mid) / k;
    float3 xa = pow(clamp(x, 0.0f, peak), a);
    return xa / (xa * b + c);
}

static float3 applyLUT(texture3d<float> lut, float3 c, constant Extra &X) {
    float n = X.lutMin.w;
    c = clamp((c - X.lutMin.rgb) / (X.lutMax.rgb - X.lutMin.rgb), 0.0, 1.0);
    return lut.sample(smp, c * (n - 1.0) / n + 0.5 / n).rgb;
}
static float2 chromaOf(float3 c) {
    float y = luma(c);
    return float2((c.b - y) / 1.8556, (c.r - y) / 1.5748);
}
// 1 dentro de la mascara, 0 fuera
static float maskAlpha(float2 q, constant Extra &X) {
    int shape = int(X.maskTune.x);
    if (shape == 0) return 1.0;
    float s = sin(-X.maskTune.z), k = cos(-X.maskTune.z);
    q -= X.mask.xy;
    q = float2(k * q.x - s * q.y, s * q.x + k * q.y);
    float2 h = X.mask.zw * 0.5;
    float d;
    if (shape == 1) d = (length(q / h) - 1.0) * min(h.x, h.y);
    else if (shape == 2) { float2 e = abs(q) - h; d = length(max(e, 0.0)) + min(max(e.x, e.y), 0.0f); }
    else d = q.y;
    float a = 1.0 - smoothstep(-X.maskTune.y, X.maskTune.y, d);
    return X.maskTune.w > 0 ? 1.0 - a : a;
}

static float2 toSource(float2 pos, constant Layer &L) {
    return float2(dot(L.row0.xyz, float3(pos, 1)), dot(L.row1.xyz, float3(pos, 1)));
}
static float3 decode(texture2d<float> yT, texture2d<float> cT, float2 uv, bool wide) {
    float y = (yT.sample(smp, uv).r * 65535.0 - 4096.0) / 56064.0;
    float2 c = (cT.sample(smp, uv).rg * 65535.0 - 32768.0) / 57344.0;
    return wide ? float3(y + 1.4746 * c.y, y - 0.16455 * c.x - 0.57135 * c.y, y + 1.8814 * c.x)
                : float3(y + 1.5748 * c.y, y - 0.18732 * c.x - 0.46812 * c.y, y + 1.8556 * c.x);
}
// Lee el origen: luz lineal Rec.709 con exposicion, temperatura y tinte.
static float3 readLinear(texture2d<float> yT, texture2d<float> cT, float2 pos, constant Layer &L, Recipe P) {
    int kind = int(L.info.y);
    float2 uv = toSource(pos, L) / L.source.xy;
    float3 rgb;
    if (L.info.z > 0) {         // foto: alfa premultiplicado
        float4 s = yT.sample(mip, uv, level(max(log2(L.row0.w), 0.0)));
        rgb = s.a > 0.002 ? s.rgb / s.a : float3(0);
    } else if (L.info.w > 0 && L.row0.w > 1.5) {
        rgb = 0;
        float2 d = L.row0.w * 0.25 / L.source.xy;
        for (int i = 0; i < 4; i++) rgb += decode(yT, cT, uv + d * float2(i & 1 ? 1 : -1, i > 1 ? 1 : -1), kind != 0) * 0.25;
    } else rgb = decode(yT, cT, uv, kind != 0);
    if (kind != 0) {
        rgb = kind == 1 ? float3(logToLinear(rgb.r), logToLinear(rgb.g), logToLinear(rgb.b))
                        : float3(hlgToLinear(rgb.r), hlgToLinear(rgb.g), hlgToLinear(rgb.b));
        rgb = float3(dot(rgb, float3( 1.66049, -0.58764, -0.07285)),
                     dot(rgb, float3(-0.12455,  1.13290, -0.00835)),
                     dot(rgb, float3(-0.01815, -0.10058,  1.11873)));
    } else {
        rgb = pow(max(rgb, 0.0), 2.2);
    }
    float t = P[k_temperature] * 0.35, g = P[k_tint] * 0.25;
    return max(rgb * exp2(P[k_exposure]) * float3(exp2(t), exp2(-g), exp2(-t)), 0.0);
}
static float3 toDisplay(float3 lin, constant Layer &L) {
    return pow(int(L.info.y) != 0 ? toneMap(lin) : min(lin, 1.0), 1.0 / 2.2);
}

// Movimiento de camara: siempre con algo de zoom para no mostrar los bordes.
static float2 cameraMove(float2 pos, constant Layer &L, Recipe P, float unit) {
    float2 size = L.canvas.xy, c = size * 0.5;
    float t = L.canvas.w, prog = L.info.x;
    float zoom = 1.0 + 0.25 * P[k_zoomIn] * prog + 0.25 * P[k_zoomOut] * (1.0 - prog)
        + 0.07 * P[k_pulse] * exp(-5.0 * fract(t * 2.0))
        + 0.05 * P[k_handheld] + 0.07 * P[k_shake] + 0.16 * P[k_sway] + 0.18 * P[k_pan] + 0.32 * P[k_spin]
        + 0.35 * P[k_bounce] * exp(-4.5 * t) * abs(cos(11.0 * t));
    float angle = 0.035 * P[k_sway] * sin(t * 1.7) + 0.16 * P[k_spin] * (prog - 0.5);
    float2 off = P[k_handheld] * 13.0 * unit * float2(sin(t * 1.9) + 0.6 * sin(t * 3.7 + 1.0),
                                                   cos(t * 1.5) + 0.6 * sin(t * 4.1 + 2.0));
    float beat = floor(t * 18.0);
    off += P[k_shake] * 30.0 * unit * (float2(hash(float2(1, beat), 0), hash(float2(2, beat), 0)) - 0.5);
    off.x += P[k_pan] * (prog - 0.5) * 0.14 * size.x;
    float2 q = pos - c;
    float s = sin(angle), k = cos(angle);
    // Efecto vertigo: el centro queda igual y el fondo se estira.
    zoom *= 1.0 + 0.55 * P[k_dolly] * prog * smoothstep(0.15, 1.15, length(q) / (0.5 * length(size)));
    return c + float2(k * q.x - s * q.y, s * q.x + k * q.y) / zoom + off;
}

// Imagen lineal a 1/4 de tamano; despues se desenfoca para halos, niebla y brillos.
kernel void glowSource(texture2d<float> yT [[texture(0)]], texture2d<float> cT [[texture(1)]],
                       texture2d<float, access::write> out [[texture(2)]],
                       constant Layer &L [[buffer(0)]], Recipe P [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float unit = min(L.canvas.x, L.canvas.y) / 1080.0;
    float2 pos = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height()) * L.canvas.xy;
    pos = cameraMove(pos, L, P, unit);
    float3 sum = 0;
    for (int i = 0; i < 4; i++) {
        float2 p = pos + (float2(i & 1, i >> 1) - 0.5) * 2.0;
        float2 src = toSource(p, L);
        if (all(src >= 0.0) && all(src <= L.source.xy)) sum += min(readLinear(yT, cT, p, L, P), 4.0);
    }
    out.write(float4(sum * 0.25, 1), gid);
}

kernel void shade(texture2d<float> yT [[texture(0)]], texture2d<float> cT [[texture(1)]],
                  texture2d<float, access::write> out [[texture(2)]], texture2d<float> glowT [[texture(3)]],
                  texture3d<float> lutT [[texture(4)]], texture2d<float> matteT [[texture(5)]],
                  constant Layer &L [[buffer(0)]], Recipe P [[buffer(1)]],
                  constant Extra &X [[buffer(2)]], constant float4 *curves [[buffer(3)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 size = L.canvas.xy, pos0 = (float2(gid) + 0.5) * L.source.zw;
    bool overlay = L.info.w > 0;
    if (overlay) {
        pos0 = float2(dot(X.place0.xyz, float3(pos0, 1)), dot(X.place1.xyz, float3(pos0, 1)));
        if (any(pos0 < 0.0) || any(pos0 > size)) { out.write(float4(0), gid); return; }
    }
    float2 rest = toSource(pos0, L);
    float unit = min(size.x, size.y) / 1080.0;      // mismo aspecto en HD y 4K
    float time = L.canvas.z;
    float2 uv = pos0 / size;
    float2 pos = cameraMove(pos0, L, P, unit);

    // Desplazamientos de cinta y de senal
    float line = floor(pos0.y / (3.0 * unit));
    pos.x += P[k_wobble] * unit * ((hash(float2(line, 1), time) - 0.5) * 7.0 + sin(uv.y * 9.0 + time * 2.0) * 3.0);
    float split = 0;
    if (P[k_glitch] > 0) {
        float tick = floor(time * 11.0);
        float burst = step(0.45, hash(float2(tick, 3), 0));
        float row = floor(uv.y * 26.0);
        float hit = step(0.80, hash(float2(row, tick), 0)) * burst;
        pos.x += P[k_glitch] * hit * (hash(float2(row, tick + 9.0), 0) - 0.5) * 260.0 * unit;
        split = P[k_glitch] * (hit * 16.0 + burst * 4.0) * unit;
    }
    float2 src = toSource(pos, L);
    float2 centered = (pos0 - size * 0.5) / (0.5 * length(size));
    float edge = dot(centered, centered);
    float alpha = 1.0;
    if (X.flags.x > 0) {        // se va a componer sobre otra imagen
        float2 inside = min(src, L.source.xy - src);
        if (overlay) inside = min(inside, min(rest, L.source.xy - rest)) / max(L.row0.w, 0.001);
        alpha = clamp(min(inside.x, inside.y) + 0.5, 0.0, 1.0) * X.flags.y;
        float2 q = overlay ? pos : float2(dot(X.place0.xyz, float3(pos, 1)), dot(X.place1.xyz, float3(pos, 1)));
        if (L.info.z > 0) alpha *= yT.sample(mip, src / L.source.xy, level(max(log2(L.row0.w), 0.0))).a;
        if (X.flags.x > 1.5) alpha = maskAlpha(q, X); else alpha *= maskAlpha(q, X);
        if (X.matte0.w > 0) {
            float2 m = float2(dot(X.matte0.xyz, float3(src, 1)), dot(X.matte1.xyz, float3(src, 1)));
            float v = (matteT.sample(smp, m).r * 65535.0 - 4096.0) / 56064.0;
            alpha *= X.matte0.w < X.matte1.w ? smoothstep(X.matte0.w, X.matte1.w, v) : 1.0 - smoothstep(X.matte1.w, X.matte0.w, v);
        }
        if (alpha <= 0) { out.write(float4(0), gid); return; }
    } else if (any(src < 0.0) || any(src > L.source.xy)) { out.write(float4(0, 0, 0, 1), gid); return; }

    // Lectura
    float3 lin;
    float2 spread = P[k_chroma] * 11.0 * unit * centered + float2(split, 0);
    if (P[k_zoomBlur] > 0) {
        lin = 0;
        float amount = 0.10 * P[k_zoomBlur] * edge;
        float jitter = hash(pos0, time);
        for (int i = 0; i < 14; i++)
            lin += readLinear(yT, cT, mix(pos, size * 0.5, amount * (i + jitter) / 14.0), L, P);
        lin /= 14.0;
    } else if (dot(spread, spread) > 0.01) {
        lin = float3(readLinear(yT, cT, pos + spread, L, P).r, readLinear(yT, cT, pos, L, P).g,
                     readLinear(yT, cT, pos - spread, L, P).b);
    } else {
        lin = readLinear(yT, cT, pos, L, P);
    }
    float3 glow = glowT.sample(smp, uv).rgb;
    lin += max(luma(glow) - 0.45, 0.0) * P[k_halation] * float3(0.50, 0.13, 0.03);
    lin += max(glow - 0.35, 0.0) * P[k_bloom] * 0.55;
    if (P[k_soft] > 0) lin = mix(lin, glow, P[k_soft] * 0.55);
    if (P[k_flare] > 0) {
        float3 streak = 0;
        for (int i = -14; i <= 14; i++) {
            float w = 1.0 - abs(float(i)) / 15.0;
            streak += w * max(glowT.sample(smp, uv + float2(i * 0.028, 0)).rgb - 1.1, 0.0);
        }
        lin += P[k_flare] * luma(streak) / 15.0 * float3(0.25, 0.65, 1.5);
    }
    if (P[k_rays] > 0) {
        float2 light = float2(0.72, -0.08);
        float3 beam = 0;
        for (int i = 0; i < 28; i++) {
            float k = (i + hash(pos0, time) * 0.8) / 28.0;
            beam += max(glowT.sample(smp, mix(uv, light, k * 0.75)).rgb - 0.35, 0.0) * (1.0 - k);
        }
        float shaft = 0.45 + 0.55 * fbm(float2(atan2(uv.y - light.y, uv.x - light.x) * 9.0, time * 0.15));
        lin += P[k_rays] * beam / 28.0 * 1.6 * shaft * float3(1.0, 0.86, 0.62);
    }

    float3 col = toDisplay(lin, L);
    if (X.key.w > 0) {          // pantalla verde: distancia de color sin contar el brillo
        float2 want = chromaOf(X.key.rgb), have = chromaOf(col);
        float reach = max(length(want), 0.02f);
        float d = length(have - want) / reach;
        if (X.flags.x < 1.5) alpha *= smoothstep(X.keyTune.x, X.keyTune.x + 0.02 + X.keyTune.y, d);
        float2 dir = want / reach;
        float2 clean = have - dir * max(dot(have, dir), 0.0) * X.keyTune.z;
        float y = luma(col);
        float3 fixed = float3(y + 1.5748 * clean.y, 0, y + 1.8556 * clean.x);
        fixed.g = (y - 0.2126 * fixed.r - 0.0722 * fixed.b) / 0.7152;
        col = clamp(fixed, 0.0, 1.0);
    }
    if (X.lutMax.w > 0 && X.flags.w > 0) {      // LUT hecho para Apple Log
        float3 wide = float3(dot(lin, float3(0.6274, 0.3293, 0.0433)), dot(lin, float3(0.0691, 0.9195, 0.0114)),
                             dot(lin, float3(0.0164, 0.0880, 0.8956)));
        float3 coded = float3(linearToLog(wide.r), linearToLog(wide.g), linearToLog(wide.b));
        col = mix(col, applyLUT(lutT, coded, X), X.lutMax.w);
    }
    if (P[k_bleed] > 0) {           // el color de la cinta se corre y pierde detalle
        float3 blur = 0, sharp = 0;
        for (int i = -4; i <= 4; i++) {
            blur += toDisplay(readLinear(yT, cT, pos + float2(i * 3.0 - 9.0, 0) * unit, L, P), L);
            sharp += toDisplay(readLinear(yT, cT, pos + float2(i * 0.9, 0) * unit, L, P), L);
        }
        blur /= 9.0; sharp /= 9.0;
        col = mix(col, luma(sharp) + (blur - luma(blur)), min(P[k_bleed], 1.0f));
    }
    float outline = 0;
    if (P[k_edges] > 0) {
        float d = 1.6 * unit;
        float a = luma(toDisplay(readLinear(yT, cT, pos + float2(d, 0), L, P), L));
        float b = luma(toDisplay(readLinear(yT, cT, pos - float2(d, 0), L, P), L));
        float c = luma(toDisplay(readLinear(yT, cT, pos + float2(0, d), L, P), L));
        float e = luma(toDisplay(readLinear(yT, cT, pos - float2(0, d), L, P), L));
        outline = smoothstep(0.10, 0.32, length(float2(a - b, c - e)));
    }

    // Color
    col += P[k_brightness] * 0.25;
    col = (col - 0.45) * exp2(P[k_contrast]) + 0.45;
    col = clamp(col, 0.0, 1.0);
    if (X.flags.z > 0) {
        float3 i = col * 255.0;
        int3 a = int3(i), b = min(a + 1, 255);
        float3 f = i - float3(a);
        col = float3(mix(curves[a.r].r, curves[b.r].r, f.r), mix(curves[a.g].g, curves[b.g].g, f.g), mix(curves[a.b].b, curves[b.b].b, f.b));
    }
    if (X.lutMax.w > 0 && X.flags.w == 0) col = clamp(mix(col, applyLUT(lutT, col, X), X.lutMax.w), 0.0, 1.0);
    col = mix(col, col * col * (3.0 - 2.0 * col), P[k_curve]);
    float l = luma(col);
    if (P[k_bleach] > 0) {
        float3 over = mix(2.0 * col * l, 1.0 - 2.0 * (1.0 - col) * (1.0 - l), step(0.5, l));
        col = mix(col, over, P[k_bleach]);
    }
    float warm = smoothstep(0.0, 0.2, col.r - col.b) * P[k_protect];     // cuida la piel
    col += float3(P[k_shadowR], P[k_shadowG], P[k_shadowB]) * (1.0 - smoothstep(0.1, 0.7, l)) * (1.0 - warm);
    col += float3(P[k_highR], P[k_highG], P[k_highB]) * max(smoothstep(0.2, 0.8, l), warm * 0.6);
    col = mix(float3(luma(col)), col, max(1.0 + P[k_saturation], 0.0));
    l = clamp(luma(col), 0.0, 1.0);
    if (P[k_mono] > 0) {
        float w = P[k_warmMono];
        col = mix(col, l * float3(1.0 + 0.10 * w, 1.0 - 0.05 * w, 1.0 - 0.26 * w), min(P[k_mono], 1.0f));
    }
    if (P[k_duo] > 0) {
        float3 a = float3(P[k_duoAR], P[k_duoAG], P[k_duoAB]), b = float3(P[k_duoBR], P[k_duoBG], P[k_duoBB]);
        col = mix(col, mix(a, b, l), P[k_duo]);
    }
    if (P[k_posterize] > 0) col = mix(col, floor(clamp(col, 0.0, 0.999) * 5.0) / 4.0, P[k_posterize]);
    if (P[k_halftone] > 0) {
        float2 g = float2(pos0.x + pos0.y, pos0.x - pos0.y) / (11.0 * unit);
        float d = length(fract(g) - 0.5);
        float dots = smoothstep(-0.08, 0.08, d - 0.62 * sqrt(clamp(0.75 - l, 0.0, 1.0)));
        col *= mix(1.0, 0.55 + 0.45 * dots, P[k_halftone]);
    }
    col *= 1.0 - outline * min(P[k_edges], 1.0f);
    col = col * (1.0 - 0.17 * P[k_fade]) + 0.075 * P[k_fade];

    // Atmosfera
    if (P[k_fog] > 0) {
        float n = fbm(uv * float2(3.0, 4.0) + float2(time * 0.07, time * 0.02));
        col = mix(col, float3(0.80, 0.83, 0.86), clamp(P[k_fog] * (0.18 + 0.75 * n * smoothstep(-0.1, 0.9, uv.y)), 0.0, 0.85));
    }
    if (P[k_leak] > 0) {
        float a = fbm(float2(uv.y * 1.6 + time * 0.25, time * 0.35));
        float side = smoothstep(0.65, 0.0, uv.x + 0.35 - a * 0.7) + smoothstep(0.55, 0.0, 1.2 - uv.x - a * 0.5) * 0.7;
        float3 tone = mix(float3(1.0, 0.25, 0.08), float3(1.0, 0.72, 0.25), a);
        col = 1.0 - (1.0 - clamp(col, 0.0, 1.0)) * (1.0 - clamp(tone * side * P[k_leak] * 0.8, 0.0, 1.0));
    }
    // Textura
    if (P[k_grain] > 0) {
        float2 g = floor(pos0 / max(1.4 * unit, 1.0));
        col += (hash(g, time) + hash(g + 71.7, time) - 1.0) * 0.16 * P[k_grain] * (1.0 - 0.6 * l);
    }
    if (P[k_noise] > 0) {
        col += (hash(floor(pos0 / float2(3.0, 1.5) / unit), time) - 0.5) * 0.17 * P[k_noise];
        col += 0.07 * P[k_noise] * smoothstep(0.96, 1.0, fract(uv.y - time * 0.12));
    }
    col *= 1.0 - P[k_scan] * (0.10 - 0.10 * sin(pos0.y / unit * 2.0944));
    if (P[k_dust] > 0) {
        float tick = floor(time * 12.0);
        float2 cell = floor(uv * float2(7, 9)), f = fract(uv * float2(7, 9));
        float r = hash(cell, tick * 1.37 + 0.1);
        float2 at = float2(hash(cell + 3.0, tick), hash(cell + 8.0, tick)) * 0.8 + 0.1;
        float spot = step(0.93, r) * smoothstep(0.035, 0.015, length((f - at) * float2(size.x / size.y * 9.0 / 7.0, 1)));
        float sx = hash(float2(floor(time * 5.0), 5), 0);
        float scratch = step(0.5, hash(float2(floor(time * 5.0), 6), 0)) * smoothstep(1.6 * unit, 0.0, abs(pos0.x - sx * size.x));
        col += P[k_dust] * (spot * (r > 0.965 ? 0.7 : -0.6) + scratch * 0.28);
        col *= 1.0 + 0.06 * P[k_dust] * (hash(float2(tick, 4), 0) - 0.5);
    }
    col *= max(1.0 - P[k_vignette] * 0.95 * edge, 0.0);
    // 2.5 veces por segundo y sin llegar a negro: evita destellos peligrosos.
    col *= 1.0 - 0.45 * P[k_strobe] * smoothstep(0.35, 0.65, 0.5 + 0.5 * sin(L.canvas.w * 15.708));
    if (P[k_bars] > 0) {
        float h = size.x >= size.y ? max((size.y - size.x / 2.39) * 0.5, 0.0) : size.y * 0.12;
        if (min(pos0.y, size.y - pos0.y) < h * P[k_bars]) col = 0;
    }
    out.write(float4(clamp(col, 0.0, 1.0), alpha), gid);
}

kernel void fill(texture2d<float, access::write> out [[texture(0)]], constant float4 &color [[buffer(0)]],
                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x < out.get_width() && gid.y < out.get_height()) out.write(color, gid);
}
// F sobre B (de cualquier tamano). keep: conserva el alfa de B
kernel void over(texture2d<float> F [[texture(0)]], texture2d<float> B [[texture(1)]],
                 texture2d<float, access::write> out [[texture(2)]], constant float &keep [[buffer(0)]],
                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float4 f = F.read(gid), b = B.sample(smp, (float2(gid) + 0.5) / float2(out.get_width(), out.get_height()));
    out.write(float4(mix(b.rgb, f.rgb, f.a), keep > 0 ? b.a : 1.0), gid);
}
// F sobre lo que ya hay
kernel void lay(texture2d<float> F [[texture(0)]], texture2d<float, access::read_write> out [[texture(1)]],
                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float4 f = F.read(gid);
    if (f.a > 0) out.write(float4(mix(out.read(gid).rgb, f.rgb, f.a), 1), gid);
}
// Estela: la imagen actual y hasta tres anteriores
kernel void trails(texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]], texture2d<float> c [[texture(2)]],
                   texture2d<float> d [[texture(3)]], texture2d<float, access::write> out [[texture(4)]],
                   constant float4 &w [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    out.write((a.read(gid) * w.x + b.read(gid) * w.y + c.read(gid) * w.z + d.read(gid) * w.w) / (w.x + w.y + w.z + w.w), gid);
}

kernel void black(texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x < out.get_width() && gid.y < out.get_height()) out.write(float4(0, 0, 0, 1), gid);
}

// info: transicion, avance. canvas: ancho, alto, escala x, escala y
kernel void combine(texture2d<float> A [[texture(0)]], texture2d<float> B [[texture(1)]],
                    texture2d<float, access::write> out [[texture(2)]],
                    constant float4 &info [[buffer(0)]], constant float4 &canvas [[buffer(1)]],
                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 size = canvas.xy, uv = (float2(gid) + 0.5) * canvas.zw / size;
    int kind = int(info.x);
    float t = info.y, e = t * t * (3.0 - 2.0 * t), aspect = size.x / size.y;
    float hump = sin(t * M_PI_F), jitter = hash(float2(gid), 0);
    float3 a = A.sample(smp, uv).rgb, b = B.sample(smp, uv).rgb, col;
    switch (kind) {
    case 1: col = t < 0.5 ? a * (1.0 - 2.0 * t) : b * (2.0 * t - 1.0); break;
    case 2: col = min(mix(a, b, smoothstep(0.42, 0.58, t)) + pow(hump, 3.0), 1.0); break;
    case 3: {   // barrido con desenfoque
        float move = t < 0.5 ? 4.0 * t * t * t : 1.0 - pow(2.0 - 2.0 * t, 3.0) / 2.0;
        col = 0;
        for (int i = 0; i < 18; i++) {
            float x = uv.x + move + ((i + jitter) / 18.0 - 0.5) * 0.28 * hump;
            col += x < 1.0 ? A.sample(mirror, float2(x, uv.y)).rgb : B.sample(mirror, float2(x - 1.0, uv.y)).rgb;
        }
        col /= 18.0; break;
    }
    case 4: case 5: {   // zoom y giro
        col = 0;
        float w = smoothstep(0.40, 0.60, t);
        for (int i = 0; i < 16; i++) {
            float k = ((i + jitter) / 16.0 - 0.5) * hump;
            float2 p = (uv - 0.5) * float2(aspect, 1);
            float2 pa = p, pb = p;
            if (kind == 4) {
                pa /= 1.0 + 1.6 * e * e + 0.35 * k; pb /= 1.0 - 0.4 * (1.0 - e) * (1.0 - e) + 0.35 * k;
            } else {
                float ra = 1.9 * e * e + 0.35 * k, rb = -1.9 * (1.0 - e) * (1.0 - e) + 0.35 * k;
                pa = float2(cos(ra) * p.x - sin(ra) * p.y, sin(ra) * p.x + cos(ra) * p.y) / (1.0 + 0.5 * hump);
                pb = float2(cos(rb) * p.x - sin(rb) * p.y, sin(rb) * p.x + cos(rb) * p.y) / (1.0 + 0.5 * hump);
            }
            col += mix(A.sample(mirror, pa / float2(aspect, 1) + 0.5).rgb, B.sample(mirror, pb / float2(aspect, 1) + 0.5).rgb, w);
        }
        col /= 16.0; break;
    }
    case 6: {
        float x = uv.x + e;
        col = x < 1.0 ? A.sample(smp, float2(x, uv.y)).rgb : B.sample(smp, float2(x - 1.0, uv.y)).rgb; break;
    }
    case 7: {
        float tick = floor(t * 12.0), row = floor(uv.y * 22.0);
        float2 p = uv; p.x += (hash(float2(row, tick), 0) - 0.5) * 0.35 * hump * step(0.5, hash(float2(row, tick + 5.0), 0));
        float pick = step(hash(float2(row, tick + 2.0), 0), t), s = 0.018 * hump;
        float3 ca = float3(A.sample(mirror, p + float2(s, 0)).r, A.sample(mirror, p).g, A.sample(mirror, p - float2(s, 0)).b);
        float3 cb = float3(B.sample(mirror, p + float2(s, 0)).r, B.sample(mirror, p).g, B.sample(mirror, p - float2(s, 0)).b);
        col = mix(ca, cb, t <= 0.0 ? 0.0 : t >= 1.0 ? 1.0 : pick); break;
    }
    case 8: {
        float glow = smoothstep(0.75, 0.0, abs(uv.x + 0.25 * fbm(uv * 3.0) - (1.7 * t - 0.25)));
        col = mix(a, b, e);
        col = 1.0 - (1.0 - col) * (1.0 - clamp(glow * hump * float3(1.3, 0.75, 0.3), 0.0, 1.0)); break;
    }
    case 9: {
        col = 0;
        for (int i = 0; i < 40; i++) {
            float r = sqrt((i + 0.5) / 40.0) * 0.06 * hump, g = i * 2.39996 + jitter * 0.6;
            float2 p = uv + r * float2(cos(g), sin(g) * aspect);
            col += mix(A.sample(mirror, p).rgb, B.sample(mirror, p).rgb, e);
        }
        col /= 40.0; break;
    }
    case 10: {
        float n = fbm(uv * float2(5.0 * aspect, 5.0)) * 0.75 + 0.25 * length(uv - 0.5);
        float d = n - (t * 1.25 - 0.15);
        col = d > 0 ? a : b;
        float rim = smoothstep(0.07, 0.0, abs(d)) * smoothstep(0.0, 0.05, t) * smoothstep(1.0, 0.95, t);
        col = mix(col, float3(1.0, 0.45 + 0.4 * rim, 0.10), rim);
        col *= d > 0 ? mix(1.0, smoothstep(0.0, 0.16, d) * 0.7 + 0.3, smoothstep(0.0, 0.05, t)) : 1.0; break;
    }
    case 11: {
        float r = length((uv - 0.5) * float2(aspect, 1)), full = 0.5 * length(float2(aspect, 1));
        col = mix(b, a, smoothstep(-0.012, 0.012, r - e * (full + 0.03) + 0.012)); break;
    }
    default: col = mix(a, b, e);
    }
    out.write(float4(col, 1), gid);
}

// place: centro x, y, ancho, alto en el lienzo
kernel void title(texture2d<float> text [[texture(0)]], texture2d<float, access::read_write> out [[texture(1)]],
                  constant float4 &place [[buffer(0)]], constant float4 &info [[buffer(1)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = ((float2(gid) + 0.5) * info.yz - place.xy) / place.zw + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0)) return;
    float4 s = text.sample(smp, uv) * info.x;           // alfa premultiplicado
    out.write(float4(out.read(gid).rgb * (1.0 - s.a) + s.rgb, 1), gid);
}

// Conversion para generar cuadros intermedios (sin tocar la curva Log/HLG)
kernel void toRGB(texture2d<float> yT [[texture(0)]], texture2d<float> cT [[texture(1)]],
                  texture2d<float, access::write> out [[texture(2)]], constant int &wide [[buffer(0)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    out.write(float4(decode(yT, cT, uv, wide), 1), gid);
}
kernel void toYUV(texture2d<float> rgb [[texture(0)]], texture2d<float, access::write> yT [[texture(1)]],
                  texture2d<float, access::write> cT [[texture(2)]], constant int &wide [[buffer(0)]],
                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= cT.get_width() || gid.y >= cT.get_height()) return;
    float3 k = wide ? float3(0.2627, 0.6780, 0.0593) : float3(0.2126, 0.7152, 0.0722);
    float3 a = rgb.read(uint2(gid.x * 2, gid.y)).rgb, b = rgb.read(uint2(gid.x * 2 + 1, gid.y)).rgb, m = (a + b) * 0.5;
    yT.write(float4((dot(a, k) * 56064.0 + 4096.0) / 65535.0), uint2(gid.x * 2, gid.y));
    yT.write(float4((dot(b, k) * 56064.0 + 4096.0) / 65535.0), uint2(gid.x * 2 + 1, gid.y));
    float y = dot(m, k);
    float2 c = float2((m.b - y) / (2.0 * (1.0 - k.b)), (m.r - y) / (2.0 * (1.0 - k.r)));
    cT.write(float4((c * 57344.0 + 32768.0) / 65535.0, 0, 0), gid);
}
"""
