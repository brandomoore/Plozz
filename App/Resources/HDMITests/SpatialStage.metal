#include <metal_stdlib>
using namespace metal;

struct Stage {
    float4 viewport; // pixels, time, 5.1 -> 7.1
    float4 light;    // azimuth, visibility, trail length, RMS
    float4 effects;  // yaw, LFE, wave phase, increased opacity
    float4 front;    // front angles, ensemble fade
    float4 sides;
    float4 channelA; // L, C, R, SL
    float4 channelB; // SR, RL, RR, LFE
    float4 heights;  // front left/right, rear left/right
    float4 overhead; // presence, moving elevation, front azimuth, fixed elevation
};

vertex float4 stageVertex(uint index [[vertex_id]]) {
    float2 xy = float2((index << 1) & 2, index & 2);
    return float4(xy * 2.0 - 1.0, 0, 1);
}

constant float3 amber = float3(232, 184, 125) / 255.0;
constant float3 pearl = float3(255, 242, 220) / 255.0;

float2 rim(float angle, float pitchSin) {
    return float2(sin(angle), pitchSin * cos(angle));
}

float2 project(float angle, float elevation, float pitchSin) {
    // Foreshorten the far pair and spread the near pair across the ceiling.
    float height = sin(elevation);
    float depth = cos(angle) * cos(elevation);
    float spread = 1 + height * (0.14 - depth);
    return float2(sin(angle) * cos(elevation) * spread,
                  height * 0.90 + depth * pitchSin * (1 - 0.24 * height));
}

float soft(float distance, float width) {
    float v = distance / width;
    return exp2(-v * v);
}

constant float3 moon = float3(0.73, 0.84, 1);
constant float3 smoke = float3(0.86, 0.89, 0.95);

float3 listener(float3 base, float2 p, float aa, float3 source, float power, float ambient) {
    float2 q = p / 0.064;
    float r = length(q);
    if (r > 1 + aa * 16) return base;
    float3 n = float3(q, sqrt(saturate(1 - dot(q,q))));
    float key = saturate(dot(n, float3(-0.32, 0.84, 0.43)));
    float side = dot(n, normalize(source));
    float3 metal = smoke * (0.095 + 0.48 * key + 0.09 * pow(1 - n.z, 2.0));
    metal += pearl * (0.42 * pow(key, 10.0) + 0.2 * soft(n.y + 0.74, 0.14));
    metal += amber * (power * pow(saturate(side), 5.0) * 0.5 + ambient * 0.18 * dot(q,q));
    return mix(base, metal, 1 - smoothstep(1-aa*16, 1+aa*16, r));
}

// Fixed glass inclusions. The equator passes through the lens and bends
// across its face; only the illumination changes between channel cues.
float3 lens(float3 base, float2 offset, float2 pos, float size, float aa, float light, float pitchSin) {
    float2 outward = normalize(float2(pos.x, pos.y / (pitchSin * pitchSin)));
    float2 tangent = float2(outward.y, -outward.x);
    float2 q = float2(dot(offset,tangent), dot(offset,outward) * 1.10) / size;
    float r = length(q);
    if (r > 1.5) return base;
    float z = sqrt(saturate(1 - dot(q,q)));
    float v = offset.y / size;
    float u = offset.x / size;
    float edge = pow(1 - z, 1.5);
    float width = aa / size;
    float mask = 1 - smoothstep(1-width, 1+width, r);
    float bevel = soft(r - 1.01, 0.064 + width);
    float refraction = soft(q.y - 0.32 * z, 0.12 + width) * q.x * q.x;
    float shine = soft(v - 0.57 + 0.38 * u * u, 0.14) * soft(u + 0.16, 0.50);
    float lower = soft(v + 0.73 - 0.48 * u * u, 0.12) * soft(u - 0.12, 0.68);
    float3 glass = base * (0.08 + 0.50 * edge) + smoke * (0.046 + 0.18 * edge + 0.22 * refraction
                   + 0.19 * shine + 0.14 * lower + 0.043 * z);
    float3 lit = mix(amber * 0.72, pearl, soft(r, 0.72)) + 0.30 * soft(r, 0.41)
               + 0.18 * shine + 0.24 * edge + 0.08 * lower;
    float3 seat = base * (1 - 0.22 * soft(r - 1.10, 0.13));
    seat += bevel * mix(smoke * 0.23, pearl * 0.55, light) * (0.5 + 0.36 * abs(v));
    return mix(seat, mix(glass, lit, light), mask);
}

// A foreshortened, downward-facing aperture, distinct from the round rim lenses.
float3 downlight(float3 base, float2 delta, float width, float aa, float light) {
    float2 q = delta / width;
    if (abs(q.x) > 1.2 || abs(q.y) > 0.7) return base;
    float edge = aa / width;
    float rim = length(q * float2(1, 3.4));
    float cap = length(float2(q.x, (q.y - 0.10) * 3.0));
    float3 housing = base * 0.20 + smoke * (0.075 + 0.24 * soft(cap - 0.9, 0.14));
    base = mix(base, housing, 1 - smoothstep(1 - edge, 1 + edge, cap));
    float3 lip = mix(smoke * 0.46, pearl, light);
    float3 diffuser = mix(moon * 0.14, amber + pearl * 0.32, light);
    diffuser += lip * (0.40 * soft(rim - 0.95, 0.10 + edge) + 0.18 * soft(q.y + 0.16, 0.10));
    return mix(base, diffuser, 1 - smoothstep(1 - 2 * edge, 1 + 2 * edge, rim));
}

fragment float4 stageFragment(float4 position [[position]], constant Stage &s [[buffer(0)]]) {
    float2 size = s.viewport.xy;
    // Lower the camera only for 5.1.4, leaving clear space between the two planes.
    float pitchSin = mix(0.42261826, 0.31, s.overhead.x);
    float pitchCos = sqrt(1 - pitchSin * pitchSin);
    float scale = min(size.x / 2.37, size.y / 1.75);
    float2 p = (position.xy - size * 0.5) * float2(1,-1) / scale;
    p.y += (1.0 - pitchSin) * 0.5;
    float aa = 1.05 / scale;
    float radius = length(p);
    float2 floorPoint = float2(p.x, p.y / pitchSin);
    float r = length(floorPoint);
    float yaw = s.effects.x;
    float wide = s.viewport.w;
    float energy = s.light.w;
    float2 source = project(s.light.x, s.overhead.y, pitchSin);
    float above = smoothstep(0.0, s.overhead.w, s.overhead.y);
    float power = s.light.y * (0.38 + energy * 0.68);
    float group = s.front.w;
    float ambient = group * (0.32 + energy * 0.58);
    float bass = s.effects.y * (0.26 + 1.45 * energy) + group * s.channelB.w * 0.48;
    float3 color = 0;
    float breath = sin(s.viewport.z * 0.62);
    float drift = 0.055 * breath + yaw;

    // Intersect an orthographic ray with the upper half of the sphere.
    float depth = sqrt(saturate(1.0 - radius * radius));
    float3 normal = float3(p.x, p.y * pitchCos + depth * pitchSin, -p.y * pitchSin + depth * pitchCos);
    float shell = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, radius);
    shell *= smoothstep(-aa, aa, normal.y);
    float fresnel = pow(1.0 - depth, 2.7);
    float arc = atan2(p.x, max(0.001, p.y)) - drift;
    float key = soft(arc + 0.88, 0.44) + 0.64 * soft(arc - 1.25, 0.27);
    float canopy = length((p - float2(-0.04 + drift * 0.52, 0.44)) / float2(0.73, 0.53));
    float reflection = (1.0 - smoothstep(0.99, 1.007, canopy)) * pow(saturate(p.y), 3.7);
    float lip = soft(radius - 0.973, 0.012) * (0.28 + key);
    float strip = soft(arc + 1.08, 0.165) + 0.66 * soft(arc - 0.79, 0.09);
    float3 spectrum = mix(moon, pearl, smoothstep(-0.75,0.78,p.x));
    float wall = soft(radius - 0.918 + 0.024 * sin(4 * arc), 0.044);
    color += shell * smoke * (0.022 + 0.021 * normal.y + 0.09 * s.effects.w);
    color += shell * spectrum * (fresnel * (0.17 + 0.26 * key) + 0.12 * lip + 0.15 * wall * strip);
    color += shell * mix(smoke, pearl, 0.38) * reflection * (0.32 + 0.025 * breath + 0.08 * ambient);
    color += shell * spectrum * soft(radius - 0.997, aa * 1.25) * (0.095 + 0.28 * key);
    float rise = max(0.0, p.y - source.y);
    float offset = p.x - source.x * (1 - 0.44 * rise * rise);
    float veil = soft(offset, 0.15 + 0.10 * energy) * soft(rise, 0.53);
    float caustic = soft(offset + 0.08 * sin(4.4 * rise + drift), 0.034 + 0.07 * rise) * soft(rise - 0.33, 0.27);
    color += amber * power * shell * (1 - above) * smoothstep(-0.08, 0.14, p.y - source.y) * (0.19 * veil + 0.13 * caustic);
    color += shell * amber * (0.12 * ambient * fresnel + 0.07 * bass * soft(normal.y, 0.25));

    float pixel = max(aa, fwidth(r));
    float floorMask = 1.0 - smoothstep(1.0 - pixel, 1.0 + pixel, r);
    float wave = bass * soft(r - fmod(s.effects.z, 1.22), 0.112);
    color += floorMask * (smoke * (0.027 + 0.038 * r) + amber * wave * 0.46);
    color += floorMask * spectrum * (0.084 * soft(p.x + 0.62 - drift, 0.16) + 0.052 * soft(p.x - 0.81, 0.075)) * r;
    for (int i = 1; i <= 3; ++i) {
        color += soft(r - float(i) * 0.25, pixel * 0.85) * (smoke * 0.18 + amber * (wave + ambient * 0.10));
    }
    float rimLine = soft(r - 1.0, pixel * 1.2);
    float band = soft(r - 0.987, 0.017);
    color += spectrum * (rimLine * (0.23 + 0.21 * key) + 0.085 * soft(r - 1.0, 0.036));
    color += spectrum * soft(r - 0.973, pixel * 0.9) * 0.17;
    color += amber * ambient * (0.16 * band + 0.055 * floorMask * pow(r, 4.0));
    float arcDist = atan2(floorPoint.x, floorPoint.y) - s.light.x;
    float along = atan2(sin(arcDist),cos(arcDist));
    float ribbon = soft(along + 0.42 * s.light.z, 0.20 + 0.44 * abs(s.light.z));
    color += (1 - above) * power * ribbon * (amber * (0.45 * band + 0.22 * soft(r-0.98,0.096))
                             + pearl * 0.48 * soft(r - 0.986, pixel));

    float side = mix(s.sides.x, s.sides.y, wide);
    float rear = mix(s.sides.x, s.sides.z, wide);
    float angles[7] = { s.front.x, s.front.y, s.front.z, -side, side, -rear, rear };
    float lights[7] = { s.channelA.x, s.channelA.y, s.channelA.z, s.channelA.w,
                        s.channelB.x, s.channelB.y, s.channelB.z };
    for (int i = 0; i < 7; ++i) {
        float presence = i >= 5 ? wide : 1;
        if (presence < 0.001) continue;
        float2 pos = rim(angles[i] + yaw, pitchSin) * 0.982;
        float2 delta = p - pos;
        float strength = lights[i] * presence;
        float intensity = strength * (0.43 + 0.56 * mix(energy, strength, group));
        float lensSize = 0.069 - 0.021 * pos.y;
        float dist = length(delta);
        // A reflected pool below the socket and a fine caustic on the inner wall.
        float inward = 1 - r;
        float reflectionX = delta.x + pos.x * inward * 0.45;
        float streak = soft(reflectionX, 0.033 + 0.10 * abs(inward)) * soft(inward, 0.34);
        float pool = floorMask * (0.27 * streak + 0.12 * soft(dist, 0.32));
        color += amber * intensity * (pool + 0.38 * soft(dist, 0.114));
        color += pearl * strength * 0.32 * band * soft(dist, 0.18);
        color += shell * amber * intensity * 0.12 * soft(delta.x + pos.x * delta.y * 0.36, 0.095)
               * soft(delta.y - 0.16, 0.26) * smoothstep(0.0,0.08,delta.y);
        float3 socket = lens(color, delta, pos, lensSize, aa, saturate(strength * 1.18), pitchSin);
        color = mix(color, socket, presence);
    }
    if (s.overhead.x > 0.001) {
        float presence = s.overhead.x;
        float a = s.overhead.z;
        float anglesAbove[4] = { -a, a, a - M_PI_F, M_PI_F - a };
        float2 wake = project(s.light.x - 0.45 * s.light.z, s.overhead.y, pitchSin);
        color += shell * amber * above * power * (0.18 * soft(length(p - source), 0.22)
                                               + 0.12 * soft(length(p - wake), 0.16));
        for (int i = 0; i < 4; ++i) {
            float angle = anglesAbove[i] + yaw;
            float2 pos = project(angle, s.overhead.w, pitchSin);
            float2 delta = p - pos;
            float light = presence * s.heights[i];
            float intensity = light * (0.38 + 0.62 * mix(energy, light, group));
            float width = i < 2 ? 0.084 : 0.105;
            float drop = max(0.0, -delta.y);
            float spread = width * 0.84 + drop * 0.30;
            float beam = (1 - smoothstep(0.46, 1.18, abs(delta.x) / spread))
                       * smoothstep(0.0, 0.024, -delta.y) * soft(drop, 0.24);
            float2 footprint = float2(pos.x, pitchSin * cos(angle) * cos(s.overhead.w));
            float pool = soft(length((p - footprint) * float2(1, 3.3)), 0.20) * floorMask;
            float halo = soft(length(delta * float2(1, 1.7)), 0.15);
            color += shell * presence * moon * 0.052 * beam;
            color += amber * intensity * (shell * (0.55 * beam + 0.31 * halo) + pool * 0.31);
            float3 socket = downlight(color, delta, width, aa, saturate(light * 1.18));
            color = mix(color, socket, presence);
        }
    }
    color *= 1.0 - 0.84 * soft(length(float2(p.x, (p.y + 0.05) * 2.1)), 0.093);
    color += smoke * 0.12 * soft(p.x, 0.045) * soft(p.y + 0.12, 0.062);
    color += amber * bass * 0.46 * soft(radius, 0.18);
    float3 direction = float3(source.x, 0.05 + sin(s.overhead.y), -cos(s.light.x) * cos(s.overhead.y));
    color = listener(color, p, aa, direction, power, ambient + bass);
    // Fine static dither only within the glass, never lift OLED black.
    float grain = fract(52.982 * fract(dot(position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    color += grain * max(shell, floorMask) / 255.0;
    return float4(saturate(color), 1);
}
