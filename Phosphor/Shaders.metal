#include <metal_stdlib>
using namespace metal;

// The Phosphor 3 look in Metal: the web engine's lit shading (phosphor.js MESH_FS: Blinn-Phong with
// Principled-style roughness and metallic, one sun, the fill point light, exp2 fog, gamma 2.2 out) and its
// gradient sky with the sun disc (SKY_FS). Colors arrive linear, as in the project JSON.

struct Frame {
    float4x4 viewProj;
    float4x4 invViewProj;
    float4 camPos;
    float4 sunDir;        // the way sunlight travels
    float4 sunColor;      // color * intensity
    float4 ambient;
    float4 fillPos;       // w: range
    float4 fillColor;     // w: 1 when the fill light is on
    float4 fogColor;      // w: density (0 = off)
    float4 horizon, zenith, ground;
    float4 skyInfo;       // x: sun size, y: toon bands (0 = smooth), z: time
};

struct Draw {
    float4x4 model;
    float4x4 normalM;
    float4 color;         // w: opacity
    float4 emissive;
    float4 mat;           // x: specular strength, y: shininess, z: metallic, w: mode (0 lit, 1 unlit, 2 toon, 3 water)
    float4 wave;          // x: wave amplitude
};

struct VIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float2 uv [[attribute(2)]]; };
struct VOut { float4 clip [[position]]; float3 world; float3 nor; };

vertex VOut meshVS(VIn v [[stage_in]], constant Frame& F [[buffer(1)]], constant Draw& D [[buffer(2)]],
                   const device float4* inst [[buffer(3)]], uint iid [[instance_id]]) {
    VOut o;
    float4 w = D.model * float4(v.pos, 1.0);
    w.xyz += inst[iid].xyz;                                   // infinite ground: one tile per instance
    if (D.mat.w == 3.0 && v.nor.y > 0.5) {                    // water: a gentle swell on the top face
        float t = F.skyInfo.z, a = D.wave.x * 0.12;
        w.y += a * (sin(w.x * 0.35 + t * 1.1) + 0.6 * sin(w.z * 0.47 - t * 0.9) + 0.35 * sin((w.x + w.z) * 0.8 + t * 1.7));
    }
    o.world = w.xyz;
    o.nor = normalize((D.normalM * float4(v.nor, 0.0)).xyz);
    o.clip = F.viewProj * w;
    return o;
}

static float3 fogIt(float3 c, float3 world, constant Frame& F) {
    float d = F.fogColor.w;
    if (d <= 0.0005) return c;
    float dist = length(world - F.camPos.xyz);
    float f = 1.0 - exp(-d * d * dist * dist);
    return mix(c, F.fogColor.xyz, clamp(f, 0.0, 1.0));
}

fragment float4 meshFS(VOut i [[stage_in]], bool front [[front_facing]], constant Frame& F [[buffer(1)]], constant Draw& D [[buffer(2)]]) {
    float3 base = D.color.xyz;
    float mode = D.mat.w;
    float3 color;
    if (mode == 1.0) {
        color = base + D.emissive.xyz;
    } else {
        float3 N = normalize(i.nor);
        if (mode == 3.0 && !front) N = -N;                    // water is a double-sided plane
        float3 V = normalize(F.camPos.xyz - i.world);
        float specStr = D.mat.x, shin = D.mat.y, metal = clamp(D.mat.z, 0.0, 1.0);
        float3 dif = base * (1.0 - metal), specCol = mix(float3(1.0), base, metal);
        bool toon = mode == 2.0;
        float3 lit = F.ambient.xyz * base;
        {
            float3 L = normalize(-F.sunDir.xyz);
            float nl = max(dot(N, L), 0.0);
            float3 H = normalize(L + V);
            float sp = pow(max(dot(N, H), 0.0), shin) * specStr;
            if (toon) { nl = floor(nl * 3.0 + 0.5) / 3.0; sp = step(0.5, sp / max(specStr, 1e-4)) * specStr * 0.5; }
            lit += F.sunColor.xyz * (dif * nl + specCol * sp * step(0.001, nl));
        }
        if (F.fillColor.w > 0.0) {
            float3 d = F.fillPos.xyz - i.world;
            float dist = length(d);
            float3 L = d / max(dist, 1e-4);
            float att = clamp(1.0 - dist / F.fillPos.w, 0.0, 1.0); att *= att;
            float nl = max(dot(N, L), 0.0);
            float3 H = normalize(L + V);
            float sp = pow(max(dot(N, H), 0.0), shin) * specStr;
            if (toon) { nl = floor(nl * att * 3.0 + 0.5) / 3.0; att = 1.0; }
            lit += F.fillColor.xyz * att * (dif * nl + specCol * sp * step(0.001, nl));
        }
        if (mode == 3.0) {                                    // water: a sky-colored sheen toward the horizon
            float fres = pow(1.0 - max(dot(N, V), 0.0), 4.0);
            lit = mix(lit, F.horizon.xyz * 1.2, fres * 0.6);
        }
        color = lit + D.emissive.xyz;
    }
    color = fogIt(color, i.world, F);
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), D.color.w);
}

// ---- the sky: one triangle over the screen, behind everything
struct SkyOut { float4 clip [[position]]; float2 ndc; };

vertex SkyOut skyVS(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
    SkyOut o; o.clip = float4(p, 1.0, 1.0); o.ndc = p; return o;
}

static float3 sunDisc(float3 d, constant Frame& F) {
    float s = max(dot(d, normalize(-F.sunDir.xyz)), 0.0), size = F.skyInfo.x;
    float glow = clamp(0.72 / max(size, 0.001), 8.0, 200.0);
    return F.sunColor.xyz / max(F.sunColor.w, 1e-3) * (smoothstep(1.0 - size, 1.0 - size * 0.35, s) + pow(s, glow) * 0.18);
}

fragment float4 skyFS(SkyOut i [[stage_in]], constant Frame& F [[buffer(1)]]) {
    float4 a = F.invViewProj * float4(i.ndc, 1.0, 1.0), b = F.invViewProj * float4(i.ndc, 0.0, 1.0);
    float3 d = normalize(a.xyz / a.w - b.xyz / b.w);
    float t = d.y;
    float3 color;
    float bands = F.skyInfo.y;
    if (bands > 0.0) {                                       // toon sky: the gradient in flat bands, a hard sun
        float n = max(bands, 2.0);
        float bv = t >= 0.0 ? pow(t, 0.55) : pow(-t, 0.5);
        float k = floor(bv * n) / (n - 1.0);
        color = t >= 0.0 ? mix(F.horizon.xyz, F.zenith.xyz, clamp(k, 0.0, 1.0)) : mix(F.horizon.xyz, F.ground.xyz, clamp(k, 0.0, 1.0));
        float sdot = max(dot(d, normalize(-F.sunDir.xyz)), 0.0), size = F.skyInfo.x;
        float3 sc = F.sunColor.xyz / max(F.sunColor.w, 1e-3);
        color = mix(color, sc * 1.6, step(1.0 - size, sdot));
        color = mix(color, sc * 0.9, (step(1.0 - size * 1.45, sdot) - step(1.0 - size * 1.25, sdot)) * 0.85);
    } else {
        color = t >= 0.0 ? mix(F.horizon.xyz, F.zenith.xyz, pow(t, 0.55)) : mix(F.horizon.xyz, F.ground.xyz, pow(-t, 0.5));
        color += sunDisc(d, F);
    }
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
}
