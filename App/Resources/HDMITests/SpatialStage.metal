#include <metal_stdlib>
using namespace metal;

struct Stage {
    float4 viewport; // pixels, time, 5.1 -> 7.1
    float4 light;    // azimuth, visibility, trail length, RMS
    float4 effects;  // yaw, LFE, wave phase, reduced transparency
    float4 front;    // front angles, ensemble fade
    float4 sides;    // 5.1 sides, 7.1 sides, rears, rear heights
    float4 channelA; // L, C, R, SL
    float4 channelB; // SR, RL, RR, LFE
    float4 heights;  // front left/right, rear left/right
    float4 overhead; // ring presence, light elevation, front azimuth, light theme
    float4 pulse[3]; // same column order as channelA, channelB and heights
    float lowerRibbon[64];
    float upperRibbon[64];
};

vertex float4 stageVertex(uint index [[vertex_id]]) {
    float2 xy = float2((index << 1) & 2, index & 2);
    return float4(xy * 2.0 - 1.0, 0, 1);
}

float soft(float d, float width) {
    float t = d / width;
    return exp(-t * t);
}

// Wrap the homepage spectrum so the wash never stalls or reverses at an endpoint.
float weight(float phase, float stop) {
    return soft(fract(phase - stop + 0.5) - 0.5, 0.15);
}

float3 spectrum(float2 p, float clock) {
    float phase = 0.46 + 0.39 * p.x + 0.38 * p.y - 0.070 * clock
                + 0.080 * sin(2.4 * p.y + 0.31 * clock)
                + 0.055 * sin(2.1 * p.x - 0.27 * clock);
    float4 cool = float4(weight(phase, 0), weight(phase, 0.16),
                         weight(phase, 0.31), weight(phase, 0.45));
    float3 warm = float3(weight(phase, 0.59), weight(phase, 0.73), weight(phase, 0.88));
    float3 tint = cool.x * float3(217,173,238) + cool.y * float3(174,184,242)
                + cool.z * float3(162,223,236) + cool.w * float3(184,230,206)
                + warm.x * float3(255,227,169) + warm.y * float3(240,176,204)
                + warm.z * float3(183,181,243);
    tint /= 255 * (dot(cool, float4(1)) + dot(warm, float3(1)));
    float luminance = dot(tint, float3(0.213, 0.715, 0.072));
    return saturate(mix(float3(luminance), tint, 1.24));
}

// Composite in premultiplied space so the actual page gradient shows through.
float4 over(float4 base, float3 tint, float opacity) {
    return mix(base, float4(tint, 1), saturate(opacity));
}

constant float2 baseRadii = float2(326, 108);
constant float2 upperRadii = float2(216, 50);
constant float2 upperCenter = float2(0, -234);

float2 marker(float angle, float elevation) {
    float2 axis = float2(sin(angle), -cos(angle));
    return mix(axis * baseRadii, upperCenter + axis * upperRadii, elevation);
}

// Distance in screen points, so the rail stays fine even at the ends of an ellipse.
float ellipse(float2 q, float2 radii, float radius) {
    float r = length(q);
    return (r - radius) * max(r, 0.001) / max(0.000001, length(q / radii));
}

// Quadratic B-spline around a closed rail, including its rear seam.
float ribbonLevel(constant float *samples, float angle) {
    float x = fract(angle / (2 * M_PI_F)) * 64;
    int i = int(floor(x + 0.5));
    float t = x - float(i) + 0.5;
    float left = 0.5 * (1 - t) * (1 - t);
    float right = 0.5 * t * t;
    return samples[(i + 63) & 63] * left + samples[i & 63] * (1 - left - right)
         + samples[(i + 1) & 63] * right;
}

float4 rail(float4 base, float2 q, float2 radii, float3 hue, float visibility,
            float solo, float group, float aa, constant float *samples, constant Stage &s) {
    float distance = ellipse(q, radii, 1);
    float d = abs(distance);
    if (d > 90 || visibility < 0.001) return base;
    float day = s.overhead.w;
    float width = 1.45 - 0.54 * saturate(abs(q.y));
    float face = 1 - smoothstep(width - aa, width + aa, d);
    float edge = soft(d - width, 0.36 + 0.45 * aa);
    float3 silver = mix(float3(0.92,0.94,1), float3(0.14,0.15,0.20), day);
    base = over(base, silver, visibility * (0.08 * face + 0.18 * edge + 0.04 * soft(d, 2.2)));

    float angle = atan2(q.x, -q.y);
    float a = angle - s.light.x;
    float delta = atan2(sin(a), cos(a));
    float trail = s.light.z;
    float sweep = soft(delta + 0.6 * trail, 0.63 + 0.65 * abs(trail));
    float focus = solo * (0.75 * sweep + 0.32 * soft(delta, 0.20));
    float wash = s.light.w * (0.78 + 0.22 * sin(angle - s.viewport.z * 0.45));
    float line = wash * 0.26 + group * 0.23 + focus * 0.65;
    float glow = wash * 0.055 + group * 0.08 + focus * 0.32;
    float3 ink = mix(hue, hue * hue * 0.77, day);
    float amplitude = ribbonLevel(samples, angle - s.effects.x);
    if (amplitude > 0.001 && d < 70) {
        float clock = s.viewport.z;
        float power = 1 - exp(-3.5 * amplitude);
        float phase = 3 * angle - 1.5 * clock + 0.54 * sin(2 * angle + clock);
        float normal = cos(angle);
        float span = (21 + 25 * power) * (0.29 + 0.71 * normal * normal) * min(1.0, radii.y / 85);
        float lift = -0.57 * smoothstep(0.0, 0.85, -normal);
        float crest = span * (lift + 0.78 * sin(phase) + 0.21 * sin(5 * angle + 1.65 * clock));
        float fold = span * (0.46 * lift + 0.43 * sin(phase + 2.5) + 0.13 * cos(4 * angle - clock));
        float spread = abs(crest - fold);
        float depth = (distance - 0.5 * (crest + fold)) / max(3.0, spread);
        float silk = soft(depth, 0.46);
        float strands = 0.5 + 0.5 * cos(56 * depth + sin(phase + depth * 4) * 3);
        float sheen = silk * (0.34 + 0.47 * strands * smoothstep(14.0, 39.0, spread));
        float filament = soft(distance - crest, 0.38 + aa) + 0.62 * soft(distance - fold, 0.26 + aa);
        float aura = 0.38 * soft(distance - crest, 4) + 0.21 * soft(distance - fold, 10);
        float3 dye = mix(hue * hue * hue, hue.yzx, 0.24 + 0.22 * sin(phase + depth * 3));
        float opacity = visibility * power * (1 - smoothstep(52.0, 70.0, d));
        base = over(base, dye * (1 - 0.48 * day), opacity * (sheen + aura));
        base = over(base, mix(ink, float3(1), 0.5 * (1 - day)), opacity * filament);

        // A sparse spray follows the fold, with a stable seed around the seam.
        float cell = angle * (128 / (2 * M_PI_F)) - clock * 3.2;
        float seed = fract(sin(float(int(floor(cell)) & 127) * 43.1) * 837.13);
        float along = (fract(cell) - 0.25 - 0.5 * seed) * (2 * M_PI_F / 128);
        float across = distance - crest - (seed - 0.5) * (19 + 0.25 * spread);
        float2 radial = float2(sin(angle), -cos(angle));
        float2 offset = (float2(-q.y, q.x) * along + radial * (across * length(radial / radii))) * radii;
        float gleam = soft(length(offset), 0.32 + aa + 0.49 * seed);
        base = over(base, mix(ink, float3(1), 0.62 * (1 - day)), opacity * gleam * (0.17 + 0.65 * seed));
    }
    base = over(base, ink, visibility * glow * (0.75 * soft(d, 6) + 0.52 * soft(d, 19) + 0.16 * soft(d, 42)));
    return over(base, mix(ink, float3(1), focus * 0.56), visibility * line * (face + 0.52 * edge));
}

float4 bead(float4 base, float2 delta, float size, float energy, float presence, float3 hue,
            float day, float aa, float phase, float pulse) {
    float r = length(delta);
    if (r > size + aa) return base;
    float2 uv = delta / size;
    float z = sqrt(saturate(1 - dot(uv, uv)));
    float edge = pow(1 - z, 1.45);
    float shine = soft(length((uv - float2(-0.2,-0.59)) * float2(0.69,1.3)), 0.19);
    float3 glass = mix(float3(0.09,0.10,0.12), float3(0.38,0.41,0.48), day);
    glass += 0.27 * edge + 0.075 * soft(uv.y - 0.78, 0.25) + mix(0.44, 0.19, day) * shine;
    glass += 0.10 * soft(r - size + 1, 0.68) + 0.07 * soft(uv.y + 0.16 * z, 0.12) * abs(uv.x);
    float2 axis = float2(cos(phase), sin(phase));
    float2 lens = float2(dot(uv, axis), dot(uv, float2(-axis.y, axis.x))) * (1.6 - 0.7 * z);
    float flow = length(lens) + 0.13 * sin(4.3 * lens.y + phase) + 0.16 * sin(5 * lens.x - phase);
    float caustic = soft(flow - 0.73, 0.035 + aa / size) + 0.52 * soft(flow - 0.88, 0.07 + aa / size);
    float core = soft(length(uv - 0.12 * axis), 0.33 + 0.36 * pulse);
    float rim = soft(length(uv) - 0.93, 0.065);
    float3 pearl = mix(hue * hue * hue, hue.zxy, 0.28 + 0.25 * sin(4 * flow + phase));
    pearl *= 0.54 + 0.46 * z;
    pearl = mix(pearl, hue, 0.68 * soft(flow - 0.5, 0.36) + 0.3 * edge);
    pearl = mix(pearl, float3(1), saturate(1.45 * core + caustic * z + 0.86 * shine + 0.56 * rim));
    pearl = mix(pearl, hue * hue * 0.48, day * smoothstep(0.72, 1.0, length(uv)));
    float mask = 1 - smoothstep(size - aa - 1.8 * energy, size + aa, r);
    return over(base, mix(glass, pearl, sqrt(energy)), presence * mask * (0.77 + 0.23 * energy));
}

fragment float4 stageFragment(float4 position [[position]], constant Stage &s [[buffer(0)]]) {
    float scale = min(s.viewport.x / 788, s.viewport.y / 584);
    float aa = 0.75 / scale;
    float2 p = (position.xy - s.viewport.xy * 0.5) / scale - float2(0, 108.5);
    float2 floorUV = p / baseRadii;
    float r = length(floorUV);
    float2 u = (p + float2(0, 7.5)) / float2(327,318);
    float radius = length(u);
    float foot = 1 - smoothstep(-aa, aa, ellipse(floorUV, baseRadii, 1));
    float shell = mix(1 - smoothstep(-aa, aa, (radius - 1) * 327), foot, smoothstep(-6.0, 0.0, p.y));
    float day = s.overhead.w;
    float yaw = s.effects.x;
    float energy = smoothstep(0.0, 0.16, s.light.w) * sqrt(s.light.w);
    float group = s.front.w * energy;
    float power = s.light.y * energy * 1.24;
    float bass = s.effects.y * energy * 1.55 + group * s.channelB.w * 0.55;
    float audible = smoothstep(0.0, 0.18, s.light.w);
    float3 hue = mix(float3(0.91), spectrum(u, s.viewport.z), audible);
    float3 ink = mix(hue, hue * hue * 0.72, day);

    float drift = 0.014 * sin(s.viewport.z * 0.62) + yaw * 0.16;
    float inner = length((p + float2(0, 7.5)) / float2(302,311) - float2(drift, 0));
    float side = soft(inner - 1, 0.058) * pow(abs(u.x), 3.0);
    float top = pow(saturate(-u.y), 6.0);
    float cap = soft(inner - 1, 0.066) * top;
    float shine = (0.042 * side + 0.067 * cap) + (1 - smoothstep(0.997, 1.003, inner))
                * (0.145 * side + 0.083 * cap + 0.034 * soft(inner - 0.875, 0.067) * u.x * u.x);
    float lip = 0.072 * soft(radius - 0.996, 0.009) + 0.078 * soft(radius - 1, 0.002)
              + 0.068 * soft(radius - 0.975, 0.034);
    float3 smoke = mix(float3(0.016,0.021,0.048), float3(0.78,0.80,0.86), day);
    float4 color = float4(smoke, 1) * shell * mix(0.78 - day * 0.18, 1.0, s.effects.w);
    float sheen = 0.017 + 0.052 * u.x * u.x + 0.105 * top + shine + lip;
    color = over(color, mix(float3(1), hue, 0.34), shell * sheen * (1 + 0.8 * day));
    float current = 0.5 + 0.5 * sin(2.7 * u.x - 1.8 * u.y + s.viewport.z * 0.38);
    float veil = 0.16 * soft(radius - 0.96, 0.115) + 0.10 * soft(inner - 0.78, 0.29);
    color = over(color, ink, shell * energy * (0.12 * soft(radius - 0.99, 0.027) + veil * (0.35 + current)));
    color = over(color, mix(float3(0.56), float3(0.31,0.34,0.40), day), foot * (0.03 + 0.08 * day));

    bass *= 1 + 0.9 * s.pulse[1].w;
    float wave = bass * soft(r - fmod(s.effects.z, 1.22), 0.115);
    color = over(color, ink, foot * (0.46 * wave + 0.25 * bass * soft(r, 0.18)));
    for (int j = 1; j <= 2; ++j) {
        float distance = ellipse(floorUV, baseRadii, float(j) / 3);
        float3 etch = mix(float3(0.88), float3(0.20), day);
        color = over(color, mix(etch, ink, saturate(wave)), (0.10 + wave) * soft(distance, 0.61 + aa));
    }

    float elevation = s.overhead.y;
    color = rail(color, floorUV, baseRadii, hue, 1, power * (1 - elevation), group, aa, s.lowerRibbon, s);
    float2 upperUV = (p - upperCenter) / upperRadii;
    color = rail(color, upperUV, upperRadii, hue, s.overhead.x, power * elevation, group, aa, s.upperRibbon, s);
    float2 anchor = marker(s.light.x, elevation);
    float2 offset = p - anchor;
    float bend = offset.x - (anchor.x / 148) * (0.52 * offset.y - 0.0028 * offset.y * offset.y);
    float arc = soft(bend, 2.4 + abs(offset.y) * 0.052) * soft(offset.y, 47);
    float wash = soft(bend, 31 + abs(offset.y) * 0.18) * soft(offset.y, 95);
    color = over(color, ink, shell * power * (0.18 * arc + 0.18 * wash + 0.16 * soft(length(offset), 132)));

    float wide = s.viewport.w;
    float sideAngle = mix(s.sides.x, s.sides.y, wide);
    float rear = mix(s.sides.x, s.sides.z, wide);
    float angles[11] = { s.front.x, s.front.y, s.front.z, -sideAngle, sideAngle, -rear, rear,
                         -s.overhead.z, s.overhead.z, -s.sides.w, s.sides.w };
    float lights[11] = { s.channelA.x, s.channelA.y, s.channelA.z, s.channelA.w,
                         s.channelB.x, s.channelB.y, s.channelB.z,
                         s.heights.x, s.heights.y, s.heights.z, s.heights.w };
    for (int i = 0; i < 11; ++i) {
        float presence = i >= 7 ? s.overhead.x : (i >= 5 ? wide : 1);
        if (presence < 0.001) continue;
        float angle = angles[i] + yaw;
        float2 delta = p - marker(angle, i >= 7 ? 1 : 0);
        float d = length(delta);
        if (d > 200) continue;
        float light = lights[i] * audible;
        int column = i < 7 ? i : i + 1;
        float pulse = s.pulse[column / 4][column % 4] * audible;
        float bloom = (light * energy * 0.68 + pulse * 0.83) * mix(1.36, 0.93, day);
        float halo = 0.78 * soft(d, 19 + 11 * pulse) + 0.34 * soft(d, 39 + 17 * pulse) + 0.11 * soft(d, 87);
        color = over(color, ink * ink, presence * bloom * halo);
        float2 radii = i >= 7 ? upperRadii : baseRadii;
        float2 tangent = normalize(float2(cos(angle), sin(angle)) * radii);
        float along = dot(delta, tangent);
        float across = dot(delta, float2(-tangent.y, tangent.x));
        float glint = soft(along, 34 + 36 * pulse) * (soft(across, 0.62 + aa) + 0.36 * soft(across, 4));
        color = over(color, mix(ink, float3(1), 0.73), presence * pulse * glint * 0.64);
        float size = 11.65 - 1.62 * cos(angle) + light * 4 + 4.5 * pulse;
        float phase = 2.4 * i + 1.1 * s.viewport.z + 1.35 * pulse;
        color = bead(color, delta, size, saturate(light + pulse), presence, hue, day, aa, phase, pulse);
    }

    float2 listener = p + float2(0, 16.5);
    float dist = length(listener);
    float shadow = soft(length((listener - float2(0,14)) * float2(0.91,0.60)), 10);
    color = over(color, float3(0), (0.86 - 0.55 * day) * shadow);
    color = over(color, float3(1), 0.065 * soft(listener.x, 6.5) * soft(listener.y - 25, 8));
    if (dist < 11 + aa) {
        float2 q = listener / 11;
        float z = sqrt(saturate(1 - dot(q,q)));
        float key = saturate(dot(float3(q,z), normalize(float3(-0.34,-0.83,0.51))));
        float3 silver = float3(0.054 + 0.52 * key + 0.16 * pow(1 - z, 2.0)
                       + 0.51 * pow(key, 10.0) + 0.13 * soft(q.y - 0.7, 0.22));
        silver += hue * (0.16 + power * 0.12) * soft(q.x - 0.66, 0.23) * soft(q.y, 0.56);
        color = over(color, silver, 1 - smoothstep(11 - aa, 11 + aa, dist));
    }
    float grain = fract(52.982 * fract(dot(position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    color.rgb += grain * shell / 255;
    float2 margin = (s.viewport.xy * 0.5 - abs(position.xy - s.viewport.xy * 0.5)) / scale;
    return saturate(color) * smoothstep(0.0, 32.0, min(margin.x, margin.y));
}
