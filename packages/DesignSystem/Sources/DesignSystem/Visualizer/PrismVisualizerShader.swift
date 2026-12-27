import Foundation
#if canImport(Metal)
import Metal
#endif
import RevAMPedDomain

/// Candidate: five float4 values and six float2/uint2 streams; fresh mixed ABI proof required.
struct PrismVisualizerUniforms {
    var primary: SIMD4<Float>
    var secondary: SIMD4<Float>
    var accent: SIMD4<Float>
    var motion: SIMD4<Float>
    var viewport: SIMD4<Float>
    var vortex = PrismNoiseUniform()
    var topography = PrismNoiseUniform()
    var nebula = PrismNoiseUniform()
    var glassX = PrismNoiseUniform()
    var glassY = PrismNoiseUniform()
    var ink = PrismNoiseUniform()

    init(palette: ArtworkPalette?, style: PrismVisualizerStyle = .luminousSilk,
         colors: PrismVisualizerColors? = nil, width: Int, height: Int) {
        let swatches = colors ?? palette.map { PrismVisualizerColors(artworkPalette: $0) }
            ?? PrismVisualizerColors(primary: ArtworkColor(red: 0.22, green: 0.39, blue: 0.96),
                                     secondary: ArtworkColor(red: 0.84, green: 0.22, blue: 0.69),
                                     accent: ArtworkColor(red: 0.95, green: 0.69, blue: 0.24))
        primary = Self.linearColor(swatches.primary)
        secondary = Self.linearColor(swatches.secondary)
        accent = Self.linearColor(swatches.accent)
        motion = .zero
        viewport = SIMD4(Float(width), Float(height), Float(style.shaderIndex), 0)
    }

    private static func linearColor(_ color: ArtworkColor) -> SIMD4<Float> {
        func linear(_ value: Double) -> Float {
            Float(value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
        }
        return SIMD4(linear(color.red), linear(color.green), linear(color.blue), 1)
    }
}

#if canImport(Metal)
/// Immutable Metal 3 objects; Metal declares these interfaces safe to pass across threads.
struct PrismMetalResources: Sendable {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    @concurrent static func make() async throws -> Self {
        try Task.checkCancellation()
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(maxCommandBufferCount: 3) else {
            throw PrismVisualizerFailure.unavailable
        }
        let library = try await device.makeLibrary(source: PrismVisualizerShader.source, options: nil)
        try Task.checkCancellation()
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "prismVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "prismFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        try Task.checkCancellation()
        return Self(device: device, queue: queue, pipeline: pipeline)
    }
}

enum PrismVisualizerFailure: Error { case unavailable }

enum PrismVisualizerShader {
    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct PrismNoise { float2 fraction; uint2 origin; };
    struct PrismUniforms {
        float4 primary;
        float4 secondary;
        float4 accent;
        float4 motion;   // bounded angular turns, measured RMS, measured peak, measurements present
        float4 viewport; // actual width, actual height, fixed style index, bounded colour turns
        PrismNoise vortex;
        PrismNoise topography;
        PrismNoise nebula;
        PrismNoise glassX;
        PrismNoise glassY;
        PrismNoise ink;
    };
    struct PrismVertex { float4 position [[position]]; float2 uv; };

    vertex PrismVertex prismVertex(uint index [[vertex_id]]) {
        const float2 points[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        PrismVertex result;
        result.position = float4(points[index], 0.0, 1.0);
        result.uv = float2(points[index].x * 0.5 + 0.5, 0.5 - points[index].y * 0.5);
        return result;
    }

    float prismBand(float distance, float width) {
        float w = max(width, 0.001);
        return exp(-distance * distance / (w * w));
    }

    float2 prismRotate(float2 p, float angle) {
        float c = cos(angle), s = sin(angle);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    float prismHash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float prismNoise(float2 p) {
        float2 cell = floor(p), fraction = fract(p);
        float2 w = fraction * fraction * (3.0 - 2.0 * fraction);
        return mix(mix(prismHash(cell), prismHash(cell + float2(1.0, 0.0)), w.x),
                   mix(prismHash(cell + float2(0.0, 1.0)), prismHash(cell + 1.0), w.x), w.y);
    }

    // Candidate field: integer identity is invariant under signed lattice rebasing.
    uint prismIntegerMix(uint value) {
        value ^= value >> 16;
        value *= 0x7feb352du;
        value ^= value >> 15;
        value *= 0x846ca68bu;
        return value ^ (value >> 16);
    }

    uint prismCornerWord(uint2 corner) {
        return prismIntegerMix(prismIntegerMix(corner.x ^ 0x9e3779b9u) ^
                               prismIntegerMix(corner.y ^ 0x85ebca6bu));
    }

    float prismIntegerHash(uint2 corner) {
        // Top 24 bits convert exactly; the power-of-two scale produces [0, 1).
        return float(prismCornerWord(corner) >> 8) * (1.0f / 16777216.0f);
    }

    uint2 prismTranslatedCorner(int2 local, uint2 origin) {
        // Explicit per-component signed-to-unsigned conversion is modulo 2^32.
        return origin + uint2(uint(local.x), uint(local.y));
    }

    float prismTranslatedNoise(float2 p, PrismNoise translation) {
        float2 q = p + translation.fraction;
        int2 cell = int2(floor(q));
        float2 fraction = fract(q);
        float2 w = fraction * fraction * (3.0 - 2.0 * fraction);
        float a = prismIntegerHash(prismTranslatedCorner(cell, translation.origin));
        float b = prismIntegerHash(prismTranslatedCorner(cell + int2(1, 0), translation.origin));
        float c = prismIntegerHash(prismTranslatedCorner(cell + int2(0, 1), translation.origin));
        float d = prismIntegerHash(prismTranslatedCorner(cell + int2(1, 1), translation.origin));
        return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
    }

    float prismAngle(constant PrismUniforms &clock, uint hundredths) {
        return 6.283185307179586f * fract(clock.motion.x * float(hundredths));
    }

    float prismColorPhase(constant PrismUniforms &clock, uint thousandths) {
        return fract(clock.viewport.w * float(thousandths));
    }

    // A continuous three-swatch gradient; these are colour weights, not invented spectrum data.
    float3 prismTint(float phase) {
        float3 weights = max(0.5 + 0.5 * cos(6.2831853 * (phase - float3(0.0, 0.3333333, 0.6666667))), float3(0.0));
        // Preserve each chosen hue at its colour stop while keeping smooth blends between stops.
        weights *= weights * weights;
        return weights / max(dot(weights, float3(1.0)), 0.001);
    }

    float2 prismCellSeed(float2 cell, constant PrismUniforms &clock) {
        float2 seed = float2(prismHash(cell), prismHash(cell + float2(47.2, 13.7)));
        return 0.5 + 0.25 * sin(seed * 6.2831853 + prismAngle(clock, 18u) + float2(0.0, 1.3));
    }

    float3 luminousSilk(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint layer = 0; layer < 5; ++layer) {
            float phase = float(layer) * 0.71;
            float sweep = sin(p.x * 2.4 + prismAngle(clock, 100u) + phase) * (0.15 + level * 0.075);
            sweep += cos(p.x * 4.1 - prismAngle(clock, 67u) + phase * 1.3) * 0.065;
            sweep += (float(layer) - 2.0) * 0.065;
            float distance = p.y - sweep;
            float width = 0.042 + float(layer) * 0.006 + crest * 0.026;
            float glow = exp(-distance * distance / (width * width * 4.0));
            float fold = sin(distance * 190.0 + p.x * 4.0 + phase + prismAngle(clock, 20u)) * 0.5 + 0.5;
            float silk = pow(fold, 8.0) * exp(-distance * distance / (width * width * 1.9));
            float fade = (1.0 - smoothstep(0.3, 1.1, abs(p.x))) * (0.48 + 0.52 * sin(p.x * 1.4 + phase + 1.9));
            float amount = (glow * 0.15 + silk * 0.24) * fade;
            float mixPosition = saturate((p.x * 0.56 + 0.5) * 0.7 + float(layer) * 0.095);
            float accent = saturate(sin(p.x * 1.2 + phase + prismAngle(clock, 13u)) * 0.36 + 0.24);
            field += float3((1.0 - mixPosition) * (1.0 - accent), mixPosition * (1.0 - accent), accent) * amount;
        }
        return field;
    }

    float3 chromaticEstuary(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        float separation = smoothstep(-0.72, -0.24, p.x) * (1.0 - smoothstep(0.28, 0.74, p.x));
        float sweep = sin(p.x * 3.4 - prismAngle(clock, 55u)) * 0.065;
        float streamGain = 0.62 + separation * 0.38;
        for (uint i = 0; i < 4; ++i) {
            float lane = float(i) - 1.5;
            float stream = sweep + separation * (lane * 0.18 + sin(p.x * 3.4 - prismAngle(clock, 55u) + lane) * 0.022);
            float distance = p.y - stream;
            float body = prismBand(distance, 0.035 + level * 0.014);
            float braid = prismBand(distance + sin(p.x * 6.0 + prismAngle(clock, 100u) + lane) * 0.022, 0.014 + crest * 0.006);
            field += prismTint(p.x * 0.34 + float(i) * 0.22 + prismColorPhase(clock, 15u)) * (body * 0.14 + braid * 0.075) * streamGain;
        }
        return field;
    }

    float3 orbitLoom(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 7; ++i) {
            float layer = float(i);
            float2 centre = float2(-0.18 + 0.06 * sin(layer + prismAngle(clock, 22u)), 0.06 * cos(layer * 1.7 - prismAngle(clock, 20u)));
            float2 q = prismRotate(p - centre, layer * 0.38 + prismAngle(clock, 14u));
            q.y *= 1.36;
            float angle = atan2(q.y, q.x);
            float radius = 0.11 + layer * 0.045 + level * 0.018;
            float strand = prismBand(length(q) - radius, 0.009 + crest * 0.005);
            float weave = 0.35 + 0.65 * smoothstep(-0.55, 0.55, sin(angle * 3.0 + layer * 1.9 + prismAngle(clock, 100u)));
            field += prismTint(angle / 6.2831853 + layer * 0.17) * strand * weave * 0.37;
        }
        return field;
    }

    float3 prismTide(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 3; ++i) {
            float phase = float(i) * 1.7;
            float tide = p.y - 0.22 * sin(p.x * 2.0 + prismAngle(clock, 50u) + phase) - (float(i) - 1.0) * 0.21;
            float sheet = prismBand(tide, 0.15 + level * 0.035);
            float rim = prismBand(tide + 0.11, 0.012 + crest * 0.005);
            field += prismTint(p.x * 0.28 + phase * 0.14 + tide * 1.4) * (sheet * 0.23 + rim * 0.12);
        }
        return field;
    }

    float3 velvetVortex(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = p - float2(0.20, -0.08);
        float radius = length(q);
        float angle = atan2(q.y, q.x);
        float curl = angle * 2.0 - radius * 9.0 + prismAngle(clock, 58u);
        float fog = prismTranslatedNoise(prismRotate(q, prismAngle(clock, 8u)) * 4.0, clock.vortex);
        float arms = prismBand(sin(curl + fog * 1.7), 0.55 + level * 0.12);
        float falloff = exp(-radius * radius * 2.4);
        return prismTint(angle / 6.2831853 + radius * 0.7 + fog * 0.24) *
            (arms * 0.28 + fog * 0.10 + crest * arms * 0.035) * falloff;
    }

    float3 auroraLattice(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = p + float2(sin(p.y * 3.0 + prismAngle(clock, 30u)), sin(p.x * 3.8 - prismAngle(clock, 20u))) * 0.07;
        float across = prismBand(sin(q.x * 15.0 + sin(q.y * 4.0 + prismAngle(clock, 100u))), 0.15 + level * 0.04);
        float along = prismBand(sin(q.y * 19.0 - sin(q.x * 3.0 - prismAngle(clock, 70u))), 0.17 + crest * 0.04);
        return prismTint(q.x * 0.53 + q.y * 0.62 + prismColorPhase(clock, 25u)) *
            (across * 0.18 + along * 0.18 + across * along * 0.20);
    }

    float3 liquidPetals(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = p - float2(-0.08, 0.03);
        q.x *= 0.90;
        float radius = length(q), angle = atan2(q.y, q.x);
        float petal = 0.235 + cos(angle * 6.0 + prismAngle(clock, 23u)) * (0.065 + level * 0.022);
        float bloom = prismBand(radius - petal, 0.075);
        float inner = prismBand(radius - petal * 0.55, 0.025 + crest * 0.009);
        float fold = 0.5 + 0.5 * sin(angle * 6.0 + radius * 16.0 - prismAngle(clock, 32u));
        return prismTint(angle / 6.2831853 + radius * 1.1 + prismColorPhase(clock, 15u)) *
            (bloom * (0.20 + fold * 0.14) + inner * 0.18);
    }

    float3 neonDelta(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        float split = smoothstep(-0.42, 0.67, p.x);
        float stem = sin(p.x * 2.5 - prismAngle(clock, 42u)) * 0.11;
        for (uint i = 0; i < 6; ++i) {
            float fork = (float(i) - 2.5) * 0.092 * split;
            float distance = p.y - stem - fork - split * sin(p.x * 5.0 + float(i)) * 0.020;
            float core = prismBand(distance, 0.005 + crest * 0.005);
            float haze = prismBand(distance, 0.027 + level * 0.012);
            field += prismTint(float(i) * 0.15 + p.x * 0.28) * (core * 0.16 + haze * 0.08) * (0.4 + split * 0.6);
        }
        return field;
    }

    float3 haloDrift(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 4; ++i) {
            float layer = float(i);
            float2 centre = float2(sin(prismAngle(clock, 20u) + layer * 1.5) * 0.17, cos(prismAngle(clock, 16u) + layer) * 0.10);
            float2 q = prismRotate(p - centre, layer * 0.42);
            q.y *= 1.1 + layer * 0.12;
            float angle = atan2(q.y, q.x);
            float arc = smoothstep(-0.15, 0.65, sin(angle + layer * 1.8 + prismAngle(clock, 30u)));
            float distance = length(q) - 0.16 - layer * 0.060 - level * 0.014;
            float halo = prismBand(distance, 0.027 + crest * 0.007) * 0.30 + prismBand(distance, 0.08) * 0.06;
            field += prismTint(layer * 0.25 + angle / 6.2831853) * halo * arc;
        }
        return field;
    }

    float3 moltenTopography(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float elevation = p.y * 0.78 + sin(p.x * 4.0 + prismAngle(clock, 22u)) * 0.12;
        elevation += (prismTranslatedNoise(p * 3.1, clock.topography) - 0.5) * (0.28 + level * 0.035);
        float terrace = abs(fract(elevation * 7.0) - 0.5);
        float contour = prismBand(terrace, 0.045 + crest * 0.014);
        float shelf = smoothstep(0.02, 0.40, terrace) * 0.12;
        return prismTint(elevation * 1.25 + p.x * 0.09 + prismColorPhase(clock, 10u)) * (shelf + contour * 0.36);
    }

    float3 ribbonNebula(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = prismRotate(p, -0.62);
        float3 field = float3(0.0);
        for (uint i = 0; i < 4; ++i) {
            float layer = float(i);
            float wisp = prismTranslatedNoise(q * float2(2.5, 6.0) + float2(0.0, layer * 4.0), clock.nebula);
            float axis = q.y - (layer - 1.5) * 0.13 - sin(q.x * 3.4 + layer + prismAngle(clock, 30u)) * 0.030;
            float width = (0.034 + level * 0.012) * (0.72 + wisp * 0.28);
            float ribbon = prismBand(axis, width);
            float fibre = prismBand(axis + sin(q.x * 9.0 + prismAngle(clock, 100u) + layer) * 0.020, 0.013);
            field += prismTint(q.x * 0.32 + layer * 0.21 + wisp * 0.14) *
                (ribbon * 0.16 + fibre * 0.080 + crest * fibre * 0.015) * (0.25 + wisp * 0.75);
        }
        return field;
    }

    float3 glassCurrent(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = p;
        q += float2(prismTranslatedNoise(p * 3.0, clock.glassX), prismTranslatedNoise(p * 3.0 + float2(8.0, 0.0), clock.glassY)) * 0.22;
        float interference = sin(q.x * 8.0 + q.y * 3.5 + sin(q.y * 5.0 - prismAngle(clock, 70u)));
        interference += sin(q.y * 11.0 - q.x * 2.8 + sin(q.x * 4.0 + prismAngle(clock, 60u)));
        float caustic = prismBand(interference, 0.12 + crest * 0.045);
        float flow = prismBand(interference, 0.60 + level * 0.12);
        return prismTint(q.x * 0.38 - q.y * 0.3 + interference * 0.13) * (caustic * 0.38 + flow * 0.075);
    }

    float3 colorKintsugi(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = p * 4.7 + float2(sin(p.y * 3.0 + prismAngle(clock, 14u)), cos(p.x * 2.7 - prismAngle(clock, 10u))) * 0.24;
        float2 baseCell = floor(q), local = fract(q), selectedCell = baseCell;
        float nearest = 100.0, second = 100.0;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                float2 offset = float2(float(x), float(y));
                float2 cell = baseCell + offset;
                float distance = length(offset + prismCellSeed(cell, clock) - local);
                if (distance < nearest) { second = nearest; nearest = distance; selectedCell = cell; }
                else { second = min(second, distance); }
            }
        }
        float seam = prismBand(second - nearest, 0.027 + crest * 0.012);
        float3 body = prismTint(prismHash(selectedCell) + p.x * 0.07) * (0.14 + level * 0.025 + nearest * 0.045);
        return body + float3(0.0, 0.0, seam * 0.33);
    }

    float3 sonarBloom(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float2 q = (p - float2(-0.22, 0.08)) * float2(0.88, 1.37);
        float angle = atan2(q.y, q.x);
        float radius = length(q) + sin(angle * 3.0 + prismAngle(clock, 22u)) * 0.021;
        float ripple = sin(radius * 35.0 - prismAngle(clock, 130u));
        float rings = prismBand(ripple, 0.14 + crest * 0.05);
        float wash = 0.5 + 0.5 * cos(radius * 13.0 - prismAngle(clock, 65u));
        float fade = 1.0 - smoothstep(0.25, 1.05, radius);
        return prismTint(radius * 0.85 + angle / 6.2831853 + prismColorPhase(clock, 25u)) *
            (rings * 0.30 + wash * (0.075 + level * 0.025)) * fade;
    }

    float3 gravityInk(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 3; ++i) {
            float layer = float(i);
            float2 cloudPosition = prismRotate(p * float2(4.5, 3.0), sin(prismAngle(clock, 12u) + layer) * 0.35);
            float cloud = prismTranslatedNoise(cloudPosition + float2(layer * 8.0, 0.0), clock.ink);
            float roll = sin(p.y * 6.0 - prismAngle(clock, 55u) + layer * 1.4 + sin(p.x * 7.0 + prismAngle(clock, 31u)) * 0.9);
            float axis = p.x - (layer - 1.0) * 0.47 - sin(p.y * 3.5 + prismAngle(clock, 22u) + layer) * 0.11 - roll * 0.045;
            float width = 0.10 + smoothstep(-0.5, 0.5, p.y) * 0.07 + cloud * 0.045 + level * 0.025;
            float plume = prismBand(axis, width);
            float curl = prismBand(sin(axis * 18.0 + p.y * 5.3 - prismAngle(clock, 48u) + cloud * 5.0), 0.32) * plume;
            float body = plume * (0.13 + cloud * 0.15 + crest * 0.025) + curl * 0.12;
            field += prismTint(layer * 0.30 + p.y * 0.33 + cloud * 0.20 + roll * 0.04) *
                body * (0.60 + (0.5 - p.y) * 0.4);
        }
        return field;
    }

    float3 chromaTesseract(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 3; ++i) {
            float layer = float(i);
            float2 q = prismRotate(p - float2((layer - 1.0) * 0.13, sin(prismAngle(clock, 18u) + layer) * 0.06), layer * 1.04 + prismAngle(clock, 13u));
            q.x += q.y * (0.38 * sin(prismAngle(clock, 24u) + layer));
            float plane = abs(q.x) * 0.78 + abs(q.y) * 1.25 - 0.34 - level * 0.025;
            float face = 1.0 - smoothstep(-0.015, 0.018, plane);
            float edge = prismBand(plane, 0.011 + crest * 0.005);
            float fold = q.x * 7.0 - q.y * 4.0 - prismAngle(clock, 60u) + sin(q.y * 7.0 + prismAngle(clock, 34u) + layer) * 1.2;
            float sheen = 0.5 + 0.5 * sin(fold);
            float colourFlow = layer * 0.33 + q.x * 0.58 - q.y * 0.38 + sin(fold) * 0.13 - prismColorPhase(clock, 50u);
            float3 faceTint = prismTint(colourFlow);
            float3 edgeTint = prismTint(layer * 0.33 + q.x * 0.22 - q.y * 0.15);
            field += faceTint * face * (0.085 + sheen * 0.105) + edgeTint * edge * 0.20;
        }
        return field;
    }

    float3 satinDunes(float2 p, constant PrismUniforms &clock, float level, float crest) {
        const float heights[6] = { -0.39, -0.25, -0.05, 0.11, 0.27, 0.44 };
        float3 field = float3(0.0);
        for (uint i = 0; i < 6; ++i) {
            float layer = float(i);
            float horizon = heights[i] + p.x * (0.11 + 0.10 * cos(layer * 0.7));
            horizon += sin(p.x * 2.3 + prismAngle(clock, 19u) + layer * 0.8) * (0.04 + 0.025 * sin(layer + 0.7));
            horizon += sin(p.x * 4.3 + prismAngle(clock, 14u) + layer) * 0.045;
            float depth = p.y - horizon;
            float dune = smoothstep(-0.008, 0.025 + level * 0.004, depth);
            float crestLine = prismBand(depth, 0.012 + crest * 0.004);
            float sheen = 0.5 + 0.5 * sin(p.x * 2.3 - prismAngle(clock, 29u) + sin(depth * 7.0 + layer));
            float3 tint = prismTint(layer * 0.14 + p.x * 0.23 + depth * 0.33 - prismColorPhase(clock, 15u));
            float3 surface = tint * (0.10 + sheen * 0.075 + saturate(depth) * 0.04);
            field = mix(field, surface, dune);
            field += tint * crestLine * 0.10;
        }
        return field;
    }

    float3 pulseMosaic(float2 p, constant PrismUniforms &clock, float level, float crest) {
        const float2 centres[6] = {
            float2(-0.67, -0.28), float2(-0.16, -0.14), float2(0.49, -0.27),
            float2(-0.52, 0.30), float2(0.10, 0.34), float2(0.64, 0.27)
        };
        const float2 radii[6] = {
            float2(0.25, 0.14), float2(0.28, 0.24), float2(0.29, 0.13),
            float2(0.33, 0.13), float2(0.20, 0.12), float2(0.22, 0.17)
        };
        float3 field = float3(0.0);
        for (uint i = 0; i < 6; ++i) {
            float layer = float(i);
            float2 drift = float2(sin(prismAngle(clock, 32u) + layer * 1.7), cos(prismAngle(clock, 27u) + layer * 2.1)) * 0.035;
            float angle = layer * 0.41 + sin(prismAngle(clock, 24u) + layer * 0.93) * 0.22;
            float2 q = prismRotate(p - centres[i] - drift, angle);
            q += float2(sin(q.y * 8.0 + prismAngle(clock, 40u) + layer), sin(q.x * 7.0 - prismAngle(clock, 31u) + layer)) * 0.016;
            float2 local = q / (radii[i] * (1.0 + level * 0.045));
            float radius = length(local);
            float boundary = 1.0 + sin(atan2(local.y, local.x) * 3.0 + layer + prismAngle(clock, 21u)) * 0.09;
            float island = 1.0 - smoothstep(boundary - 0.16, boundary + 0.025, radius);
            float fold = local.x * 2.2 + sin(local.y * 3.0 - prismAngle(clock, 43u) + layer) * 0.7;
            float sheen = 0.5 + 0.5 * sin(fold - prismAngle(clock, 32u));
            float rim = prismBand(radius - boundary + 0.06, 0.055 + crest * 0.01);
            float colourFlow = layer * 0.17 + local.x * 0.22 - local.y * 0.15 + sin(fold) * 0.11 - prismColorPhase(clock, 25u);
            field += prismTint(colourFlow) * island * (0.16 + sheen * 0.10 + rim * 0.06);
        }
        return field;
    }

    float3 polarFlame(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 4; ++i) {
            float layer = float(i);
            float rise = saturate(0.55 - p.y);
            float tip = sin(p.y * 5.0 + prismAngle(clock, 65u) + layer * 1.7) * 0.05 * (1.0 - rise);
            float axis = p.x - (layer - 1.5) * 0.27 - tip - sin(p.y * 2.4 - prismAngle(clock, 40u) + layer) * 0.09;
            float width = 0.018 + rise * (0.066 + layer * 0.004) + level * 0.010;
            float flame = prismBand(axis, width);
            float taper = smoothstep(-0.44 + layer * 0.028, 0.02, p.y);
            float ember = prismBand(axis, width * 0.28) * (0.5 + 0.5 * sin(p.y * 7.0 + prismAngle(clock, 40u) + layer));
            // The baseline core is ambient decoration; only the increment uses the supplied crest.
            field += prismTint(layer * 0.22 + p.y * 0.42 + prismColorPhase(clock, 18u)) * (flame * 0.24 + ember * (0.07 + crest * 0.07)) * taper;
        }
        return field;
    }

    float3 iridescentWake(float2 p, constant PrismUniforms &clock, float level, float crest) {
        float3 field = float3(0.0);
        for (uint i = 0; i < 3; ++i) {
            float layer = float(i), head = sin(prismAngle(clock, 24u) + layer * 1.9) * 0.55;
            float tail = p.x - head;
            float axis = p.y - sin(p.x * 2.1 - prismAngle(clock, 30u) + layer) * 0.13 - (layer - 1.0) * 0.17;
            float trail = exp(-abs(tail) * 1.8) * (1.0 - smoothstep(0.0, 0.12, tail));
            float wake = prismBand(axis, 0.026 + abs(tail) * 0.085 + level * 0.02);
            float edge = prismBand(axis + abs(tail) * 0.05, 0.008 + crest * 0.004);
            field += prismTint(tail * 0.35 + layer * 0.33 + prismColorPhase(clock, 20u)) * (wake * 0.25 + edge * 0.18) * trail;
        }
        return field;
    }

    fragment float4 prismFragment(PrismVertex in [[stage_in]], constant PrismUniforms &u [[buffer(0)]]) {
        float2 p = in.uv - 0.5;
        p.x *= u.viewport.x / max(u.viewport.y, 1.0);
        const float level = sqrt(saturate(u.motion.y)) * u.motion.w;
        const float crest = sqrt(saturate(u.motion.z)) * u.motion.w;
        float3 weights;
        switch (uint(clamp(u.viewport.z, 0.0, 19.0) + 0.5)) {
            case 0: weights = luminousSilk(p, u, level, crest); break;
            case 1: weights = chromaticEstuary(p, u, level, crest); break;
            case 2: weights = orbitLoom(p, u, level, crest); break;
            case 3: weights = prismTide(p, u, level, crest); break;
            case 4: weights = velvetVortex(p, u, level, crest); break;
            case 5: weights = auroraLattice(p, u, level, crest); break;
            case 6: weights = liquidPetals(p, u, level, crest); break;
            case 7: weights = neonDelta(p, u, level, crest); break;
            case 8: weights = haloDrift(p, u, level, crest); break;
            case 9: weights = moltenTopography(p, u, level, crest); break;
            case 10: weights = ribbonNebula(p, u, level, crest); break;
            case 11: weights = glassCurrent(p, u, level, crest); break;
            case 12: weights = colorKintsugi(p, u, level, crest); break;
            case 13: weights = sonarBloom(p, u, level, crest); break;
            case 14: weights = gravityInk(p, u, level, crest); break;
            case 15: weights = chromaTesseract(p, u, level, crest); break;
            case 16: weights = satinDunes(p, u, level, crest); break;
            case 17: weights = pulseMosaic(p, u, level, crest); break;
            case 18: weights = polarFlame(p, u, level, crest); break;
            default: weights = iridescentWake(p, u, level, crest); break;
        }
        const float paletteLuminance = dot((u.primary.rgb + u.secondary.rgb + u.accent.rgb) / 3.0,
                                          float3(0.2126, 0.7152, 0.0722));
        const float neutralHighlight = 0.055 * (1.0 - smoothstep(0.0, 0.10, paletteLuminance));
        float density = dot(weights, float3(1.0));
        float3 light = u.primary.rgb * weights.x + u.secondary.rgb * weights.y + u.accent.rgb * weights.z;
        light = light * (1.65 + level * 0.4) + neutralHighlight * density;
        float vignette = 1.0 - smoothstep(0.08, 0.85, length(p * float2(0.7, 1.0)));
        float alpha = 0.70 + 0.28 * saturate(density);
        float3 base = mix(u.primary.rgb, u.secondary.rgb, in.uv.y) * 0.018;
        float3 rgb = saturate(base * vignette + light);
        // Encode before premultiplication: CAMetalLayer consumes sRGB premultiplied components.
        // An sRGB render target would encode after premultiplication, corrupting low-alpha edges.
        float3 encoded = select(rgb * 12.92, 1.055 * pow(rgb, float3(1.0 / 2.4)) - 0.055, rgb > 0.0031308);
        float dither = fract(sin(dot(floor(in.position.xy), float2(12.9898, 78.233))) * 43758.5453) - 0.5;
        encoded = saturate(encoded + dither / 255.0);
        return float4(encoded * alpha, alpha);
    }
    """#
}
#endif
