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
    float4 clip;          // xyz n, w d: keep dot(p, n) + d >= 0 (all zero = off; mirror passes clip at the water plane)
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
    float4 extra;         // x: normal map green flip (-1 for DirectX maps), y: the map's alpha (1 cuts, 2 premultiplied), z: mapGlow
};

struct VIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float2 uv [[attribute(2)]]; float4 col [[attribute(3)]]; };
struct VOut { float4 clip [[position]]; float3 world; float3 nor; float2 uv; float4 col; float3 lpos; float3 lnor; };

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
    o.col = v.col;                                            // the geometry's area colors (white, all map, where it has none)
    o.lpos = v.pos; o.lnor = v.nor;                           // high graphics lays its textures on in the mesh's own space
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

// ---- high graphics (phosphor.js engine.hq, hq.js): the HDR sky photo as the light all around and in every gloss,
// Poly Haven's material textures laid on from three sides, deep water, a filmic curve (ACES). Fragment slots:
// buffer 8 (HQ), textures 10 (the sky photo, with its mips) and 11 (the materials: per class color + height, then
// normal xy + roughness + AO). A renderer without it binds them off (Water.swift HQSlots: a.x 0).
struct HQ {
    float4 a;             // x on, y exposure, z env scale (sky light), w spec scale (the sky as seen)
    float4 b;             // x yaw, y the photo's mip count, z the sky's scale, w this draw's texture layer (-1 none)
    float4 c;             // x 1 / meters per repeat, y strength, z water, w instanced
    float4 avg;           // the class's mean color (linear)
    float4 objScale;      // the object's scale
};
constexpr sampler hqEnvS(s_address::repeat, t_address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler hqTexS(address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
static float2 hqPanoUV(float3 d, constant HQ& Q) {
    float a = atan2(d.z, d.x) + Q.b.x;
    return float2(fract(a / 6.2831853 + 0.5), 0.5 - asin(clamp(d.y, -1.0, 1.0)) / 3.14159265);
}
static float3 hqEnv(float3 d, float lod, constant HQ& Q, texture2d<float> e) { return e.sample(hqEnvS, hqPanoUV(d, Q), level(max(lod, 0.0))).rgb * Q.a.z; }
static float3 hqSky(float3 d, float lod, constant HQ& Q, texture2d<float> e) { return e.sample(hqEnvS, hqPanoUV(d, Q), level(max(lod, 0.0))).rgb * Q.a.w; }
static float3 hqACES(float3 x) { x = max(x, float3(0.0)); return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }
static float4 hqTri(texture2d_array<float> t, float layer, float3 p, float3 w) {
    uint l = uint(layer + 0.5);
    return t.sample(hqTexS, p.zy, l) * w.x + t.sample(hqTexS, p.xz, l) * w.y + t.sample(hqTexS, p.xy, l) * w.z;
}
// the three projections' normal maps on the surface normal (whiteout blend), in the mesh's own space
static float3 hqTriNormal(texture2d_array<float> t, float layer, float3 p, float3 n, float3 w, float k) {
    uint l = uint(layer + 0.5);
    float2 tx = (t.sample(hqTexS, p.zy, l).xy * 2.0 - 1.0) * k;
    float2 ty = (t.sample(hqTexS, p.xz, l).xy * 2.0 - 1.0) * k;
    float2 tz = (t.sample(hqTexS, p.xy, l).xy * 2.0 - 1.0) * k;
    float3 nx = float3(tx + n.zy, n.x), ny = float3(ty + n.xz, n.y), nz = float3(tz + n.xy, n.z);
    return normalize(nx.zyx * w.x + ny.xzy * w.y + nz.xyz * w.z);
}
// the sky in a surface, by its gloss (Blinn-Phong exponent -> GGX roughness), as phosphor.js
static float3 hqGloss(float3 lit, float3 N, float3 V, float3 base, float shin, float specStr, float metal, float ao, constant HQ& Q, texture2d<float> e) {
    float r = clamp(pow(2.0 / (shin + 2.0), 0.25), 0.05, 1.0);
    float nv = max(dot(N, V), 0.0);
    float3 F0 = mix(float3(0.04), base, metal);
    float3 Fr = F0 + (max(float3(1.0 - r), F0) - F0) * pow(1.0 - nv, 5.0);
    float3 R = reflect(-V, N);
    if (R.y < 0.0) R.y *= 0.3;                // below the horizon: the ground, which the blurred sky's lower half stands in for
    float occ = ao * clamp(specStr * 2.2 + metal, 0.0, 1.0);
    float3 env = hqSky(R, r * (Q.b.y - 2.0), Q, e);
    return lit * (1.0 - Fr * occ * (1.0 - metal)) + env * Fr * occ;
}
// the sea's surface (phosphor.js hqWaveNormal): deep-water waves, long swell to short chop, fine ripples on top
static float hqH(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float hqRipple(float2 p) { float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hqH(i), hqH(i + float2(1, 0)), f.x), mix(hqH(i + float2(0, 1)), hqH(i + float2(1, 1)), f.x), f.y); }
static float3 hqWaveNormal(float2 p, float t, float amp, float foot) {
    float2 g = float2(0.0);
    for (int i = 0; i < 10; i++) {
        float fi = float(i);
        float L = 42.0 * pow(0.62, fi);
        float fade = 1.0 - smoothstep(L * 0.12, L * 0.3, foot);
        if (fade <= 0.0) break;
        float k = 6.2831853 / L, w = sqrt(9.81 * k);
        float ang = 0.45 + sin(fi * 2.399) * 1.1;
        float2 d = float2(cos(ang), sin(ang));
        float S = 0.11 * (0.7 + 0.3 * sin(fi * 1.7));
        float2 sg = p / (L * 2.3) + float2(fi * 7.31, fi * 3.17) - d * t * (0.5 * w / k) / (L * 2.3);
        float env = 0.15 + 1.5 * smoothstep(0.2, 0.8, hqRipple(sg)), wp = hqRipple(p / (L * 3.7) + float2(fi * 5.1 + 11.0, fi * 2.3)) - 0.5;
        g += d * (S * fade * env * cos(k * dot(d, p) - w * t + fi * 1.93 + wp * 7.0));
    }
    float rf = 1.0 - smoothstep(0.08, 0.25, foot);
    if (rf > 0.0) {
        float2 q = p * 3.1 + float2(t * 0.9, t * 0.55), e = float2(0.05, 0.0);
        float h0 = hqRipple(q), hx = hqRipple(q + e.xy), hz = hqRipple(q + e.yx);
        float2 q2 = p * 7.3 - float2(t * 1.3, -t * 0.4);
        float h1 = hqRipple(q2), h1x = hqRipple(q2 + e.xy), h1z = hqRipple(q2 + e.yx);
        g += (float2(hx - h0, hz - h0) * 0.9 + float2(h1x - h1, h1z - h1) * 0.5) * rf;
    }
    return normalize(float3(-g.x * amp, 1.0, -g.y * amp));
}

// ---- the sun's shadow (phosphor.js shadowFactorR): two depth maps from the sun, a near cascade around the player
// and a wide one out to the shadow range, sampled 3x3 over the hardware's 2x2 compare, the lookup pushed out along
// the normal by a few texels, the wide map fading out at its edge. Fragment slots: buffer 7, textures 8 and 9;
// a renderer without shadows binds them off (Water.swift ShadowSlots).
struct Shadow {
    float4x4 mat;         // world -> the wide map, [0, 1] (GL's: y up)
    float4x4 mat2;        // world -> the near map
    float4 info;          // x on, y near on, z the wide map's texel in meters, w the near map's
};
constexpr sampler shSmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
static float shPcf(depth2d<float> t, float3 p, float bias, int r) {
    float2 ts = 1.0 / float2(t.get_width(), t.get_height());
    float sum = 0.0, n = 0.0;
    for (int x = -2; x <= 2; x++)
        for (int y = -2; y <= 2; y++) {
            if (abs(x) > r || abs(y) > r) continue;
            float2 q = p.xy + float2(float(x), float(y)) * ts;
            sum += t.sample_compare(shSmp, float2(q.x, 1.0 - q.y), p.z - bias); n += 1.0;   // Metal's rows run down
        }
    return sum / n;
}
static float shadowAt(float3 wpos, float3 N, float3 L, int r, constant Shadow& SH, depth2d<float> t1, depth2d<float> t2) {
    if (SH.info.x < 0.5) return 1.0;
    float nl = clamp(dot(N, L), 0.0, 1.0);
    float grazing = 1.0 + 2.5 * (1.0 - nl);
    float slope = 1.0 + 3.0 * sqrt(1.0 - nl * nl);
    if (SH.info.y > 0.5) {
        float4 sp2 = SH.mat2 * float4(wpos + N * SH.info.w * slope, 1.0);
        float3 q = sp2.xyz / sp2.w;
        float2 cq = abs(q.xy - 0.5) * 2.0;
        if (q.z > 0.0 && q.z < 1.0 && max(cq.x, cq.y) < 0.96) {
            float ts2 = 1.0 / float(t2.get_width());
            return shPcf(t2, q, ts2 * 2.0 / 3.6 * grazing, r);
        }
    }
    float4 sp = SH.mat * float4(wpos + N * SH.info.z * slope, 1.0);
    float3 p = sp.xyz / sp.w;
    if (p.z <= 0.0 || p.z >= 1.0) return 1.0;
    float2 c = abs(p.xy - 0.5) * 2.0;
    float inside = 1.0 - smoothstep(0.82, 1.0, max(c.x, c.y));
    if (inside <= 0.0) return 1.0;
    float ts = 1.0 / float(t1.get_width());
    return mix(1.0, shPcf(t1, p, ts * 2.0 / 3.6 * grazing, r), inside);
}
// the sun term's shadow, as phosphor.js: only where the sun reaches, and none on a surface already turning away
static float sunShadow(float nl, float3 wpos, float3 N, float3 L, int r, constant Shadow& SH, depth2d<float> t1, depth2d<float> t2) {
    float sh = nl > 0.001 ? shadowAt(wpos, N, L, r, SH, t1, t2) : 1.0;
    return mix(1.0, sh, smoothstep(0.1, 0.35, nl));
}

// the depth passes that make the maps (phosphor.js SHADOW_VS): meshes, with one world offset per tile, and
// instanced plants ([x y z yaw] [scale ...], no sway)
struct ShVIn { float3 pos [[attribute(0)]]; };
struct ShOut { float4 clip [[position]]; };
struct ShDraw { float4x4 vp; float4x4 model; };
vertex ShOut shadowVS(ShVIn v [[stage_in]], constant ShDraw& S [[buffer(2)]], const device float4* inst [[buffer(3)]], uint iid [[instance_id]]) {
    float4 w = S.model * float4(v.pos, 1.0);
    w.xz += inst[iid].xz;
    ShOut o; o.clip = S.vp * w; return o;
}
vertex ShOut shadowInstVS(ShVIn v [[stage_in]], constant ShDraw& S [[buffer(2)]], const device float4* inst [[buffer(3)]], uint iid [[instance_id]]) {
    float4 i0 = inst[iid * 2], i1 = inst[iid * 2 + 1];
    float ic = cos(i0.w), is = sin(i0.w);
    float3 lp = v.pos * i1.x;
    float4 w = S.model * float4(float3(ic * lp.x + is * lp.z, lp.y, -is * lp.x + ic * lp.z) + i0.xyz, 1.0);
    ShOut o; o.clip = S.vp * w; return o;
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
                       texture2d<float> tRough [[texture(2)]], texture2d<float> tAo [[texture(3)]], sampler smp [[sampler(0)]],
                       constant Shadow& SH [[buffer(7)]], depth2d<float> tSh [[texture(8)]], depth2d<float> tSh2 [[texture(9)]],
                       constant HQ& Q [[buffer(8)]], texture2d<float> tEnv [[texture(10)]], texture2d_array<float> tHQ [[texture(11)]]) {
    if (dot(F.clip.xyz, F.clip.xyz) > 0.5 && dot(i.world, F.clip.xyz) + F.clip.w < 0.0) discard_fragment();   // submerged geometry stays out of reflections
    bool hq = Q.a.x > 0.5;
    float3 base = D.color.xyz;
    float2 uv = i.uv;
    float mapA = 1.0;
    if (D.maps.x > 0.5) { float4 tx = tMap.sample(smp, uv);   // as phosphor.js: an sRGB texture reads back linear
        if (D.extra.y == 2.0) { mapA = tx.a; if (mapA < 0.02) discard_fragment(); base *= pow(tx.rgb / mapA, float3(2.2)); }
        else { base *= tx.rgb; if (D.extra.y == 1.0) { mapA = tx.a; if (mapA < 0.02) discard_fragment(); } } }
    base = i.col.rgb * mix(D.color.xyz, base, i.col.a);    // phosphor.js: the vertex color's alpha says how much is the map's
    float hqAO = 1.0, hqR = -1.0; float3 hqLN = float3(0.0); bool hqT = false;
    if (hq && Q.b.w >= 0.0) {                                 // high graphics: the class's real texture, as detail on the object's color
        float3 ln = normalize(i.lnor);
        float3 tw = pow(abs(ln), float3(4.0)); tw /= (tw.x + tw.y + tw.z + 1e-5);
        float3 tp = i.lpos * Q.objScale.xyz * Q.c.x;
        float k = Q.c.y * (1.0 - smoothstep(300.0, 700.0, length(F.camPos.xyz - i.world)));
        if (k > 0.005) {
            float4 ta = hqTri(tHQ, Q.b.w * 2.0, tp, tw), tb = hqTri(tHQ, Q.b.w * 2.0 + 1.0, tp, tw);
            float3 alb = pow(ta.rgb, float3(2.2)) / max(Q.avg.xyz, float3(0.02));
            base *= mix(float3(1.0), clamp(alb, 0.0, 2.6), k);
            hqAO = mix(1.0, tb.a * (0.65 + 0.35 * ta.a), k);
            hqR = tb.b; hqT = true;
            if (Q.c.w < 0.5) hqLN = hqTriNormal(tHQ, Q.b.w * 2.0 + 1.0, tp, ln, tw, min(k * 1.4, 1.0));
        }
    }
    float ao = (D.maps.w > 0.5 ? tAo.sample(smp, uv).r : 1.0) * hqAO;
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
        if (hqT && dot(hqLN, hqLN) > 0.5) { float3 Nt = normalize((D.normalM * float4(hqLN, 0.0)).xyz); if (dot(Nt, N) > 0.0) N = Nt; }
        float3 V = normalize(F.camPos.xyz - i.world);
        float specStr = D.mat.x, shin = D.mat.y, metal = clamp(D.mat.z, 0.0, 1.0);
        if (D.maps.z > 0.5) {                                 // the roughness map tempers shininess and specular
            float r = tRough.sample(smp, uv).r;
            shin = mix(4.0, shin, pow(1.0 - r, 1.5));
            specStr *= 1.0 - r;
        }
        if (hqT && hqR >= 0.0) {                              // the texture's roughness: rough patches go matte, smooth ones keep their shine
            shin = mix(shin, mix(4.0, shin, pow(1.0 - hqR, 1.5)), Q.c.y);
            specStr *= mix(1.0, 1.15 - hqR * 0.8, Q.c.y);
        }
        float3 dif = base * (1.0 - metal), specCol = mix(float3(1.0), base, metal);
        bool toon = mode == 2.0;
        float3 lit = F.ambient.xyz * base * ao;
        if (hq) lit = hqEnv(N, Q.b.y - 3.0, Q, tEnv) * dif * ao;   // sky light: the whole sky, blurred, from where the surface faces
        {
            float3 L = normalize(-F.sunDir.xyz);
            float nl = max(dot(N, L), 0.0);
            float3 H = normalize(L + V);
            float sp = pow(max(dot(N, H), 0.0), shin) * specStr;
            float sh = sunShadow(nl, i.world, N, L, toon || hq ? 2 : 1, SH, tSh, tSh2);
            if (toon) { nl = floor(nl * 3.0 + 0.5) / 3.0; sp = step(0.5, sp / max(specStr, 1e-4)) * specStr * 0.5; }
            lit += F.sunColor.xyz * sh * (dif * nl + specCol * sp * step(0.001, nl));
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
        if (hq && Q.c.z < 0.5) lit = hqGloss(lit, N, V, base, shin, specStr, metal, ao, Q, tEnv);
        if (mode == 3.0 && !hq) {                             // water: a sky-colored sheen toward the horizon
            float fres = pow(1.0 - max(dot(N, V), 0.0), 4.0);
            lit = mix(lit, F.horizon.xyz * 1.2, fres * 0.6);
        }
        color = lit + D.emissive.xyz;
    }
    if (D.extra.z > 0.0 && D.maps.x > 0.5) color += base * smoothstep(0.22, 0.6, max(base.r, max(base.g, base.b))) * D.extra.z;   // mapGlow
    color = fogIt(color, i.world, F);
    if (hq) color = hqACES(color * Q.a.y);                    // high graphics: a filmic curve before the gamma
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), D.color.w * mapA);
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

fragment float4 skyFS(SkyOut i [[stage_in]], constant Frame& F [[buffer(1)]],
                      constant HQ& Q [[buffer(8)]], texture2d<float> tEnv [[texture(10)]]) {
    float4 a = F.invViewProj * float4(i.ndc, 1.0, 1.0), b = F.invViewProj * float4(i.ndc, 0.0, 1.0);
    float3 d = normalize(a.xyz / a.w - b.xyz / b.w);
    float t = d.y;
    float3 color;
    float bands = F.skyInfo.y;
    if (Q.a.x > 0.5) {                                       // high graphics: the HDR photo, with the game's sun or moon on it
        color = tEnv.sample(hqEnvS, hqPanoUV(d, Q), level(0.0)).rgb * Q.b.z;
        color += sunDisc(d, F) * 14.0 * step(-0.02, d.y);   // the photo's own sun was painted out
        return float4(pow(max(hqACES(color * Q.a.y), 0.0), float3(1.0 / 2.2)), 1.0);
    }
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
                          texture2d_array<float> tRough [[texture(2)]], sampler smp [[sampler(0)]],
                          constant Shadow& SH [[buffer(7)]], depth2d<float> tSh [[texture(8)]], depth2d<float> tSh2 [[texture(9)]],
                          constant HQ& Q [[buffer(8)]], texture2d<float> tEnv [[texture(10)]]) {
    bool hq = Q.a.x > 0.5;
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
    float3 lit = hq ? hqEnv(N, Q.b.y - 3.0, Q, tEnv) * col : F.ambient.xyz * col;
    float3 Ls = normalize(-F.sunDir.xyz);
    float nl = max(dot(N, Ls), 0.0);
    float sp = pow(max(dot(N, normalize(Ls + V)), 0.0), shin) * specStr;
    lit += F.sunColor.xyz * sunShadow(nl, wpos, N, Ls, hq ? 2 : 1, SH, tSh, tSh2) * (col * nl + sp * step(0.001, nl));
    if (hq) lit = hqGloss(lit, N, V, col, shin, specStr, 0.0, 1.0, Q, tEnv);
    float3 color = fogIt(lit, wpos, F);
    if (hq) color = hqACES(color * Q.a.y);
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
}

// Trees and grass (flora.js): flat-shaded low-poly models, one instance per plant: [x y z yaw] [scale r g b].
struct Flo {
    float4 mat;           // x specular, y shininess, z wave amount (grass sway)
    float4 fade;          // xy center, z start, w end: the grass shrinks away toward the edge of its reach
};
struct FVIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float4 col [[attribute(3)]]; };
struct FOut { float4 clip [[position]]; float3 world; float3 nor; float3 col; float3 lpos; float3 lnor; };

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
    o.lpos = v.pos; o.lnor = v.nor;
    o.clip = F.viewProj * float4(w, 1.0);
    return o;
}

fragment float4 floraFS(FOut i [[stage_in]], bool front [[front_facing]], constant Frame& F [[buffer(1)]], constant Flo& M [[buffer(2)]],
                        constant Shadow& SH [[buffer(7)]], depth2d<float> tSh [[texture(8)]], depth2d<float> tSh2 [[texture(9)]],
                        constant HQ& Q [[buffer(8)]], texture2d<float> tEnv [[texture(10)]], texture2d_array<float> tHQ [[texture(11)]]) {
    bool hq = Q.a.x > 0.5;
    float3 N = normalize(i.nor);
    float3 V = normalize(F.camPos.xyz - i.world);
    float3 base = i.col;
    float shin = M.mat.y, specStr = M.mat.x, ao = 1.0;
    if (hq && Q.b.w >= 0.0) {                                // high graphics: the plant's class texture (foliage, bark), no normal map, as phosphor.js
        float3 ln = normalize(i.lnor);
        float3 tw = pow(abs(ln), float3(4.0)); tw /= (tw.x + tw.y + tw.z + 1e-5);
        float3 tp = i.lpos * Q.c.x;
        float k = Q.c.y * (1.0 - smoothstep(300.0, 700.0, length(F.camPos.xyz - i.world)));
        if (k > 0.005) {
            float4 ta = hqTri(tHQ, Q.b.w * 2.0, tp, tw), tb = hqTri(tHQ, Q.b.w * 2.0 + 1.0, tp, tw);
            base *= mix(float3(1.0), clamp(pow(ta.rgb, float3(2.2)) / max(Q.avg.xyz, float3(0.02)), 0.0, 2.6), k);
            ao = mix(1.0, tb.a * (0.65 + 0.35 * ta.a), k);
            shin = mix(shin, mix(4.0, shin, pow(1.0 - tb.b, 1.5)), Q.c.y);
            specStr *= mix(1.0, 1.15 - tb.b * 0.8, Q.c.y);
        }
    }
    float3 lit = hq ? hqEnv(N, Q.b.y - 3.0, Q, tEnv) * base * ao : F.ambient.xyz * base;
    float3 L = normalize(-F.sunDir.xyz);
    float nl = max(dot(N, L), 0.0);
    float sp = pow(max(dot(N, normalize(L + V)), 0.0), shin) * specStr;
    lit += F.sunColor.xyz * sunShadow(nl, i.world, N, L, hq ? 2 : 1, SH, tSh, tSh2) * (base * nl + sp * step(0.001, nl));
    if (hq) lit = hqGloss(lit, N, V, base, shin, specStr, 0.0, ao, Q, tEnv);
    float3 color = fogIt(lit, i.world, F);
    if (hq) color = hqACES(color * Q.a.y);
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
}

// ============================================================ water, as phosphor.js draws it (MESH_VS + MESH_FS with uWaveAmp,
// uRefract, uCloud, uWaveTint, uMirrorOn, uReflOn and the water depth map; the default graphics path, HQ off)
struct WaterU {
    float4 col;           // rgb the water's color, w opacity (waterAlpha)
    float4 wave;          // x waveAmp, y waveTint (wavePeak), z refraction (refract2), w cloudiness
    float4 tint;          // rgb what the crests shift toward (waveTintColor)
    float4 cloud;         // rgb the murk's color
    float4 depthO;        // the depth map's corner x, z, 1 / span, on (waterdepth.js)
    float4 refl;          // x scene reflections (sky), y live mirror feed, z reflect, w specular
    float4 misc;          // x shininess, yz the viewport in pixels
};
struct WOut { float4 clip [[position]]; float3 world; float3 nor; float wave; };

// the water's swell: value noise (no pattern to repeat), each layer drifting its own way
static float vwH(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
static float vwN(float2 p) { float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    return mix(mix(vwH(i), vwH(i + float2(1, 0)), f.x), mix(vwH(i + float2(0, 1)), vwH(i + float2(1, 1)), f.x), f.y); }

vertex WOut waterVS(VIn v [[stage_in]], constant Frame& F [[buffer(1)]], constant Draw& D [[buffer(2)]],
                    const device float4* inst [[buffer(3)]], constant WaterU& U [[buffer(4)]], uint iid [[instance_id]]) {
    WOut o;
    float4 world = D.model * float4(v.pos, 1.0);
    world.xyz += inst[iid].xyz;                               // endless water: one tile per instance
    float uTime = F.skyInfo.z, uWaveAmp = U.wave.x;
    o.wave = 0.5;
    if (uWaveAmp > 0.0) {   // gentle interfering swells (world-space: continuous across tiles)
        float2 wp = world.xz;
        float n1 = vwN(wp / 13.0 + float2(uTime * 0.11, uTime * 0.05)),
              n2 = vwN(float2x2(float2(0.8, -0.6), float2(0.6, 0.8)) * wp / 7.0 - float2(uTime * 0.07, -uTime * 0.16) + 17.0),
              n3 = vwN(float2x2(float2(0.5, 0.87), float2(-0.87, 0.5)) * wp / 29.0 + float2(-uTime * 0.04, uTime * 0.06) + 41.0);
        float wsum = clamp((n1 * 0.45 + n2 * 0.3 + n3 * 0.25 - 0.5) * 2.6, -1.0, 1.0);
        world.y += wsum * uWaveAmp;
        o.wave = clamp(wsum * 0.5 + 0.5, 0.0, 1.0);
    }
    o.world = world.xyz;
    o.nor = (D.normalM * float4(v.nor, 0.0)).xyz;
    o.clip = F.viewProj * world;
    return o;
}

static float3 envGradient(float3 d, constant Frame& F) {
    float t = d.y;
    return t >= 0.0 ? mix(F.horizon.xyz, F.zenith.xyz, pow(t, 0.55)) : mix(F.horizon.xyz, F.ground.xyz, pow(-t, 0.5));
}

fragment float4 waterFS(WOut i [[stage_in]], constant Frame& F [[buffer(1)]], constant WaterU& U [[buffer(4)]],
                        texture2d<float> tRefract [[texture(4)]], texture2d<float> tWDepth [[texture(5)]], texture2d<float> tMirror [[texture(6)]],
                        constant Shadow& SH [[buffer(7)]], depth2d<float> tSh [[texture(8)]], depth2d<float> tSh2 [[texture(9)]],
                        constant HQ& Q [[buffer(8)]], texture2d<float> tEnv [[texture(10)]]) {
    constexpr sampler cs(filter::linear, address::clamp_to_edge);
    if (dot(F.clip.xyz, F.clip.xyz) > 0.5 && dot(i.world, F.clip.xyz) + F.clip.w < 0.0) discard_fragment();
    float uTime = F.skyInfo.z, uWaveAmp = U.wave.x, uRefract = U.wave.z, uCloud = U.wave.w, uOpacity = U.col.w;
    float2 uViewport = U.misc.yz;
    float3 vWorldPos = i.world;
    if (Q.a.x > 0.5 && F.camPos.y > vWorldPos.y && U.misc.w < 0.5) {
        // high-graphics water (phosphor.js), composed after the filmic curve (the refraction feed already went through it).
        // The screen's y runs down in Metal: a lookup's GL offset (x, y) is (x, -y) here.
        float3 V = normalize(F.camPos.xyz - vWorldPos), L = normalize(-F.sunDir.xyz);
        float dist = length(F.camPos.xyz - vWorldPos);
        float foot = dist * 2.0 / max(uViewport.y, 1.0);
        float3 Nw = hqWaveNormal(vWorldPos.xz, uTime, clamp(uWaveAmp * 5.0, 0.35, 1.6), foot);
        float nv = max(dot(Nw, V), 0.0);
        float Fr = 0.02 + 0.98 * pow(1.0 - nv, 5.0);
        float3 R = reflect(-V, Nw); R.y = abs(R.y) + 0.02;
        float3 refl = hqACES(hqSky(normalize(R), 0.6, Q, tEnv) * Q.a.y);
        float3 H = normalize(L + V);
        float a = mix(0.06, 0.22, smoothstep(0.0, 1.0, foot)); float a2 = a * a;
        float nh = max(dot(Nw, H), 0.0), dd = nh * nh * (a2 - 1.0) + 1.0;
        float Dg = a2 / (3.14159 * dd * dd);
        float Fs = 0.02 + 0.98 * pow(1.0 - max(dot(H, V), 0.0), 5.0);
        float sh = dot(Nw, L) > 0.0 ? shadowAt(vWorldPos, float3(0.0, 1.0, 0.0), L, 1, SH, tSh, tSh2) : 0.0;
        float3 glint = F.sunColor.xyz * Dg * Fs * 0.25 / max(nv, 0.15) * max(dot(Nw, L), 0.0) * sh;
        float3 sky = hqEnv(float3(0.0, 1.0, 0.0), Q.b.y - 3.0, Q, tEnv);
        float3 bodyLin = U.col.xyz * (sky * 0.9 + F.sunColor.xyz * max(L.y, 0.0) * 0.25);
        float crest = clamp(dot(Nw.xz, normalize(L.xz + 1e-4)) * 3.0, 0.0, 1.0) * pow(max(dot(V, -L) * 0.5 + 0.5, 0.0), 3.0);
        bodyLin += U.col.xyz * float3(0.3, 1.0, 0.8) * F.sunColor.xyz * crest * 0.35;
        float3 body = hqACES(bodyLin * Q.a.y);
        float3 refr = body;
        if (uRefract > 0.0) {
            float3 Tn = refract(-V, Nw, 1.0 / 1.33);
            float cosT = max(-Tn.y, 0.2);
            float dep = 5.0;
            if (U.depthO.w > 0.5) {
                float2 t = (vWorldPos.xz - U.depthO.xy) * U.depthO.z;
                dep = (t.x < 0.0 || t.y < 0.0 || t.x > 1.0 || t.y > 1.0) ? 8.0 : max(tWDepth.sample(cs, t).r, 0.0);
            }
            float3 T = exp(-float3(0.45, 0.075, 0.035) * dep / cosT);
            float2 ruv = clamp(i.clip.xy / uViewport + Nw.xz * 0.035, 0.001, 0.999);
            float3 bg = pow(tRefract.sample(cs, ruv).rgb, float3(2.2));
            refr = bg * T + body * (1.0 - T);
        }
        float3 wc = mix(refr, refl, Fr) + hqACES(glint * Q.a.y);
        if (F.fogColor.w > 0.0005) {
            float f = 1.0 - exp(-F.fogColor.w * F.fogColor.w * dist * dist);
            wc = mix(wc, hqACES(F.fogColor.xyz * Q.a.y), clamp(f, 0.0, 1.0));
        }
        return float4(pow(clamp(wc, 0.0, 1.0), float3(1.0 / 2.2)), uRefract > 0.0 ? 1.0 : mix(0.82, 1.0, Fr) * uOpacity / max(uOpacity, 0.01));
    }
    // the screen's y runs down in Metal and up in GL: a warp's y is flipped where it moves a screen lookup
    float2 gWarp = float2(0.0);
    if (uRefract > 0.0) {   // screen-space warp that follows the wave slopes
        float wa = clamp(uWaveAmp, 0.15, 2.5);
        float d3 = 0.6 * cos((vWorldPos.x + vWorldPos.z) * 0.3 + uTime * 0.7);
        gWarp = float2(cos(vWorldPos.x * 0.6 + uTime * 1.4) + d3,
                       -sin(vWorldPos.z * 0.45 + uTime * 1.1) + d3) * (0.022 * uRefract * wa);
        // small chop: layered high-frequency ripples riding the big swells
        float2 np = vWorldPos.xz;
        gWarp += float2(
            sin(np.x * 3.1 + np.y * 2.3 + uTime * 2.9) + 0.7 * sin(np.x * 6.7 - np.y * 4.1 + uTime * 4.3) + 0.5 * sin(np.y * 8.9 + uTime * 3.7),
            cos(np.y * 3.7 - np.x * 2.9 + uTime * 3.1) + 0.7 * cos(np.x * 5.3 + np.y * 6.1 - uTime * 3.9) + 0.5 * sin(np.x * 9.7 + uTime * 4.9)
        ) * (0.0045 * uRefract * (0.5 + 0.5 * wa));
    }
    float2 scr = i.clip.xy / uViewport;
    float2 gWarpS = float2(gWarp.x, -gWarp.y);
    float3 base = U.col.xyz;

    float3 N = normalize(i.nor);
    float3 V = normalize(F.camPos.xyz - vWorldPos);
    float shin = U.misc.x, specStr = U.refl.w;
    float3 dif = base, specCol = float3(1.0);
    float3 lit = F.ambient.xyz * base;
    {   // the sun
        float3 L = normalize(-F.sunDir.xyz);
        float nl = max(dot(N, L), 0.0);
        float3 H = normalize(L + V);
        float sp = pow(max(dot(N, H), 0.0), shin) * specStr;
        lit += F.sunColor.xyz * sunShadow(nl, vWorldPos, N, L, 1, SH, tSh, tSh2) * (dif * nl + specCol * sp * step(0.001, nl));
    }
    if (F.fillColor.w > 0.0) {   // the fill point light
        float3 d = F.fillPos.xyz - vWorldPos;
        float dist = length(d);
        float3 L = d / max(dist, 1e-4);
        float att = clamp(1.0 - dist / F.fillPos.w, 0.0, 1.0); att *= att;
        float nl = max(dot(N, L), 0.0);
        float3 H = normalize(L + V);
        float sp = pow(max(dot(N, H), 0.0), shin) * specStr;
        lit += F.fillColor.xyz * att * (dif * nl + specCol * sp * step(0.001, nl));
    }
    if (U.misc.w > 0.5) {   // a diagnostic (the js2swift parity harness), raw: the normal's length as it arrives, 1 where N is NaN, its y
        return float4(clamp(length(i.nor) * 0.25, 0.0, 1.0), isnan(N.y) ? 1.0 : 0.0, i.nor.y * 0.25 + 0.5, 1.0);
    }
    if (U.refl.x > 0.5 || U.refl.y > 0.5) {   // sky mirroring, or a live mirrored-camera feed
        float uReflect = U.refl.z;
        float mirror = clamp((shin - 8.0) / 92.0, 0.0, 1.0);
        float fres = pow(1.0 - max(dot(N, V), 0.0), 5.0);
        float fresTerm = mix(0.35 + 0.65 * fres, 1.0, clamp((uReflect - 1.0) * 0.5, 0.0, 1.0));
        float k = uReflect * specStr * mix(0.15, 0.85, mirror) * fresTerm;
        if (k > 0.003) {
            float3 env;
            if (U.refl.y > 0.5) env = pow(tMirror.sample(cs, scr + gWarpS).rgb, float3(2.2));   // waves bend the mirrored feed too
            else env = envGradient(reflect(-V, N), F);
            // reflected sun: a broad soft halo and a hot core; the refraction chop makes it glitter
            float3 Rs = reflect(-V, N);
            if (uRefract > 0.0) Rs = normalize(Rs + float3(gWarp.x, 0.0, gWarp.y) * 5.0);
            float sd = max(dot(Rs, -F.sunDir.xyz), 0.0);
            env += F.sunColor.xyz * (pow(sd, 80.0) * 1.1 + pow(sd, 900.0) * 3.5);
            lit = mix(lit, env * specCol, min(k, 0.95));
        }
    }
    float3 color = lit;
    color = fogIt(color, vWorldPos, F);
    float uWaveTint = U.wave.y;
    if (uWaveTint > 0.0) {   // crests shift toward the tint color; a whisper of it grades the whole surface
        float pk = smoothstep(0.6, 1.0, i.wave) * uWaveTint;
        color = mix(color, U.tint.xyz, uWaveTint * 0.12);
        color = mix(color, color * 0.35 + U.tint.xyz, pk);
    }
    if (uRefract > 0.0 || uCloud > 0.0) {   // refraction: what's under the water bends with the waves
        float2 ruv = clamp(scr + gWarpS * 1.6, 0.001, 0.999);
        float3 bg = pow(tRefract.sample(cs, ruv).rgb, float3(2.2));
        if (uCloud > 0.0) {   // colored murk billowing up from the bottom, denser at grazing views
            float grz = 1.0 - clamp(dot(V, N), 0.0, 1.0);
            float2 cp = vWorldPos.xz * 0.11 + float2(uTime * 0.05, -uTime * 0.033);
            float bil = 0.5 * sin(cp.x) * sin(cp.y)
                      + 0.3 * sin(cp.x * 2.3 + cp.y * 1.7 + uTime * 0.11)
                      + 0.2 * sin(cp.x * 4.7 - cp.y * 3.1 - uTime * 0.07);
            float murk = clamp(uCloud * (0.3 + 0.7 * grz) * (0.6 + 0.5 * bil), 0.0, 1.0);
            bg = mix(bg, U.cloud.xyz, murk);
        }
        // shallow: less of the water's own color (waterdepth.js)
        float shallow = 1.0;
        if (U.depthO.w > 0.5 && uWaveAmp > 0.0) {
            float2 t = (vWorldPos.xz - U.depthO.xy) * U.depthO.z;
            float dep = (t.x < 0.0 || t.y < 0.0 || t.x > 1.0 || t.y > 1.0) ? 8.0 : max(tWDepth.sample(cs, t).r, 0.0);
            shallow = pow(clamp(dep / 4.0, 0.0, 1.0), 0.7);
        }
        color = mix(bg, color, clamp(uOpacity * shallow, 0.0, 1.0));
        return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), 1.0);
    }
    return float4(pow(max(color, 0.0), float3(1.0 / 2.2)), uOpacity);
}

// ---- LIVE (rmlive.js, F8 or the LIVE button with high graphics on): the ground, the sea and the sky ray marched as
// you play, then the engine draws everything else on top, depth tested against the marched picture. The ground is
// a height field: the game's own terrain meshes drawn from above into three float textures round the camera. Its
// shading, the sea and the sky are rmlive.js HEAD and FS_MARCH line for line; the objects' shadows on the ground
// come from the engine's own sun shadow maps (buffer 7, textures 8 and 9). Rows run down in Metal, so the height
// fields and the sun map are drawn flipped and read straight.
struct Live {
    float4x4 viewProj;
    float4 tb0, tb1, tb2;   // the height fields: center x, z, span, texel
    float4 cam;             // xyz the camera, w the highest ground
    float4 camF;            // xyz forward, w tan(fov / 2)
    float4 camR;            // xyz right, w aspect
    float4 camU;            // xyz up, w one pixel's angle
    float4 sunL;            // xyz toward the sun, w sun on
    float4 sunC;            // xyz its color, w water on
    float4 disc;            // xyz the sky's sun, w its size
    float4 discCol;         // xyz its color, w fog on
    float4 fogCol;          // xyz the horizon's color, w fog density
    float4 scatter;         // xyz the water's own color, w the sea's height
    float4 misc;            // x wave strength, y time (s), z terrain textures on, w sun map on
    float4 lev, tile;       // the terrain's levels and texture tiles
    float4 sb;              // the sun map: center x, z, span
    float4 res;             // xy this pass's size, zw the world's origin
};
constexpr sampler liveHS(address::clamp_to_edge, filter::linear);
constexpr sampler liveTS(address::repeat, filter::linear, mip_filter::linear);
#define LIVE_ARGS constant Live& U, constant HQ& Q, constant Shadow& SH, texture2d<float> t0, texture2d<float> t1, texture2d<float> t2, \
    texture2d_array<float> ter, texture2d<float> sunT, depth2d<float> sh1, depth2d<float> sh2, texture2d<float> env
#define LIVE_PASS U, Q, SH, t0, t1, t2, ter, sunT, sh1, sh2, env
constant float3 LV_ABSORB = float3(0.45, 0.075, 0.035);

static float3 lvSky(float3 d, constant HQ& Q, texture2d<float> env) { return env.sample(hqEnvS, hqPanoUV(d, Q), level(0.0)).rgb * Q.b.z; }
static float3 lvDisc(float3 d, constant Live& U) {
    float s = max(dot(d, U.disc.xyz), 0.0), size = U.disc.w;
    float glow = clamp(0.72 / max(size, 0.001), 8.0, 200.0);
    return U.discCol.xyz * (smoothstep(1.0 - size, 1.0 - size * 0.35, s) + pow(s, glow) * 0.18) * 14.0 * step(-0.02, d.y);
}
static float lvH3(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float lvRip(float2 p) { float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    return mix(mix(lvH3(i), lvH3(i + float2(1, 0)), f.x), mix(lvH3(i + float2(0, 1)), lvH3(i + float2(1, 1)), f.x), f.y); }
static float3 lvWaveN(float2 p, constant Live& U) {
    float2 g = float2(0.0); float t = U.misc.y;
    for (int i = 0; i < 10; i++) {
        float fi = float(i), L = 42.0 * pow(0.62, fi), k = 6.2831853 / L, w = sqrt(9.81 * k);
        float ang = 0.45 + sin(fi * 2.399) * 1.1; float2 d = float2(cos(ang), sin(ang));
        float S = 0.11 * (0.7 + 0.3 * sin(fi * 1.7));
        float2 sg = p / (L * 2.3) + float2(fi * 7.31, fi * 3.17) - d * t * (0.5 * w / k) / (L * 2.3);
        float en = 0.15 + 1.5 * smoothstep(0.2, 0.8, lvRip(sg)), wp = lvRip(p / (L * 3.7) + float2(fi * 5.1 + 11.0, fi * 2.3)) - 0.5;
        g += d * (S * en * cos(k * dot(d, p) - w * t + fi * 1.93 + wp * 7.0));
    }
    float2 q = p * 3.1 + float2(t * 0.9, t * 0.55), e = float2(0.05, 0.0);
    float h0 = lvRip(q), hx = lvRip(q + e.xy), hz = lvRip(q + e.yx);
    float2 q2 = p * 7.3 - float2(t * 1.3, -t * 0.4);
    float h1 = lvRip(q2), h1x = lvRip(q2 + e.xy), h1z = lvRip(q2 + e.yx);
    g += float2(hx - h0, hz - h0) * 0.9 + float2(h1x - h1, h1z - h1) * 0.5;
    return normalize(float3(-g.x * U.misc.x, 1.0, -g.y * U.misc.x));
}
static float2 lvMod(float2 x, float y) { return x - y * floor(x / y); }     // GLSL's mod
static float lvTerHash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
static float lvTerNoise(float2 p, float per) { float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    float2 j = lvMod(i + 1.0, per); i = lvMod(i, per);
    return mix(mix(lvTerHash(i), lvTerHash(float2(j.x, i.y)), f.x), mix(lvTerHash(float2(i.x, j.y)), lvTerHash(j), f.x), f.y); }
static float lvMHash(int i, int j, int k) { uint h = uint(i) * 374761393u + uint(j) * 668265263u + uint(k) * 2147483647u;
    h = (h ^ (h >> 13u)) * 1274126177u; return float(h ^ (h >> 16u)) / 4294967296.0; }
static float lvMNoise(float2 w, float cell, int k) {      // hqtrees.js vnoise
    float2 g = w / cell, f = g - floor(g); int2 i = int2(floor(g)); float2 s = f * f * (3.0 - 2.0 * f);
    float a = lvMHash(i.x, i.y, k), b = lvMHash(i.x + 1, i.y, k), c = lvMHash(i.x, i.y + 1, k), d = lvMHash(i.x + 1, i.y + 1, k);
    return a + (b - a) * s.x + (c - a) * s.y + (a - b - c + d) * s.x * s.y; }
static float3 lvTerS(texture2d_array<float> ter, float l, float2 uv, float lod) { return ter.sample(liveTS, uv, uint(l), level(lod)).rgb; }
static float3 lvTerrainCol(float3 p, float3 Ng, float3 vc, float foot, thread float& gWet, constant Live& U, texture2d_array<float> ter) {
    float4 lev = U.lev, tile = U.tile; bool tOn = U.misc.z > 0.5; float terRes = 1024.0;
    float h = p.y, slope = 1.0 - Ng.y; float2 wp = p.xz;
    float n = lvTerNoise(wp / 32.0, 256.0) * 0.6 + lvTerNoise(wp / 8.0, 1024.0) * 0.4;
    float rock = smoothstep(lev.w - 0.06, lev.w + 0.06, slope + (n - 0.5) * 0.12);
    float snow = smoothstep(lev.y - 40.0, lev.y + 40.0, h + (n - 0.5) * 90.0) * (1.0 - smoothstep(0.5, 0.68, slope));
    float paved = clamp(vc.b * 1.6 - 0.25 + (n - 0.5) * 0.3, 0.0, 1.0);
    float shore = (1.0 - smoothstep(1.0, 5.0, h - lev.x + (n - 0.5) * 3.0)) * (1.0 - paved);
    float alpine = smoothstep(lev.z - 60.0, lev.z + 60.0, h + (n - 0.5) * 80.0) * 0.85;
    float dirt = max(shore, alpine);
    float l0 = log2(max(foot * terRes / tile.x, 1.0)), l3 = log2(max(foot * terRes / tile.w, 1.0));
    float3 col = tOn ? lvTerS(ter, 0.0, wp / tile.x, l0) : float3(0.1, 0.16, 0.05);
    float3 dc = tOn ? lvTerS(ter, 3.0, wp / tile.w, l3) : float3(0.22, 0.17, 0.11);
    const float3 LUM = float3(0.3, 0.59, 0.11);
    float3 sandCol = dot(dc, LUM) * float3(2.55, 1.9, 0.95);
    float dry = clamp(vc.r + (n - 0.5) * 0.25 * vc.r, 0.0, 1.0), sand = clamp(vc.g + (n - 0.5) * 0.3 * vc.g, 0.0, 1.0);
    if (dry > 0.01) col = mix(col, dot(col, LUM) * float3(2.5, 1.95, 0.8), dry * 0.9);
    if (sand > 0.01) { col = mix(col, sandCol, sand); dirt *= 1.0 - sand; }
    if (paved > 0.01) col = mix(col, dot(dc, LUM) * float3(1.32, 1.3, 1.26), paved);
    float beach = shore / max(dirt, 0.001);
    if (dirt > 0.01) col = mix(col, mix(dc, sandCol, 0.7 * clamp(beach, 0.0, 1.0)), dirt);
    if (rock > 0.01) {
        float3 w = pow(abs(Ng), float3(4.0)); w /= w.x + w.y + w.z;
        float l1 = log2(max(foot * terRes / tile.y, 1.0));
        float3 rc = tOn ? lvTerS(ter, 1.0, p.zy / tile.y, l1) * w.x + lvTerS(ter, 1.0, p.xz / tile.y, l1) * w.y + lvTerS(ter, 1.0, p.xy / tile.y, l1) * w.z : float3(0.28, 0.26, 0.24);
        col = mix(col, rc, rock);
    }
    float gw = (1.0 - rock) * (1.0 - snow) * (1.0 - sand) * (1.0 - paved) * (1.0 - dirt);
    float2 W = p.xz + U.res.zw;
    {
        float edge = (1.0 - smoothstep(1.5, 6.0, h - lev.x + (lvMNoise(W, 6.0, 21) - 0.5) * 3.0)) * smoothstep(0.8, 2.0, h - lev.x)
                   * (1.0 - rock) * (1.0 - paved) * (1.0 - snow) * smoothstep(0.25, 0.7, lvMNoise(W, 2.5, 22) * 0.5 + lvMNoise(W, 9.0, 23) * 0.5);
        col = mix(col, dot(col, LUM) * float3(2.2, 1.85, 0.9), 0.6 * edge);
    }
    if (gw > 0.01) {
        float nd = lvMNoise(W, 8.0, 11), ny = lvMNoise(W, 12.0, 13), nc = lvMNoise(W, 3.0, 16) * 0.6 + lvMNoise(W, 1.1, 17) * 0.4;
        float3 soil = dot(dc, LUM) * float3(1.45, 1.1, 0.75);
        col = mix(col, dot(col, LUM) * float3(2.3, 1.9, 0.85), 0.5 * smoothstep(0.55, 0.9, ny) * gw);
        col = mix(col, soil, 0.7 * (1.0 - smoothstep(0.12, 0.42, nd)) * gw);
        col *= mix(float3(1.0), float3(0.72, 0.95, 0.62), smoothstep(0.58, 0.8, nc) * gw);
    }
    {
        float dz = h - lev.x, reach = 0.18 + 0.2 * lvMNoise(W, 4.0, 24);
        float wet = (1.0 - smoothstep(reach * 0.5, reach, dz)) * (1.0 - rock) * (1.0 - paved);
        col *= mix(1.0, 0.6, wet);
        gWet = wet * smoothstep(0.0, 0.05, dz);
        float fz = (dz - 0.06) / 0.07, foam = exp(-fz * fz) * smoothstep(0.35, 0.7, lvMNoise(W, 0.9, 25) * 0.6 + lvMNoise(W, 3.0, 26) * 0.4) * (1.0 - rock);
        col = mix(col, float3(0.85, 0.87, 0.86), foam * 0.85);
        gWet *= 1.0 - foam;
    }
    if (snow > 0.01) col = mix(col, tOn ? lvTerS(ter, 2.0, wp / tile.z, log2(max(foot * terRes / tile.z, 1.0))) : float3(0.85), snow);
    return col * (0.82 + 0.36 * lvTerNoise(wp / 256.0, 32.0));
}
static bool lvInB(float2 u) { return u.x > 0.01 && u.y > 0.01 && u.x < 0.99 && u.y < 0.99; }
static float4 lvGround(float2 xz, thread float& tx, LIVE_ARGS) {
    float2 u = (xz - U.tb0.xy) / U.tb0.z + 0.5;
    if (lvInB(u)) { tx = U.tb0.w; return t0.sample(liveHS, u, level(0.0)); }
    u = (xz - U.tb1.xy) / U.tb1.z + 0.5;
    if (lvInB(u)) { tx = U.tb1.w; return t1.sample(liveHS, u, level(0.0)); }
    u = (xz - U.tb2.xy) / U.tb2.z + 0.5;
    if (lvInB(u)) { tx = U.tb2.w; return t2.sample(liveHS, u, level(0.0)); }
    tx = 64.0; return float4(-300.0, 0.0, 0.0, 0.0);
}
static float lvHAt(float2 xz, LIVE_ARGS) { float tx; return lvGround(xz, tx, LIVE_PASS).x; }
static bool lvMarchG(float3 ro, float3 rd, float tmax, int n, thread float& t, LIVE_ARGS) {
    t = 0.0; float tp = 0.0;
    for (int i = 0; i < 400; i++) {
        if (t > tmax) return false;
        float3 p = ro + rd * t;
        if (p.y > U.cam.w && rd.y >= 0.0) return false;
        float d = p.y - lvHAt(p.xz, LIVE_PASS), px = t * U.camU.w;
        // out of steps while skimming the ground (a ray over a hilltop takes small steps all the way): the hill's
        // edge, not the sky (else a thin line of sky round every hill, the land behind never reached)
        if (i >= n) return d < px * 3.0;
        if (d < 0.0) {
            if (i == 0) return false;
            float a = tp, b = t;
            for (int k = 0; k < 7; k++) { float m = 0.5 * (a + b); float3 q = ro + rd * m; if (q.y - lvHAt(q.xz, LIVE_PASS) < 0.0) b = m; else a = m; }
            t = b; return true;
        }
        if (i > 0 && d < px * 0.5) return true;     // within half a pixel of the ground: it is the ground's edge
        tp = t;
        t += max(d * 0.45, 0.03 + t * 0.0015);
    }
    return false;
}
static float3 lvGroundN(float2 xz, float e, LIVE_ARGS) {
    float l = lvHAt(xz - float2(e, 0.0), LIVE_PASS), r = lvHAt(xz + float2(e, 0.0), LIVE_PASS);
    float d = lvHAt(xz - float2(0.0, e), LIVE_PASS), u = lvHAt(xz + float2(0.0, e), LIVE_PASS);
    return normalize(float3(l - r, 2.0 * e, d - u));
}
static float lvHillShadow(float3 p, LIVE_ARGS) {
    float res = 1.0, t = 0.4;
    for (int i = 0; i < 56; i++) {
        float3 q = p + U.sunL.xyz * t;
        if (q.y > U.cam.w) break;
        float d = q.y - lvHAt(q.xz, LIVE_PASS);
        res = min(res, 10.0 * d / t);
        if (res < 0.002) return 0.0;
        t += clamp(d * 0.5, 0.25 + t * 0.03, 250.0);
        if (t > 6000.0) break;
    }
    return smoothstep(0.0, 1.0, res);
}
static float lvGroundAO(float3 p, LIVE_ARGS) {
    float o = 0.0;
    for (int k = 0; k < 3; k++) {
        float r = k == 0 ? 2.5 : k == 1 ? 8.0 : 24.0;
        float a = (lvHAt(p.xz + float2(r, 0.0), LIVE_PASS) + lvHAt(p.xz - float2(r, 0.0), LIVE_PASS)
                 + lvHAt(p.xz + float2(0.0, r), LIVE_PASS) + lvHAt(p.xz - float2(0.0, r), LIVE_PASS)) * 0.25;
        o += max(0.0, a - p.y) / r;
    }
    return clamp(1.0 - o * 0.7, 0.35, 1.0);
}
static float3 lvShadeGround(float3 p, float3 rd, float t, bool full, LIVE_ARGS) {
    float tx; float4 g = lvGround(p.xz, tx, LIVE_PASS);
    float foot = t * U.camU.w;
    float3 n = lvGroundN(p.xz, max(tx, foot), LIVE_PASS);
    float wet = 0.0;
    float3 alb = lvTerrainCol(p, n, g.yzw, foot, wet, U, ter);
    float3 L = U.sunL.xyz;
    float nl = U.sunL.w > 0.5 ? max(dot(n, L), 0.0) : 0.0;
    float sh = 0.0;
    if (nl > 0.0) {
        float2 u = (p.xz - U.sb.xy) / U.sb.z + 0.5;
        bool ok = U.misc.w > 0.5 && lvInB(u);
        float2 sm = ok ? sunT.sample(liveHS, u, level(0.0)).rg : float2(1.0);
        float hs = ok ? sm.y : full ? lvHillShadow(p + n * 0.15, LIVE_PASS) : 1.0;
        sh = ok ? sm.x : hs;
        if (full) sh = hs * shadowAt(p, n, L, 1, SH, sh1, sh2);   // the objects' and trees' shadows: the engine's sun maps
    }
    float3 sun = U.sunC.xyz * nl * sh;
    if (U.sunC.w > 0.5 && p.y < U.scatter.w) sun *= exp(-LV_ABSORB * (U.scatter.w - p.y) / max(L.y, 0.1));
    float3 c = alb * (sun + hqEnv(n, Q.b.y - 3.0, Q, env) * (full ? lvGroundAO(p, LIVE_PASS) : 1.0));
    if (wet > 0.01) {
        float3 r = reflect(rd, n); float f = 0.04 + 0.96 * pow(1.0 - max(dot(-rd, n), 0.0), 5.0);
        c += wet * f * lvSky(normalize(float3(r.x, abs(r.y), r.z)), Q, env) * 0.6;
    }
    return c;
}
static float3 lvHaze(float3 c, float t, constant Live& U) {
    c = mix(c, U.fogCol.xyz, (1.0 - exp(-t * 1.5e-4)) * 0.85);
    if (U.discCol.w > 0.5) { float f = 1.0 - exp(-U.fogCol.w * U.fogCol.w * t * t); c = mix(c, U.fogCol.xyz, clamp(f, 0.0, 1.0)); }
    return c;
}

struct LiveFullOut { float4 pos [[position]]; };
vertex LiveFullOut liveFullVS(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    LiveFullOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
}
// the height fields: each terrain mesh drawn from above, the highest ground kept (depth)
struct LiveHIn { float3 pos [[attribute(0)]]; float4 col [[attribute(3)]]; };
struct LiveHOut { float4 pos [[position]]; float h; float3 c; };
vertex LiveHOut liveHeightVS(LiveHIn v [[stage_in]], constant float4x4& M [[buffer(1)]], constant float4& B [[buffer(2)]]) {
    float4 w = M * float4(v.pos, 1.0);
    LiveHOut o; o.h = w.y; o.c = v.col.rgb * B.w;
    o.pos = float4((w.x - B.x) / B.z, -(w.z - B.y) / B.z, clamp(1.0 - (w.y + 2000.0) / 12000.0, 0.0, 1.0), 1.0);
    return o;
}
fragment float4 liveHeightFS(LiveHOut i [[stage_in]]) { return float4(i.h, i.c); }

#define LIVE_BIND constant Live& U [[buffer(0)]], constant HQ& Q [[buffer(8)]], constant Shadow& SH [[buffer(7)]], \
    texture2d<float> t0 [[texture(0)]], texture2d<float> t1 [[texture(1)]], texture2d<float> t2 [[texture(2)]], \
    texture2d_array<float> ter [[texture(3)]], texture2d<float> sunT [[texture(4)]], \
    depth2d<float> sh1 [[texture(8)]], depth2d<float> sh2 [[texture(9)]], texture2d<float> env [[texture(10)]]
// the sun map: how much sun reaches the ground near the camera (past the hills)
fragment float4 liveSunFS(LiveFullOut i [[stage_in]], LIVE_BIND) {
    float2 xz = U.sb.xy + (i.pos.xy / U.res.xy - 0.5) * U.sb.z;
    float3 p = float3(xz.x, lvHAt(xz, LIVE_PASS) + 0.25, xz.y);
    float hs = U.sunL.w > 0.5 && U.sunL.y > 0.0 ? lvHillShadow(p, LIVE_PASS) : 0.0;
    return float4(hs, hs, 0.0, 1.0);
}
struct LiveMarchOut { float4 c [[color(0)]]; float4 d [[color(1)]]; };
fragment LiveMarchOut liveMarchFS(LiveFullOut i [[stage_in]], LIVE_BIND) {
    float2 ndc = float2(i.pos.x / U.res.x * 2.0 - 1.0, 1.0 - i.pos.y / U.res.y * 2.0);
    float3 rd = normalize(U.camF.xyz + ndc.x * U.camF.w * U.camR.w * U.camR.xyz + ndc.y * U.camF.w * U.camU.xyz);
    float3 ro = U.cam.xyz;
    bool waterOn = U.sunC.w > 0.5; float wy = U.scatter.w;
    float tw = 1e30;
    if (waterOn && ro.y > wy && rd.y < -1e-5) tw = (wy - ro.y) / rd.y;
    float tg; float3 col; float tHit = -1.0;
    if (lvMarchG(ro, rd, min(tw, 30000.0), 300, tg, LIVE_PASS)) {
        float3 p = ro + rd * tg;
        col = lvHaze(lvShadeGround(p, rd, tg, true, LIVE_PASS), tg, U); tHit = tg;
    } else if (tw < 1e29) {                 // the sea
        float3 p = ro + rd * tw;
        float3 Nw = normalize(mix(lvWaveN(p.xz, U), float3(0.0, 1.0, 0.0), smoothstep(150.0, 5000.0, tw)));
        float c = max(dot(-rd, Nw), 0.0), F = 0.02 + 0.98 * pow(1.0 - c, 5.0);
        float3 R = reflect(rd, Nw); R = normalize(float3(R.x, abs(R.y) + 0.002, R.z));
        float tr; float3 refl;
        if (lvMarchG(p + float3(0.0, 0.05, 0.0), R, 6000.0, 90, tr, LIVE_PASS)) refl = lvHaze(lvShadeGround(p + R * tr, R, tw + tr, false, LIVE_PASS), tr, U);
        else refl = lvSky(R, Q, env) + lvDisc(R, U);
        float3 td = refract(rd, Nw, 1.0 / 1.33); float tb = 0.0; float3 below = U.scatter.xyz;
        float dep = wy - lvHAt(p.xz, LIVE_PASS);
        if (dot(td, td) < 0.5) td = float3(0.0, -1.0, 0.0);
        bool hitB = dep > 0.06 && lvMarchG(p - float3(0.0, min(0.02, dep * 0.3), 0.0), td, 300.0, 64, tb, LIVE_PASS);
        if (!hitB && dep < 250.0) tb = max(dep, 0.0) / max(-td.y, 0.2);
        if (hitB || dep < 250.0) {
            float3 q = p + td * tb; q.y = min(q.y, lvHAt(q.xz, LIVE_PASS));
            float3 a = exp(-LV_ABSORB * tb);
            below = lvShadeGround(q, td, tw + tb, false, LIVE_PASS) * a + U.scatter.xyz * (1.0 - a);
        }
        col = mix(below, refl, F);
        float foam = (1.0 - smoothstep(0.04, 0.45, dep)) * smoothstep(0.35, 0.75, lvMNoise(p.xz + U.res.zw + float2(U.misc.y * 0.3, 0.0), 0.8, 27) * 0.6 + lvMNoise(p.xz + U.res.zw, 2.6, 28) * 0.4);
        col = mix(col, (U.sunC.xyz * max(U.sunL.y, 0.0) + hqEnv(float3(0.0, 1.0, 0.0), Q.b.y - 3.0, Q, env)) * 0.8, foam * 0.7);
        col = lvHaze(col, tw, U); tHit = tw;
    } else {
        col = lvSky(rd, Q, env) + lvDisc(rd, U);
    }
    LiveMarchOut o;
    o.c = float4(pow(hqACES(col * Q.a.y), float3(1.0 / 2.2)), 1.0);
    float depth = 1.0;
    if (tHit > 0.0) { float4 cp = U.viewProj * float4(ro + rd * tHit, 1.0); depth = clamp(cp.z / cp.w, 0.0, 0.9999995); }
    o.d = float4(depth, 0.0, 0.0, 1.0);
    return o;
}
// onto the screen, scaled up, with its depth for the engine to draw against
struct LiveShowOut { float4 c [[color(0)]]; float d [[depth(any)]]; };
fragment LiveShowOut liveShowFS(LiveFullOut i [[stage_in]], constant float4& S [[buffer(0)]],
                                texture2d<float> tc [[texture(0)]], texture2d<float> td [[texture(1)]]) {
    float2 uv = i.pos.xy / S.xy;
    LiveShowOut o; o.c = tc.sample(liveHS, uv);
    uint2 q = uint2(min(uv * S.zw, S.zw - 1.0));
    o.d = td.read(q).r;
    return o;
}

// ---- LIVE's bloom (rmlive.js FS_BRIGHT, FS_BLUR, FS_DOWN, FS_GLOW without the lamps' glow picture and depth of
// field): the light above about white, found again from the finished screen by undoing its tone curve, blurred at
// a quarter and a sixteenth of the screen and added back before the tone curve
static float3 lvUnAces(float3 g) {
    float3 y = min(pow(max(g, float3(0.0)), float3(2.2)), float3(0.985));
    float3 a = 2.51 - 2.43 * y, b = 0.03 - 0.59 * y, c = -0.14 * y;
    return (-b + sqrt(b * b - 4.0 * a * c)) / (2.0 * a);
}
fragment float4 liveBrightFS(LiveFullOut i [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> gw [[texture(1)]]) {
    int2 b = int2(i.pos.xy) * 4, mx = int2(int(src.get_width()) - 1, int(src.get_height()) - 1);
    float3 c = float3(0.0);
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
        float3 v = lvUnAces(src.read(uint2(min(b + int2(x, y), mx))).rgb);
        c += v * smoothstep(0.7, 2.0, dot(v, float3(0.2126, 0.7152, 0.0722)));
    }
    return float4(c / 16.0 + gw.read(uint2(i.pos.xy)).rgb, 1.0);   // and the lamps' glow
}
fragment float4 liveDownFS(LiveFullOut i [[stage_in]], constant float2& stp [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    float2 uv = i.pos.xy * stp, st = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = float3(0.0);
    for (int y = -1; y <= 1; y += 2) for (int x = -1; x <= 1; x += 2) c += src.sample(liveHS, uv + float2(x, y) * st).rgb * 0.25;
    return float4(c, 1.0);
}
fragment float4 liveBlurFS(LiveFullOut i [[stage_in]], constant float2& dir [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    float2 uv = i.pos.xy / float2(src.get_width(), src.get_height());
    const float W[5] = { 0.227, 0.194, 0.122, 0.054, 0.016 };
    float3 c = src.sample(liveHS, uv).rgb * W[0];
    for (int k = 1; k < 5; k++) c += (src.sample(liveHS, uv + dir * float(k)).rgb + src.sample(liveHS, uv - dir * float(k)).rgb) * W[k];
    return float4(c, 1.0);
}
fragment float4 liveGlowFS(LiveFullOut i [[stage_in]], constant float2& K [[buffer(0)]], texture2d<float> src [[texture(0)]],
                           texture2d<float> b1 [[texture(1)]], texture2d<float> b2 [[texture(2)]], texture2d<float> dof [[texture(3)]]) {
    float3 g = src.read(uint2(i.pos.xy)).rgb;
    float2 uv = i.pos.xy / float2(src.get_width(), src.get_height());
    if (K.y > 0.5) {                    // out of focus: the blurred picture (the least blur of the four texels around, so a sharp edge stays sharp)
        int2 ds = int2(dof.get_width(), dof.get_height()), q = int2(uv * float2(ds) - 0.5);
        float c = 1e9;
        for (int y = 0; y < 2; y++) for (int x = 0; x < 2; x++) c = min(c, dof.read(uint2(clamp(q + int2(x, y), int2(0), ds - 1))).a);
        float t = smoothstep(0.6, 1.6, c);
        if (t > 0.0) g = mix(g, pow(dof.sample(liveHS, uv).rgb, float3(1.0 / 2.2)), t);
    }
    float3 b = (b1.sample(liveHS, uv).rgb * 0.6 + b2.sample(liveHS, uv).rgb * 0.4) * K.x;
    if (max(b.r, max(b.g, b.b)) < 1e-4) return float4(g, 1.0);
    float3 x = lvUnAces(g);
    float3 lin = pow(max(g, float3(0.0)), float3(2.2)) + hqACES(x + b) - hqACES(x);
    return float4(pow(clamp(lin, 0.0, 1.0), float3(1.0 / 2.2)), 1.0);
}

// ---- the lens flare (phosphor.js FLARE_FS, scene.lensFlare and glintFlare; on with LIVE): core glow, streak, a chain
// of ghosts through the middle, a halo ring and dust on the lens, added. In aspect-corrected NDC, y up.
struct Flare { float4 sun; float4 tint; };   // sun: xy position, z aspect, w fade; tint: rgb, w viewport height
fragment float4 flareFS(LiveFullOut i [[stage_in]], constant Flare& F [[buffer(0)]], constant float2& vp [[buffer(1)]]) {
    float2 uv = float2(i.pos.x / vp.x * 2.0 - 1.0, 1.0 - i.pos.y / vp.y * 2.0);
    uv.x *= F.sun.z;
    float2 sp = F.sun.xy; float3 tint = F.tint.rgb;
    float3 col = float3(0.0);
    float d = length(uv - sp);
    col += tint * 0.55 / (1.0 + d * d * 2500.0);
    col += tint * 0.18 / (1.0 + d * d * 350.0);
    col += tint * 0.10 * exp(-abs(uv.y - sp.y) * 60.0) * exp(-abs(uv.x - sp.x) * 3.5);
    for (int k = 1; k <= 5; k++) {
        float2 gp = sp * (1.0 - float(k) * 0.45);
        float gs = 0.035 + float(k) * 0.022;
        float g = 1.0 - smoothstep(gs * 0.35, gs, length(uv - gp));
        float3 gt = mix(tint, tint.brg, float(k) * 0.17);
        col += gt * g * (0.075 - 0.009 * float(k));
    }
    float ring = abs(length(uv - sp * 0.4) - 0.32);
    col += tint * 0.05 * (1.0 - smoothstep(0.0, 0.05, ring));
    col += tint * 0.06 / (1.0 + d * d * 40.0);
    float2 duv = uv - sp * 0.18;
    for (int l = 0; l < 2; l++) {
        float sc2 = l == 0 ? 46.0 : 93.0;
        float2 cell = floor(duv * sc2 + float(l) * 17.3);
        float h1 = fract(sin(dot(cell, float2(127.1, 311.7))) * 43758.5453);
        float h2 = fract(sin(dot(cell, float2(269.5, 183.3))) * 28001.8384);
        float h3 = fract(sin(dot(cell, float2(419.2, 371.9))) * 17371.3231);
        float2 cuv = fract(duv * sc2 + float(l) * 17.3) - 0.5 - (float2(h1, h2) - 0.5) * 0.7;
        float speck = (1.0 - smoothstep(0.03 + h2 * 0.09, 0.16 + h2 * 0.2, length(cuv))) * step(0.6, h1);
        float3 dcol = mix(tint, float3(0.35 + 0.65 * h2, 0.35 + 0.65 * h3, 0.35 + 0.65 * fract(h1 * 7.13)), 0.6);
        col += dcol * speck * (0.015 + 0.03 * h3) * exp(-d * d * 1.1);
    }
    return float4(col * F.sun.w, 1.0);
}
// the flare's probes: a few pixels where the sun is, depth tested against the frame (counted, never drawn)
vertex LiveFullOut flareProbeVS(uint vid [[vertex_id]], constant float4& P [[buffer(0)]], constant float& A [[buffer(1)]]) {
    const float2 Q[6] = { float2(-1, -1), float2(1, -1), float2(1, 1), float2(-1, -1), float2(1, 1), float2(-1, 1) };
    LiveFullOut o; o.pos = float4(P.xy + Q[vid] * float2(P.w / A, P.w), P.z, 1.0); return o;
}
fragment float4 flareProbeFS(LiveFullOut i [[stage_in]]) { return float4(1.0, 0.0, 1.0, 1.0); }

// ---- LIVE's detailed objects (rmlive.js VS_OBJ, FS_OBJ): hqtrees.js's trees, meadow grass, flowers and the litter
// at the trees' feet, each copy its own matrix and tint (instanced), lit like the marched ground. Leaves let the sun
// through from behind (LEAF), the grass takes the ground's own grass color, bark has a little gloss. The objects'
// shadows are the engine's sun maps (as the ground's), with the hills' shadow marched from the point.
struct LiveInst { float4x4 M; float4 c; };
struct LiveObj { float4 color; float4 flags; float4 mat; };   // color: rgb, w has a map; flags: cut, foliage, ground; mat: specular, shininess, metallic
struct LiveOIn { float3 pos [[attribute(0)]]; float3 nor [[attribute(1)]]; float2 uv [[attribute(2)]]; float4 col [[attribute(3)]]; };
struct LiveOOut { float4 clip [[position]]; float3 P; float3 N; float2 uv; float4 col; float3 ic; };
vertex LiveOOut liveObjVS(LiveOIn v [[stage_in]], constant Live& U [[buffer(0)]], const device LiveInst* I [[buffer(3)]], uint iid [[instance_id]]) {
    float4x4 M = I[iid].M;
    float4 w = M * float4(v.pos, 1.0);
    float3 c0 = M[0].xyz, c1 = M[1].xyz, c2 = M[2].xyz;
    LiveOOut o;
    o.P = w.xyz; o.N = cross(c1, c2) * v.nor.x + cross(c2, c0) * v.nor.y + cross(c0, c1) * v.nor.z;   // transpose(inverse(M)) * n, up to its length
    o.uv = v.uv; o.col = v.col; o.ic = I[iid].c.rgb;
    o.clip = U.viewProj * w;
    return o;
}
fragment float4 liveObjFS(LiveOOut i [[stage_in]], constant LiveObj& O [[buffer(1)]], texture2d<float> tMap [[texture(5)]], LIVE_BIND) {
    const float3 LEAF = float3(1.25, 1.1, 0.4);
    float3 base = i.col.rgb * O.color.rgb * i.ic;
    if (O.color.w > 0.5) {
        float4 tx = tMap.sample(liveTS, i.uv);
        if (O.flags.x > 0.5 && tx.a < 0.5) discard_fragment();
        base = i.col.rgb * mix(O.color.rgb, O.color.rgb * tx.rgb, i.col.a) * i.ic;
    }
    if (O.flags.z > 0.5 && U.misc.z > 0.5) base = lvTerS(ter, 0.0, i.P.xz / 4.0, 6.0) * 1.15 * (i.col.rgb / float3(0.085, 0.125, 0.03)) * i.ic;   // RENDER's grass
    base = min(base, float3(0.95));
    float3 V = normalize(U.cam.xyz - i.P), N = normalize(i.N);
    if (dot(N, V) < 0.0) N = -N;
    float above = i.P.y - lvHAt(i.P.xz, LIVE_PASS);
    float3 L = U.sunL.xyz;
    float sh = 0.0;
    if (U.sunL.w > 0.5) {
        float2 u = (i.P.xz - U.sb.xy) / U.sb.z + 0.5;
        bool ok = U.misc.w > 0.5 && lvInB(u);
        float2 sm = ok ? sunT.sample(liveHS, u, level(0.0)).rg : float2(1.0);
        bool low = ok && above < 4.0;
        float hs = low ? sm.y : lvHillShadow(i.P + N * 0.2, LIVE_PASS);
        float cs = low ? mix(sm.x, sm.y, smoothstep(0.6, 3.0, above)) : hs;
        sh = cs * shadowAt(i.P, N, L, 1, SH, sh1, sh2);
    }
    float nl = dot(N, L);
    float3 direct = U.sunC.xyz * sh * (O.flags.y > 0.5 ? float3(max(nl, 0.0)) + max(-nl, 0.0) * 0.6 * LEAF : float3(max(nl, 0.0)));
    float ao = lvGroundAO(i.P, LIVE_PASS) * mix(0.55, 1.0, smoothstep(0.0, 1.2, above));
    float metal = clamp(O.mat.z, 0.0, 1.0);
    float3 c = base * (1.0 - metal) * (direct + hqEnv(N, Q.b.y - 3.0, Q, env) * ao);
    if (O.mat.x > 0.0 && O.flags.y < 0.5 && O.flags.z < 0.5) {   // gloss: the sky in it, and the sun (not leaves or grass)
        float shin = max(O.mat.y, 1.0), rough = clamp(1.0 - log2(shin) / 9.0, 0.0, 1.0);
        float3 R = reflect(-V, N), tint = mix(float3(1.0), base, metal);
        float f0 = mix(0.04, 1.0, metal), f = f0 + (1.0 - f0) * pow(1.0 - max(dot(N, V), 0.0), 5.0);
        float3 e = hqEnv(normalize(float3(R.x, max(R.y, -0.2), R.z)), rough * (Q.b.y - 1.0), Q, env) * ao;
        float3 Hh = normalize(L + V);
        float3 spec = U.sunC.xyz * sh * pow(max(dot(N, Hh), 0.0), shin) * (shin + 8.0) / 25.0 * max(nl, 0.0);
        c += tint * O.mat.x * (e * f * (1.0 - 0.6 * rough) + spec * f * 4.0);
    }
    c = lvHaze(c, length(i.P - U.cam.xyz), U);
    return float4(pow(hqACES(c * Q.a.y), float3(1.0 / 2.2)), 1.0);
}

// ---- LIVE's glow picture and depth of field (rmlive.js glowPass, FS_GLOWOBJ, FS_FOCUS, FS_COC, FS_DOFBLUR). The scene's
// depth is the frame's own (its first sample): LIVE's marched ground and objects and everything the engine drew.
struct GlowU { float4x4 VP; float4 nf; };          // nf: near, far, the frame's size over the glow picture's (x, y)
struct GlowOut { float4 clip [[position]]; float4 col; };
static float lvLinZ(float z, float2 nf) { return nf.x * nf.y / (nf.y - z * (nf.y - nf.x)); }   // phPerspective's depth, as meters
static float lvSceneD(depth2d_ms<float> D, float2 uv, float2 nf) {
    uint2 sz = uint2(D.get_width(), D.get_height()), q = min(uint2(max(uv, float2(0.0)) * float2(sz)), sz - uint2(1));
    return lvLinZ(D.read(q, 0), nf);
}
vertex GlowOut liveGlowObjVS(LiveOIn v [[stage_in]], constant GlowU& G [[buffer(0)]], const device LiveInst* I [[buffer(3)]], uint iid [[instance_id]]) {
    GlowOut o; o.clip = G.VP * (I[iid].M * float4(v.pos, 1.0)); o.col = float4(I[iid].c.rgb * v.col.rgb, 1.0); return o;
}
fragment float4 liveGlowObjFS(GlowOut i [[stage_in]], constant GlowU& G [[buffer(0)]], depth2d_ms<float> D [[texture(0)]]) {
    uint2 q = min(uint2(i.clip.xy * G.nf.zw), uint2(D.get_width() - 1, D.get_height() - 1));
    float d = lvLinZ(D.read(q, 0), G.nf.xy), me = lvLinZ(i.clip.z, G.nf.xy);
    if (me > d * 1.01 + 0.05) discard_fragment();     // behind something
    return i.col;
}
struct DofU { float4 nf; float4 lens; float4 k; };  // nf: near, far; lens: focal^2 / (N * sensor) in quarter pixels, focal (m), the most blur; k: easing, the taps' spacing (uv)
fragment float4 liveFocusFS(LiveFullOut i [[stage_in]], constant DofU& U [[buffer(0)]], depth2d_ms<float> D [[texture(0)]], texture2d<float> prev [[texture(1)]]) {
    float m = 1e9;                      // the nearest thing at the middle of the view, eased toward
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) m = min(m, lvSceneD(D, float2(0.5) + float2(x, y) * U.k.yz, U.nf.xy));
    float t = log2(max(m, 0.05));
    float4 p = prev.read(uint2(0));
    return float4(p.a > 0.5 ? mix(p.r, t, U.k.x) : t, 0.0, 0.0, 1.0);
}
fragment float4 liveCocFS(LiveFullOut i [[stage_in]], constant DofU& U [[buffer(0)]], texture2d<float> src [[texture(0)]],
                          depth2d_ms<float> D [[texture(1)]], texture2d<float> F [[texture(2)]]) {
    float2 st = 1.0 / float2(src.get_width(), src.get_height()), uv = i.pos.xy * 4.0 * st;
    float3 c = float3(0.0);             // a quarter size: the picture (linear) and each texel's blur, signed (nearer < 0)
    for (int y = 0; y < 2; y++) for (int x = 0; x < 2; x++) c += pow(src.sample(liveHS, (i.pos.xy * 4.0 + float2(x, y) * 2.0 - 1.0) * st).rgb, float3(2.2));
    float d = lvSceneD(D, uv, U.nf.xy), Fd = exp2(F.read(uint2(0)).r);
    float coc = U.lens.x * (d - Fd) / (d * max(Fd - U.lens.y, 1e-3));
    return float4(c * 0.25, clamp(coc, -U.lens.z, U.lens.z));
}
fragment float4 liveDofBlurFS(LiveFullOut i [[stage_in]], constant DofU& U [[buffer(0)]], texture2d<float> src [[texture(0)]]) {
    float2 st = 1.0 / float2(src.get_width(), src.get_height()), uv = i.pos.xy * st;
    float4 c0 = src.read(uint2(i.pos.xy));
    float3 acc = c0.rgb; float w = 1.0;  // a lens's disc: each tap counts where its own blur reaches this far
    for (int k = 1; k < 48; k++) {
        float r = U.lens.z * sqrt((float(k) + 0.5) / 48.0), a = float(k) * 2.39996;
        float4 s = src.sample(liveHS, uv + float2(cos(a), sin(a)) * r * st);
        float ws = clamp(abs(s.a) - r + 1.0, 0.0, 1.0);
        acc += s.rgb * ws; w += ws;
    }
    return float4(acc / w, abs(c0.a));
}
