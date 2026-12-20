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
    float4 uvs;           // xy: top and bottom faces' UV scale, zw: the walls' (applyTile)
    float4 maps;          // 1 where the material has: x albedo, y normal, z roughness, w ambient occlusion
    float4 extra;         // x: normal map green flip (-1 for DirectX maps)
};

struct VIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float2 uv [[attribute(2)]]; };
struct VOut { float4 clip [[position]]; float3 world; float3 nor; float2 uv; };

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
    o.uv = v.uv * (abs(v.nor.y) > 0.5 ? D.uvs.xy : D.uvs.zw);   // tops/bottoms vs walls tile independently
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

// cotangent-frame normal mapping (Schüler), no per-vertex tangents, as phosphor.js perturbNormal
static float3 perturbNormal(float3 N, float3 wp, float2 uv, float3 mapN) {
    float3 dp1 = dfdx(wp), dp2 = dfdy(wp);
    float2 duv1 = dfdx(uv), duv2 = dfdy(uv);
    float3 dp2p = cross(dp2, N), dp1p = cross(N, dp1);
    float3 T = dp2p * duv1.x + dp1p * duv2.x;
    float3 B = dp2p * duv1.y + dp1p * duv2.y;
    float inv = rsqrt(max(max(dot(T, T), dot(B, B)), 1e-20));
    return normalize(float3x3(T * inv, B * inv, N) * mapN);
}

fragment float4 meshFS(VOut i [[stage_in]], bool front [[front_facing]], constant Frame& F [[buffer(1)]], constant Draw& D [[buffer(2)]],
                       texture2d<float> tMap [[texture(0)]], texture2d<float> tNormal [[texture(1)]],
                       texture2d<float> tRough [[texture(2)]], texture2d<float> tAo [[texture(3)]], sampler smp [[sampler(0)]]) {
    float3 base = D.color.xyz;
    float2 uv = i.uv;
    if (D.maps.x > 0.5) base *= tMap.sample(smp, uv).rgb;    // sRGB texture: reads back linear
    float ao = D.maps.w > 0.5 ? tAo.sample(smp, uv).r : 1.0;
    float mode = D.mat.w;
    float3 color;
    if (mode == 1.0) {
        color = base + D.emissive.xyz;
    } else {
        float3 N = normalize(i.nor);
        if (mode == 3.0 && !front) N = -N;                    // water is a double-sided plane
        if (D.maps.y > 0.5) {
            float3 mapN = tNormal.sample(smp, uv).xyz * 2.0 - 1.0;
            mapN.y *= D.extra.x;
            N = perturbNormal(N, i.world, uv, mapN);
        }
        float3 V = normalize(F.camPos.xyz - i.world);
        float specStr = D.mat.x, shin = D.mat.y, metal = clamp(D.mat.z, 0.0, 1.0);
        if (D.maps.z > 0.5) {                                 // the roughness map tempers shininess and specular
            float r = tRough.sample(smp, uv).r;
            shin = mix(4.0, shin, pow(1.0 - r, 1.5));
            specStr *= 1.0 - r;
        }
        float3 dif = base * (1.0 - metal), specCol = mix(float3(1.0), base, metal);
        bool toon = mode == 2.0;
        float3 lit = F.ambient.xyz * base * ao;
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

// ============================================================ Islander: the open world
// The terrain (phosphor.js PH3_TERRAIN): four layers, 0 grass, 1 rock, 2 snow, 3 dirt, in texture arrays,
// blended by height, slope and the biome colors each vertex carries (dry, sand, paved).
struct Ter {
    float4 place;         // xyz: the node's corner relative to the origin
    float4 off;           // xy: the world origin mod 8192 m
    float4 levels;        // water level, snow line, treeline, rock slope
    float4 tile;          // meters per texture repeat, per layer
};
struct TVIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float2 uv [[attribute(2)]]; float4 col [[attribute(3)]]; };
struct TOut { float4 clip [[position]]; float3 world; float3 nor; float4 col; };

vertex TOut terrainVS(TVIn v [[stage_in]], constant Frame& F [[buffer(1)]], constant Ter& T [[buffer(2)]]) {
    TOut o;
    float3 w = v.pos + T.place.xyz;
    o.world = w; o.nor = v.nor; o.col = v.col;
    o.clip = F.viewProj * float4(w, 1.0);
    return o;
}

static float terHash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
static float terNoise(float2 p, float per) {
    float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    float2 j = fmod(i + 1.0, per); i = fmod(i, per);
    j = select(j, j + per, j < 0.0); i = select(i, i + per, i < 0.0);   // GLSL mod: never negative
    return mix(mix(terHash(i), terHash(float2(j.x, i.y)), f.x), mix(terHash(float2(i.x, j.y)), terHash(j), f.x), f.y);
}

fragment float4 terrainFS(TOut i [[stage_in]], constant Frame& F [[buffer(1)]], constant Ter& T [[buffer(2)]],
                          texture2d_array<float> tCol [[texture(0)]], texture2d_array<float> tNor [[texture(1)]],
                          texture2d_array<float> tRough [[texture(2)]], sampler smp [[sampler(0)]]) {
    float3 Ng = normalize(i.nor);
    float3 wpos = i.world;
    float h = wpos.y, slope = 1.0 - Ng.y;
    float dist = length(F.camPos.xyz - wpos);
    float nfade = 1.0 - smoothstep(250.0, 600.0, dist);
    float2 wp = wpos.xz + T.off.xy;
    float n = terNoise(wp / 32.0, 256.0) * 0.6 + terNoise(wp / 8.0, 1024.0) * 0.4;
    float4 L = T.levels;
    float rock = smoothstep(L.w - 0.06, L.w + 0.06, slope + (n - 0.5) * 0.12);
    float snow = smoothstep(L.y - 40.0, L.y + 40.0, h + (n - 0.5) * 90.0) * (1.0 - smoothstep(0.5, 0.68, slope));
    float paved = clamp(i.col.b * 1.6 - 0.25 + (n - 0.5) * 0.3, 0.0, 1.0);
    float shore = (1.0 - smoothstep(1.0, 5.0, h - L.x + (n - 0.5) * 3.0)) * (1.0 - paved);
    float alpine = smoothstep(L.z - 60.0, L.z + 60.0, h + (n - 0.5) * 80.0) * 0.85;
    float dirt = max(shore, alpine);
    float3 col = tCol.sample(smp, wp / T.tile.x, 0).rgb;
    float3 nm = float3(0, 0, 1);
    if (nfade > 0.0) nm = tNor.sample(smp, wp / T.tile.x, 0).xyz * 2.0 - 1.0;
    float r = tRough.sample(smp, wp / T.tile.x, 0).r;
    float dry = clamp(i.col.r + (n - 0.5) * 0.25 * i.col.r, 0.0, 1.0), sand = clamp(i.col.g + (n - 0.5) * 0.3 * i.col.g, 0.0, 1.0);
    float3 dc = tCol.sample(smp, wp / T.tile.w, 3).rgb;
    float3 sandCol = dot(dc, float3(0.3, 0.59, 0.11)) * float3(2.55, 1.9, 0.95);
    if (dry > 0.01) col = mix(col, dot(col, float3(0.3, 0.59, 0.11)) * float3(2.5, 1.95, 0.8), dry * 0.9);
    if (sand > 0.01) { col = mix(col, sandCol, sand); r = mix(r, 0.9, sand); dirt *= 1.0 - sand; }
    if (paved > 0.01) { col = mix(col, dot(dc, float3(0.3, 0.59, 0.11)) * float3(1.32, 1.3, 1.26), paved); r = mix(r, 0.85, paved); }
    float beach = shore / max(dirt, 0.001);
    if (dirt > 0.01) {
        col = mix(col, mix(dc, sandCol, 0.7 * clamp(beach, 0.0, 1.0)), dirt);
        r = mix(r, tRough.sample(smp, wp / T.tile.w, 3).r, dirt);
        if (nfade > 0.0) nm = mix(nm, tNor.sample(smp, wp / T.tile.w, 3).xyz * 2.0 - 1.0, dirt);
    }
    if (rock > 0.01) {                                    // triplanar rock on the steep faces
        float3 b = pow(abs(Ng), float3(4.0)); b /= (b.x + b.y + b.z);
        float3 P = float3(wpos.x + T.off.x, wpos.y, wpos.z + T.off.y) / T.tile[1];
        float3 rc = tCol.sample(smp, P.zy, 1).rgb * b.x + tCol.sample(smp, P.xz, 1).rgb * b.y + tCol.sample(smp, P.xy, 1).rgb * b.z;
        float rr = b.x * tRough.sample(smp, P.zy, 1).r + b.y * tRough.sample(smp, P.xz, 1).r + b.z * tRough.sample(smp, P.xy, 1).r;
        float3 rn = float3(0, 0, 1);
        if (nfade > 0.0) rn = normalize(b.x * (tNor.sample(smp, P.zy, 1).xyz * 2.0 - 1.0) + b.y * (tNor.sample(smp, P.xz, 1).xyz * 2.0 - 1.0)
                                        + b.z * (tNor.sample(smp, P.xy, 1).xyz * 2.0 - 1.0));
        col = mix(col, rc, rock); r = mix(r, rr, rock); nm = mix(nm, rn, rock);
    }
    if (snow > 0.01) {
        col = mix(col, tCol.sample(smp, wp / T.tile.z, 2).rgb, snow);
        r = mix(r, tRough.sample(smp, wp / T.tile.z, 2).r, snow);
        if (nfade > 0.0) nm = mix(nm, tNor.sample(smp, wp / T.tile.z, 2).xyz * 2.0 - 1.0, snow);
    }
    col *= 0.82 + 0.36 * terNoise(wp / 256.0, 32.0);
    float3 tn = normalize(mix(float3(0, 0, 1), nm, nfade));
    // the blended normal map on the geometric normal: tangent +x, bitangent +z (OpenGL maps, green up)
    float3 Tn = normalize(float3(1, 0, 0) - Ng * Ng.x), Bn = normalize(cross(Tn, Ng));
    float3 N = normalize(Tn * tn.x - Bn * tn.y + Ng * tn.z);
    float3 V = normalize(F.camPos.xyz - wpos);
    float shin = mix(4.0, 48.0, pow(1.0 - r, 1.5)), specStr = 0.25 * (1.0 - r);
    float3 lit = F.ambient.xyz * col;
    float3 Ls = normalize(-F.sunDir.xyz);
    float nl = max(dot(N, Ls), 0.0);
    float sp = pow(max(dot(N, normalize(Ls + V)), 0.0), shin) * specStr;
    lit += F.sunColor.xyz * (col * nl + sp * step(0.001, nl));
    float3 color = fogIt(lit, wpos, F);
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
}

// Trees and grass (flora.js): flat-shaded low-poly models, one instance per plant: [x y z yaw] [scale r g b].
struct Flo {
    float4 mat;           // x specular, y shininess, z wave amount (grass sway)
    float4 fade;          // xy center, z start, w end: the grass shrinks away toward the edge of its reach
};
struct FVIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float4 col [[attribute(3)]]; };
struct FOut { float4 clip [[position]]; float3 world; float3 nor; float3 col; };

vertex FOut floraVS(FVIn v [[stage_in]], constant Frame& F [[buffer(1)]], constant Flo& M [[buffer(2)]],
                    const device float4* inst [[buffer(3)]], uint iid [[instance_id]]) {
    float4 i0 = inst[iid * 2], i1 = inst[iid * 2 + 1];
    float ic = cos(i0.w), is = sin(i0.w);
    float3 lp = v.pos * i1.x;
    if (M.fade.w > 0.0) lp *= 1.0 - smoothstep(M.fade.z, M.fade.w, length(i0.xz - M.fade.xy));
    float t = F.skyInfo.z;
    if (M.mat.z > 0.0) lp.xz += float2(sin(t * 1.9 + i0.x * 0.37 + i0.z * 0.21), cos(t * 1.5 + i0.z * 0.33 - i0.x * 0.17)) * (M.mat.z * v.pos.y * v.pos.y);
    float3 w = float3(ic * lp.x + is * lp.z, lp.y, -is * lp.x + ic * lp.z) + i0.xyz;
    FOut o;
    o.world = w;
    o.nor = float3(ic * v.nor.x + is * v.nor.z, v.nor.y, -is * v.nor.x + ic * v.nor.z);
    o.col = v.col.rgb * i1.yzw;
    o.clip = F.viewProj * float4(w, 1.0);
    return o;
}

fragment float4 floraFS(FOut i [[stage_in]], bool front [[front_facing]], constant Frame& F [[buffer(1)]], constant Flo& M [[buffer(2)]]) {
    float3 N = normalize(i.nor);
    float3 V = normalize(F.camPos.xyz - i.world);
    float3 base = i.col;
    float3 lit = F.ambient.xyz * base;
    float3 L = normalize(-F.sunDir.xyz);
    float nl = max(dot(N, L), 0.0);
    float sp = pow(max(dot(N, normalize(L + V)), 0.0), M.mat.y) * M.mat.x;
    lit += F.sunColor.xyz * (base * nl + sp * step(0.001, nl));
    float3 color = fogIt(lit, i.world, F);
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
}
