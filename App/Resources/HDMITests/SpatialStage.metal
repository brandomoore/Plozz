#include <metal_stdlib>
using namespace metal;

struct Stage {
    float4 viewport; // pixels, time, 5.1 -> 7.1
    float4 light;    // azimuth, visibility, trail length, RMS
    float4 effects;  // yaw, LFE, wave phase, increased opacity
    float4 front;    // front angles, ensemble fade
    float4 sides;    // 5.1 sides, 7.1 sides, rears, rear heights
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
constant float seatRadius = 0.877;
constant float lensRadius = 0.062;

float2 rim(float angle, float pitchSin) {
    return float2(sin(angle), pitchSin * cos(angle));
}

float3 onDome(float angle, float elevation) {
    return float3(sin(angle) * cos(elevation), sin(elevation), -cos(angle) * cos(elevation));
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

// Carve each seat into the horizontal glass foot, inside the continuous outer lip.
float3 rimLens(float3 glass, float2 delta, float pitchSin, float aa, float light) {
    if (dot(delta, delta) > 0.012) return glass;
    float2 q = float2(delta.x, delta.y / pitchSin) / lensRadius;
    float r = length(q);
    float edge = aa / (lensRadius * pitchSin);
    float seat = 1 - smoothstep(1.04 - edge, 1.04 + edge, r);
    float bevel = soft(r - 1.03, 0.075 + edge);
    float3 glint = mix(smoke, pearl, light);
    glass *= 1 - 0.62 * seat;
    glass += glint * bevel * (0.16 + 0.19 * saturate(-q.y));
    // Only the crown of the oblate lens sits above the floor. The front
    // edge of the recess hides the rest, including at grazing angles.
    float rise = sqrt(pitchSin * pitchSin + 0.14 * (1 - pitchSin * pitchSin));
    float2 cap = float2(q.x, q.y * pitchSin / rise);
    float d = length(cap);
    float face = 1 - smoothstep(0.90 - edge, 0.90 + edge, q.y > 0 ? d : r);
    float3 crystal = smoke * (0.11 + 0.14 * soft(d - 0.77, 0.14));
    crystal += glint * 0.30 * soft(cap.y - 0.52 + 0.42 * cap.x * cap.x, 0.12) * soft(cap.x, 0.53);
    crystal += light * (amber * 0.45 + pearl * 0.70 * soft(d, 0.58));
    return mix(glass, crystal + glass * 0.34, face);
}

// Work on the curved glass itself. Latitude follows the cut; longitude
// tapers its ends. Both the bevel and the light share the shell's shading.
float3 inlay(float3 glass, float3 surface, float3 anchor, float aa, float light, float intensity) {
    float3 delta = surface - anchor;
    if (dot(delta, delta) > 0.36) return glass;
    float along = length(delta.xz);
    float across = delta.y / length(anchor.xz);
    float profile = length(float2(along / 0.128, across / 0.066));
    float bevel = soft(profile - 1.0, 0.10 + aa / 0.066);
    float cut = 1 - smoothstep(0.77, 1.1, profile);
    float glint = soft(across + 0.014, 0.008 + aa) * soft(along, 0.175);
    float3 surfaceLight = mix(moon, pearl, light);
    glass *= 1 - 0.44 * cut - 0.21 * soft(profile - 1.23, 0.19);
    glass += surfaceLight * (bevel * (0.145 + 0.085 * saturate(-across * 22)) + glint * 0.14);
    glass += amber * intensity * (0.36 * soft(profile, 1.55) + 0.18 * soft(length(delta), 0.245));
    glass += pearl * light * (0.79 * soft(profile, 0.74) + 0.35 * glint);
    return glass;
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
    float3 direction = onDome(s.light.x, s.overhead.y);
    float3 up = float3(0, pitchCos, -pitchSin);
    float3 eye = float3(0, pitchSin, pitchCos);
    float2 source = float2(direction.x, dot(direction, up));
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
    float3 ray = float3(p.x, 0, 0) + up * p.y;
    float3 normal = ray + eye * depth;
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
    float band = soft(r - seatRadius, 0.060);
    color += floorMask * spectrum * (0.068 * band + 0.085 * soft(r - 0.80, pixel));
    color += spectrum * (rimLine * (0.23 + 0.21 * key) + 0.085 * soft(r - 1.0, 0.036));
    color += spectrum * soft(r - 0.973, pixel * 0.9) * 0.17;
    color += amber * ambient * (0.16 * band + 0.055 * floorMask * pow(r, 4.0));
    float arcDist = atan2(floorPoint.x, floorPoint.y) - s.light.x;
    float along = atan2(sin(arcDist),cos(arcDist));
    float ribbon = soft(along + 0.42 * s.light.z, 0.20 + 0.44 * abs(s.light.z));
    color += (1 - above) * power * ribbon * (amber * (0.23 * band + 0.15 * floorMask * soft(r-seatRadius,0.13))
                             + pearl * 0.48 * soft(r - 0.973, pixel));

    float side = mix(s.sides.x, s.sides.y, wide);
    float rear = mix(s.sides.x, s.sides.z, wide);
    float angles[7] = { s.front.x, s.front.y, s.front.z, -side, side, -rear, rear };
    float lights[7] = { s.channelA.x, s.channelA.y, s.channelA.z, s.channelA.w,
                        s.channelB.x, s.channelB.y, s.channelB.z };
    for (int i = 0; i < 7; ++i) {
        float presence = i >= 5 ? wide : 1;
        if (presence < 0.001) continue;
        float2 pos = rim(angles[i] + yaw, pitchSin) * seatRadius;
        float2 delta = p - pos;
        float strength = lights[i] * presence;
        float intensity = strength * (0.43 + 0.56 * mix(energy, strength, group));
        float dist = length(delta);
        // A reflected pool below the socket and a fine caustic on the inner wall.
        float inward = seatRadius - r;
        float reflectionX = delta.x + pos.x * inward * 0.45;
        float streak = soft(reflectionX, 0.033 + 0.10 * abs(inward)) * soft(inward, 0.34);
        float pool = floorMask * (0.27 * streak + 0.12 * soft(dist, 0.32));
        color += amber * intensity * (pool + shell * 0.27 * soft(dist, 0.114));
        color += pearl * strength * 0.20 * band * soft(dist, 0.18);
        color += shell * amber * intensity * 0.12 * soft(delta.x + pos.x * delta.y * 0.36, 0.095)
               * soft(delta.y - 0.16, 0.26) * smoothstep(0.0,0.08,delta.y);
        float3 socket = rimLens(color, delta, pitchSin, aa, saturate(strength * 1.18));
        color = mix(color, socket, presence * (1 - smoothstep(0.963, 0.973, r)));
    }
    if (s.overhead.x > 0.001) {
        float presence = s.overhead.x;
        float a = s.overhead.z;
        float anglesAbove[4] = { -a, a, -s.sides.w, s.sides.w };
        float3 farWall = ray - eye * depth;
        float3 wake = onDome(s.light.x - 0.45 * s.light.z, s.overhead.y);
        float travel = min(length(farWall - direction), length(normal - direction));
        float trail = min(length(farWall - wake), length(normal - wake));
        color += shell * amber * above * power * (0.20 * soft(travel, 0.30) + 0.13 * soft(trail, 0.21));
        for (int i = 0; i < 4; ++i) {
            float angle = anglesAbove[i] + yaw;
            float3 anchor = onDome(angle, s.overhead.w);
            float3 surface = i < 2 ? farWall : normal;
            float light = presence * s.heights[i];
            float intensity = light * (0.38 + 0.62 * mix(energy, light, group));
            float2 pos = float2(anchor.x, dot(anchor, up));
            float2 footprint = float2(anchor.x, -pitchSin * anchor.z);
            float pool = soft(length((p - footprint) * float2(1, 3.3)), 0.20) * floorMask;
            float drop = pos.y - p.y;
            float beam = soft(p.x - pos.x * (1 - 0.54 * drop), 0.085 + 0.20 * max(drop, 0.0))
                       * smoothstep(0.0, 0.09, drop) * soft(drop, 0.32);
            color += amber * intensity * (shell * 0.32 * beam + pool * 0.28);
            float3 etched = inlay(color, surface, anchor, aa, light, intensity);
            color = mix(color, etched, shell * presence * (i < 2 ? 0.86 : 1.0));
        }
    }
    color *= 1.0 - 0.84 * soft(length(float2(p.x, (p.y + 0.05) * 2.1)), 0.093);
    color += smoke * 0.12 * soft(p.x, 0.045) * soft(p.y + 0.12, 0.062);
    color += amber * bass * 0.46 * soft(radius, 0.18);
    direction.y += 0.05;
    color = listener(color, p, aa, direction, power, ambient + bass);
    // Fine static dither only within the glass, never lift OLED black.
    float grain = fract(52.982 * fract(dot(position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    color += grain * max(shell, floorMask) / 255.0;
    return float4(saturate(color), 1);
}
