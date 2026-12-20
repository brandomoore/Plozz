#include <metal_stdlib>
using namespace metal;

struct Stage {
    float4 viewport; // pixels, time, 5.1 -> 7.1
    float4 light;    // azimuth, visibility, trail length, RMS
    float4 effects;  // yaw, LFE, wave phase, increased opacity
    float4 front;
    float4 sides;
};

vertex float4 stageVertex(uint index [[vertex_id]]) {
    float2 xy = float2((index << 1) & 2, index & 2);
    return float4(xy * 2.0 - 1.0, 0, 1);
}

constant float pitchSin = 0.42261826;
constant float pitchCos = 0.90630779;
constant float3 amber = float3(232, 184, 125) / 255.0;
constant float3 pearl = float3(255, 242, 220) / 255.0;

float2 rim(float angle) {
    return float2(sin(angle), pitchSin * cos(angle));
}

float soft(float distance, float width) {
    float v = distance / width;
    return exp2(-v * v);
}

float3 bead(float3 base, float2 p, float radius, float aa, float amount, float silver) {
    float dist = length(p);
    if (dist > radius + aa) return base;
    float2 uv = p / radius;
    float3 n = float3(uv, sqrt(saturate(1 - dot(uv, uv))));
    float key = saturate(dot(n, float3(-0.45, 0.73, 0.5)));
    float edge = pow(1.0 - n.z, 2.0);
    float3 grey = float3(0.97, 0.98, 1.0);
    float3 surface = grey * (0.059 + 0.14 * key + 0.35 * edge + 0.055 * abs(n.x));
    surface += 0.23 * soft(1.0 - key, 0.115) + 0.09 * soft(n.y + 0.74, 0.12);
    surface += base * 0.28;
    float3 satin = grey * (0.19 + 0.48 * key + 0.24 * edge + 0.08 * n.y) + 0.15 * soft(1.0 - key, 0.18);
    satin += amber * 0.16 * soft(n.x - 0.68, 0.27) * soft(n.y, 0.34);
    return mix(base, mix(surface, satin, silver), amount * (1 - smoothstep(radius-aa, radius+aa, dist)));
}

fragment float4 stageFragment(float4 position [[position]], constant Stage &s [[buffer(0)]]) {
    float2 size = s.viewport.xy;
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
    float2 source = rim(s.light.x);
    float power = s.light.y * (0.42 + energy * 0.85);
    float3 cool = float3(0.97, 0.96, 0.96);
    float3 color = 0;
    float breath = 0.92 + 0.08 * sin(s.viewport.z * 0.82);

    // Intersect an orthographic ray with the upper half of the sphere.
    float depth = sqrt(saturate(1.0 - radius * radius));
    float3 normal = float3(p.x, p.y * pitchCos + depth * pitchSin, -p.y * pitchSin + depth * pitchCos);
    float shell = 1.0 - smoothstep(1.0 - aa, 1.0 + aa, radius);
    shell *= smoothstep(-aa, aa, normal.y);
    float fresnel = pow(1.0 - depth, 2.7);
    float arc = atan2(p.x, max(0.0001, p.y + 0.02)) - yaw;
    float key = soft(arc + 0.77, 0.56) + 0.56 * soft(arc - 1.27, 0.32);
    float strip = soft(arc + 0.64, 0.21) * soft(radius - 0.945, 0.065)
                + 0.46 * soft(arc - 0.91, 0.34) * soft(radius - 0.93, 0.10);
    float canopy = length((p - float2(-0.045 + yaw, 0.48)) / float2(0.72, 0.49));
    float reflection = (1.0 - smoothstep(0.985, 1.006, canopy)) * pow(saturate(p.y), 4.0);
    float lip = soft(radius - 0.974, 0.009) * (0.4 + 0.6 * key);
    float sheen = (0.026 + 0.035 * normal.y + fresnel * (0.2 + 0.19 * key)
                   + 0.098 * strip + 0.046 * key * pow(radius, 4.0)
                   + 0.265 * reflection + 0.085 * lip) * breath;
    color += shell * cool * (sheen + 0.07 * s.effects.w);
    color += shell * cool * soft(radius - 0.997, aa * 1.25) * (0.12 + 0.16 * key);
    float glow = soft(p.x - source.x * (1 - 0.40 * pow(max(p.y - source.y, 0.0), 1.5)), 0.09 + 0.11 * energy)
               * soft(p.y - source.y, 0.56) * smoothstep(-0.07, 0.16, p.y - source.y);
    color += amber * power * shell * (0.24 * glow + 0.22 * fresnel * soft(arc - s.light.x, 0.28));

    float pixel = max(aa, fwidth(r));
    float floorMask = 1.0 - smoothstep(1.0 - pixel, 1.0 + pixel, r);
    float wave = s.effects.y * (0.24 + 1.5 * energy) * soft(r - s.effects.z, 0.112);
    color += floorMask * (cool * (0.027 + 0.032 * r) + amber * wave * 0.46);
    for (int i = 1; i <= 3; ++i) {
        color += soft(r - float(i) * 0.25, pixel * 0.85) * (cool * 0.19 + amber * wave);
    }
    float rimLine = soft(r - 1.0, pixel * 1.2);
    color += cool * (rimLine * (0.23 + 0.17 * key) + 0.085 * soft(r - 1.0, 0.036));
    color += cool * soft(r - 0.977, pixel * 0.85) * 0.126;
    color += amber * power * (0.17 * soft(length(p - source), 0.33) * floorMask
                           + 0.56 * soft(length(p - source), 0.25) * rimLine);

    float side = mix(s.sides.x, s.sides.y, wide);
    float rear = mix(s.sides.x, s.sides.z, wide);
    float angles[7] = { s.front.x, s.front.y, s.front.z, -side, side, -rear, rear };
    for (int i = 0; i < 7; ++i) {
        float presence = i >= 5 ? wide : 1;
        float2 beadPos = rim(angles[i] + yaw);
        color = bead(color, p - beadPos, 0.064 - 0.027 * beadPos.y, aa, presence, 0);
    }
    color *= 1.0 - 0.78 * soft(length(float2(p.x, (p.y + 0.05) * 2.1)), 0.093);
    color += amber * s.effects.y * (0.12 + energy * 0.45) * soft(radius, 0.18);
    color = bead(color, p, 0.065, aa, 1, 1);
    if (s.light.y > 0.001) {
        float dist = length(p - source);
        if (abs(s.light.z) > 0.004) {
            float a = atan2(floorPoint.x, floorPoint.y) - s.light.x;
            float t = -atan2(sin(a), cos(a)) / s.light.z;
            color += amber * power * soft(r - 1.0, 0.026) * 0.64 * smoothstep(0.0, 0.07, t)
                   * (1 - smoothstep(0.0, 1.0, t));
        }
        color += amber * power * (0.33 * soft(dist, 0.148) + 0.28 * soft(dist, 0.081));
        float3 orb = mix(amber * 0.77, pearl, soft(dist, 0.053));
        orb += 0.25 * soft(dist - 0.071, 0.007);
        color = mix(color, orb, s.light.y * (1.0 - smoothstep(0.075 - aa, 0.075 + aa, dist)));
    }
    return float4(saturate(color), 1);
}
