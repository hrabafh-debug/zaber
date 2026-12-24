// The app's own three-dimensional objects. Traces light rays on the graphics chip.
// Usage: swift scripts/render-art.swift Support/Art [name…]
import AppKit
import Metal

let shader = #"""
#include <metal_stdlib>
using namespace metal;
struct Params { uint object, side, first, count; float4 top, mid, low, rim; float2 tilt; };
struct Hit { float d; int m; };           // 0 jelly, 1 white symbol, 2 back sheet
constant float PI = 3.14159265;

uint hash(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x; }
struct Rng { uint s; float next() { s = hash(s + 0x9e3779b9u); return float(s >> 8) / 16777216.0; } };

float rbox(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r; }
float seg(float2 p, float2 a, float2 b, float r) { float2 pa = p - a, ba = b - a; return length(pa - ba * saturate(dot(pa, ba) / dot(ba, ba))) - r; }
float2 rot(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
/// A regular n-gon with rounded corners.
float poly(float2 p, float n, float r, float round) {
    float a = atan2(p.x, p.y), k = PI / n;
    a = abs(fmod(a + 20.0 * k + k, 2.0 * k) - k);
    float2 q = length(p) * float2(cos(a), sin(a)); float inr = (r - round) * cos(k), half_ = (r - round) * sin(k);
    float2 e = float2(q.x - inr, max(q.y - half_, 0.0));
    return (e.x < 0 ? e.x : length(e)) - round;
}
/// Extrudes a shape into depth with a rounded edge and a slightly domed face.
float ext(float d2, float z, float h, float r, float dome) {
    h += dome * (1.0 - exp(min(d2, 0.0) * 2.2));
    float2 w = float2(d2 + r, abs(z) - h + r);
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - r;
}
float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }
void add(thread Hit &h, float d, int m) { if (d < h.d) { h.d = d; h.m = m; } }

/// The jelly outline. Its sides are slightly convex.
float outline(float2 p, uint o) {
    switch (o) {
        case 0: { float2 a = abs(p) / 1.5; float k = pow(pow(a.x, 3.4) + pow(a.y, 3.4), 1 / 3.4); return (k - 1) * 1.5 * 0.86; }
        case 1: return length(p) - 1.52;
        case 2: return mix(poly(p, 8, 1.66, 0.5), length(p) - 1.54, 0.3);
        case 3: return mix(poly(p + float2(0, 0.08), 5, 1.80, 0.7), length(p + float2(0, 0.04)) - 1.50, 0.35);
        case 8: return length(p) - 1.52;
        default: return rbox(p, float2(1.5), 0.62);
    }
}
constant float HALF = 0.29, BEVEL = 0.08;
float base(float3 p, uint o) { return ext(outline(p.xy, o), p.z, HALF, BEVEL, 0.05); }
float photo(float2 q) {
    // Photo: a frame with a cutout containing a sun and a hill.
    float hill = min(poly((q - float2(0.16, -0.30)) * float2(1, -1), 3, 0.48, 0.08), poly((q - float2(-0.24, -0.36)) * float2(1, -1), 3, 0.36, 0.08));
    float hole = max(rbox(q, float2(0.56, 0.38), 0.10), -min(hill, length(q - float2(-0.26, 0.14)) - 0.10));
    return max(rbox(q, float2(0.74, 0.56), 0.20), -hole);
}
/// Shifts the symbol so it sits at the center of the face once tilted. Verified by measuring, not by eye.
constant float2 SHIFT[9] = { float2(0, -0.14), float2(-0.155, -0.15), float2(0, -0.16), float2(0, -0.29), float2(0, -0.045), float2(0, -0.06), float2(0, -0.03), float2(0, 0.0), float2(0, 0.0) };
Hit map(float3 p, uint o) {
    Hit h = { 1e5, 0 }; add(h, base(p, o), 0);
    if (o == 8) return h;                 // round button, the app writes the label
    float z = p.z - HALF - 0.04; float2 q = p.xy - SHIFT[o]; float g, thick = 0.17;
    if (o == 0) {
        // Camera: a groove separates the lens.
        g = smin(rbox(q + float2(0, 0.10), float2(0.86, 0.56), 0.22), rbox(q - float2(0, 0.46), float2(0.36, 0.20), 0.12), 0.14);
        float2 c = q + float2(0, 0.10);
        g = max(g, -(abs(length(c) - 0.33) - 0.062));
        g = max(g, 0.07 - length(q - float2(0.62, 0.22)));
    } else if (o == 1) {
        float2 t = q - float2(0.08, 0); g = poly(float2(t.y, -t.x), 3, 0.80, 0.22);
    } else if (o == 2) {
        // Globe: a solid disc, the meridians and parallels are grooves.
        float r = length(q); float2 e = float2(q.x / 0.42, q.y); float k = length(e);
        float cuts = abs(k * (k - 0.80) / max(length(float2(e.x / 0.42, e.y)), 0.01));
        cuts = min(cuts, abs(abs(q.y) - 0.27)); g = max(r - 0.80, 0.042 - cuts) * 0.8;
    } else if (o == 3) {
        add(h, ext(rbox(rot(q - float2(0.16, 0.24), 0.16), float2(0.70, 0.52), 0.20), z - 0.02, 0.10, 0.08, 0), 2);
        q -= float2(-0.10, -0.12); z -= 0.17; g = photo(q); thick = 0.13;
    } else if (o == 4) {
        float2 a = abs(q); float w = 0.78;
        g = min(a.x, a.y) > 0.30 ? abs(rbox(q, float2(w), 0.28)) : min(length(a - float2(0.30, w)), length(a - float2(w, 0.30)));
        g = min(g - 0.14, length(q) - 0.25);
    } else if (o == 5) {
        g = max(rbox(q, float2(1.0, 0.82), 0.26), -rbox(q - float2(0, -0.18), float2(0.76, 0.42), 0.12));
        for (int i = 0; i < 3; i++) g = max(g, 0.085 - length(q - float2(-0.66 + 0.25 * i, 0.53)));
    } else if (o == 6) {
        g = max(rbox(q - float2(0, 0.18), float2(1.02, 0.70), 0.22), -rbox(q - float2(0, 0.18), float2(0.80, 0.48), 0.1));
        g = min(g, smin(rbox(q - float2(0, -0.64), float2(0.17, 0.2), 0.04), rbox(q - float2(0, -0.86), float2(0.50, 0.105), 0.1), 0.12));
    } else {
        g = smin(seg(q, float2(0, 0.80), float2(0, -0.74), 0.17), min(seg(q, float2(-0.58, -0.18), float2(0, -0.76), 0.17), seg(q, float2(0.58, -0.18), float2(0, -0.76), 0.17)), 0.1);
    }
    add(h, ext(g, z, thick, o == 2 ? 0.065 : 0.10, 0.03) * 0.92, 1);
    return h;
}
float3 normal(float3 p, uint o) {
    float2 e = float2(0.0012, -0.0012);
    return normalize(e.xyy * map(p + e.xyy, o).d + e.yyx * map(p + e.yyx, o).d + e.yxy * map(p + e.yxy, o).d + e.xxx * map(p + e.xxx, o).d);
}
/// A soft rectangular light.
float panel(float3 d, float3 c, float2 size, float soft) {
    c = normalize(c); if (dot(d, c) <= 0) return 0;
    float3 u = normalize(cross(float3(0, 1, 0.001), c)), v = cross(c, u); d /= dot(d, c);
    float2 q = abs(float2(dot(d, u), dot(d, v))) - size;
    return smoothstep(soft, -soft, max(q.x, q.y));
}
float3 studio(float3 d, float3 rim) {
    float up = d.y * 0.5 + 0.5;
    float3 c = mix(float3(0.05, 0.035, 0.09), float3(0.42, 0.40, 0.52), smoothstep(0.05, 1.0, up));
    c += float3(1.0, 0.98, 1.0) * 6.5 * panel(d, float3(-0.55, 1.0, 0.75), float2(0.62, 0.30), 0.16);
    c += float3(1.0, 0.99, 1.0) * 4.0 * panel(d, float3(0.35, 1.0, -0.35), float2(0.9, 0.22), 0.14);
    c += rim * 2.4 * panel(d, float3(1.0, 0.12, 0.10), float2(0.18, 0.9), 0.16);
    c += rim * 1.3 * panel(d, float3(-1.0, -0.25, 0.05), float2(0.22, 0.8), 0.2);
    c += rim * 0.7 * panel(d, float3(0.1, -1.0, 0.25), float2(0.9, 0.35), 0.3);
    return c;
}
bool march(float3 ro, float3 rd, uint o, thread float &t, thread Hit &h, float far) {
    t = 0; for (int i = 0; i < 170 && t < far; i++) { h = map(ro + rd * t, o); if (h.d < 0.0006) return true; t += h.d * 0.85; }
    return false;
}
float3 cosine(float3 n, thread Rng &r) {
    float a = 2 * PI * r.next(), z = 1 - 2 * r.next(); return normalize(n + 0.999 * float3(sqrt(max(0.0, 1 - z * z)) * float2(cos(a), sin(a)), z));
}
float3 ramp(constant Params &p, float y) { float t = saturate(0.5 - y / 3.0); return t < 0.5 ? mix(p.top.rgb, p.mid.rgb, smoothstep(0.0, 1.0, t * 2)) : mix(p.mid.rgb, p.low.rgb, smoothstep(0.0, 1.0, t * 2 - 1)); }
float fresnel(float c, float f0) { return f0 + (1 - f0) * pow(1 - saturate(c), 5.0); }

/// Jelly: a light core at the top, rich depth at the bottom, smoky transparency in the corners, a glowing edge around.
float4 jelly(float3 p, float3 n, constant Params &P) {
    float e = outline(p.xy, P.object), x = p.x, y = p.y; bool tile = P.mid.w > 0.5;
    float down = saturate((0.85 - y + 0.10 * x * x) / 1.55);
    bool button = P.object == 8; if (button) down = saturate((1.12 - y + 0.10 * x * x) / 1.25);   // the label lies on a rich color
    float blend = smoothstep(0.0, 1.0, down); float3 c = mix(mix(P.top.rgb, P.mid.rgb, blend), mix(P.mid.rgb, P.low.rgb, blend), blend);
    float a = mix(0.80, 0.93, down);
    float bloom = exp(-(x * x * 0.9 + (y - 0.95) * (y - 0.95) * 2.4)); if (button) bloom = exp(-(x * x * 0.9 + (y - 1.25) * (y - 1.25) * 6.0)); c = mix(c, mix(P.top.rgb, P.rim.rgb, 0.35), bloom * 0.75);
    if (button) {
        // The button isn't see-through, so the label has the same backing everywhere. The light from the right stays.
        float haze = smoothstep(0.50, 1.55, x + 0.25 * y) * smoothstep(-1.0, 0.1, y);
        c = mix(c, mix(P.top.rgb, P.rim.rgb, 0.3), haze * 0.4); a = 1;
    } else if (tile) a = 1;
    else {
        // Smoke along the top edge and in the upper corners.
        float smoke = smoothstep(-0.46, -0.12, e) * smoothstep(-0.15, 0.75, y) * mix(0.55, 1.0, smoothstep(0.15, 0.8, abs(x)));
        c = mix(c, mix(P.low.rgb, P.rim.rgb, 0.16), smoke * 0.85); a = mix(a, 0.42, smoke);
        // Light leaning in from the right.
        float haze = smoothstep(0.50, 1.55, x + 0.25 * y) * smoothstep(-1.0, 0.1, y);
        c = mix(c, mix(P.top.rgb, P.rim.rgb, 0.5), haze * 0.55); a = mix(a, 0.62, haze * 0.7);
    }
    // A thin edge: light at the top, rich at the bottom.
    float3 glow = mix(mix(P.top.rgb, P.rim.rgb, 0.45), mix(P.mid.rgb, P.rim.rgb, 0.28), down);
    float line = exp(-pow((e + BEVEL * 0.72) / 0.013, 2.0)), outer = smoothstep(-BEVEL, -BEVEL * 0.3, e) * smoothstep(0.35, 0.6, n.z);
    c = mix(c, mix(P.mid.rgb, P.low.rgb, down), outer * 0.7); a = mix(a, 0.95, outer);
    c = mix(c, glow, line * 0.85); a = max(a, line * 0.95);
    // Thickness: dark under the edge, smoky and translucent toward the back.
    float wall = 1 - smoothstep(0.15, 0.5, n.z);
    if (wall > 0) {
        float depth = saturate((HALF - p.z) / (2 * HALF));
        float3 side = mix(P.low.rgb * 0.30, mix(P.low.rgb, P.mid.rgb, 0.55), smoothstep(0.10, 0.95, depth));
        side = mix(side, glow, smoothstep(0.86, 1.0, depth) * 0.45);
        c = mix(c, side, wall); a = mix(a, tile ? 1.0 : mix(0.95, 0.72, smoothstep(0.1, 0.8, depth)), wall);
    }
    return float4(c, a);
}
/// A color already multiplied by its opacity; the window background shows through translucent jelly.
float3 trace(float3 ro, float3 rd, constant Params &P, thread Rng &rng, thread float &alpha) {
    float3 sum = 0, weight = 1; alpha = 0;
    for (int bounce = 0; bounce < 4; bounce++) {
        float t; Hit h;
        if (!march(ro, rd, P.object, t, h, 20)) { if (bounce > 0) sum += weight * studio(rd, P.rim.rgb); break; }
        float3 p = ro + rd * t, n = normal(p, P.object); float cosv = saturate(dot(n, -rd));
        if (h.m == 0) {
            float4 body = jelly(p, n, P);
            if (bounce > 0) { sum += weight * body.rgb * 0.9; break; }
            // A soft shadow of the symbol from above and darkening right next to it.
            float t2; Hit h2; float shade = 1;
            float3 l = normalize(float3(-0.10, 1.0, 0.95) + 0.42 * cosine(n, rng));
            if (march(p + n * 0.006, l, P.object, t2, h2, 3) && h2.m != 0) shade *= 0.42;
            if (march(p + n * 0.006, cosine(n, rng), P.object, t2, h2, 1.2) && h2.m != 0) shade *= 0.6;
            float f = fresnel(cosv, 0.03); float3 m = min(studio(normalize(reflect(rd, n) + 0.12 * cosine(n, rng)), P.rim.rgb), 3.0);
            alpha = min(1.0, max(body.a, (1 - shade) * 0.8) + f);
            return body.rgb * shade * alpha + m * f;
        }
        if (bounce == 0) alpha = 1;
        // A matte white symbol that picks up the jelly color at the bottom.
        float3 color = mix(mix(P.mid.rgb, P.rim.rgb, 0.58), float3(0.95), smoothstep(-0.95, 0.18, p.y));
        if (h.m == 2) color = mix(P.mid.rgb, P.rim.rgb, 0.45);
        if (rng.next() < fresnel(cosv, 0.03)) { rd = normalize(reflect(rd, n) + 0.4 * (cosine(n, rng) - n)); ro = p + n * 0.003; if (dot(rd, n) <= 0) break; continue; }
        weight *= color; rd = cosine(n, rng); ro = p + n * 0.003;
        sum += weight * 0.24 * mix(float3(1), P.rim.rgb, 0.4);
        if (bounce == 3) sum += weight * 0.25;
    }
    return sum;
}
float3x3 view(float2 a) {
    float cx = cos(a.x), sx = sin(a.x), cy = cos(a.y), sy = sin(a.y);
    return float3x3(float3(cy, 0, sy), float3(0, 1, 0), float3(-sy, 0, cy)) * float3x3(float3(1, 0, 0), float3(0, cx, -sx), float3(0, sx, cx));
}
kernel void render(device float4 *out [[buffer(0)]], constant Params &P [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint index = id.y * P.side + id.x; Rng rng = { hash(index * 1973u + P.first * 9277u + 7u) };
    float3x3 m = view(P.tilt); float4 total = 0;
    for (uint s = 0; s < P.count; s++) {
        float2 j = float2(rng.next(), rng.next()), uv = ((float2(id) + j) / float(P.side) * 2 - 1) * float2(1, -1);
        float3 rd = m * normalize(float3(uv * 0.2309, -1)), ro = m * float3(0, 0, 8.9);
        float a; float3 c = trace(ro, rd, P, rng, a); total += float4(min(c, 8.0), a);
    }
    out[index] += total;
}
"""#

struct Params { var object, side, first, count: UInt32; var top, mid, low, rim: SIMD4<Float>; var tilt: SIMD2<Float> }
func linear(_ hex: UInt32, _ w: Float = 1) -> SIMD4<Float> {
    func f(_ v: UInt32) -> Float { pow(Float(v & 255) / 255, 2.2) }
    return SIMD4(f(hex >> 16), f(hex >> 8), f(hex), w)
}
/// Jelly colors from top to bottom and the edge color. Small options are opaque and have the color of the screen they lie on.
let violet: ([UInt32], UInt32) = ([0xC79BFF, 0x8A4BE6, 0x4F1FB4], 0xEBDDFF)
let amber: ([UInt32], UInt32) = ([0xFFC07A, 0xF0803A, 0xB8401C], 0xFFEBD2)
let choices: [(String, UInt32)] = [("area", 4), ("window", 5), ("screen", 6), ("scroll", 7)]
/// Round button: the same jelly as the screen's object, with a darker center for the white label.
let buttons: [(String, [UInt32], UInt32)] = [("home", [0xFF8FD6, 0xB01C8C, 0x5A0A88], 0xFFD9F4), ("recording", [0xFFC47C, 0xC8451A, 0x861210], 0xFFE6C4), ("web", [0x7FD8EE, 0x1B66BE, 0x0A1290], 0xC8F2FF)]
let objects: [(name: String, id: UInt32, colors: [UInt32], rim: UInt32, tile: Bool)] = [
    ("home", 0, [0xFF8FD6, 0xDB2BA8, 0x6A0C9C], 0xFFD9F4, false),
    ("recording", 1, [0xFFC47C, 0xE8622A, 0x8E1410], 0xFFE6C4, false),
    ("web", 2, [0x7FD8EE, 0x2C86D8, 0x0A12A6], 0xC8F2FF, false),
    ("all", 3, [0x8CEBCB, 0x169A92, 0x06405E], 0xCFFBEF, false),
] + choices.map { ($0.0 + "-home", $0.1, violet.0, violet.1, true) } + choices.map { ($0.0 + "-recording", $0.1, amber.0, amber.1, true) } + buttons.map { ("button-" + $0.0, 8, $0.1, $0.2, true) }
let folder = URL(filePath: CommandLine.arguments[1]), wanted = CommandLine.arguments.dropFirst(2)
let samples = UInt32(ProcessInfo.processInfo.environment["VZORKU"] ?? "640")!
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let pipeline = try device.makeComputePipelineState(function: device.makeLibrary(source: shader, options: nil).makeFunction(name: "render")!)
for item in objects where wanted.isEmpty || wanted.contains(item.name) {
    let round = item.id == 8, side = round ? 512 : item.tile ? 256 : 1024
    let buffer = device.makeBuffer(length: side * side * 16)!; memset(buffer.contents(), 0, buffer.length)
    var done: UInt32 = 0
    while done < samples {
        let count = min(16, samples - done)
        var p = Params(object: item.id, side: UInt32(side), first: done, count: count, top: linear(item.colors[0]), mid: linear(item.colors[1], item.tile ? 1 : 0), low: linear(item.colors[2]), rim: linear(item.rim),
                       tilt: round ? SIMD2(-0.40, 0) : item.tile ? SIMD2(-0.16, 0) : SIMD2(-0.46, 0))
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline); encoder.setBuffer(buffer, offset: 0, index: 0); encoder.setBytes(&p, length: MemoryLayout<Params>.stride, index: 1)
        encoder.dispatchThreads(MTLSize(width: side, height: side, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 16, depth: 1))
        encoder.endEncoding(); commands.commit(); commands.waitUntilCompleted()
        if let error = commands.error { fatalError("\(error)") }
        done += count
    }
    let pixels = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: side * side)
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    for i in 0..<side * side {
        let v = pixels[i] / Float(samples), a = min(1, v.w); guard a > 0 else { continue }
        let grey = (v.x * 0.25 + v.y * 0.65 + v.z * 0.1)
        for k in 0..<3 {
            // Gently compresses highlights, colors stay rich.
            let x = max(0, (grey + (v[k] - grey) * 1.10) / a), y = x < 0.7 ? x : 0.7 + 0.3 * (1 - exp(-(x - 0.7) / 0.6))
            bytes[i * 4 + k] = UInt8(min(255, pow(y, 1 / 2.2) * a * 255 + 0.5))
        }
        bytes[i * 4 + 3] = UInt8(a * 255 + 0.5)
    }
    let context = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Crop exactly around the body: the image center is the object's center.
    var left = side, right = 0, top = side, bottom = 0
    for y in 0..<side { for x in 0..<side where bytes[(y * side + x) * 4 + 3] > 100 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) } }
    let edge = max(right - left, bottom - top) + 5, square = CGRect(x: (left + right + 1 - edge) / 2, y: (top + bottom + 1 - edge) / 2, width: edge, height: edge)
    try NSBitmapImageRep(cgImage: context.makeImage()!.cropping(to: square)!).representation(using: .png, properties: [:])!.write(to: folder.appending(path: "\(item.name).png"))
    print(item.name)
}
