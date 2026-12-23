// 手势演示的着色器。与安卓端 HandRenderer.kt 里的 GLSL 对应，改一边必须同时改另一边。
#include <metal_stdlib>
using namespace metal;

struct Frame { float4x4 view, light; float4 eye, sun; };
struct Out { float4 pos [[position]]; float3 p, n; float4 color; float4 bio; };

// —— 琴键与琴身：每个顶点记着自己属于哪个键，按下时绕后面的支点转。keys[i] = 按下多少、快要按了多少、是不是右手
struct Solid { packed_float3 p; packed_float3 n; packed_float3 c; float key; };
static float3 press(float3 p, float a) {
    float y = p.y + 15, z = p.z + 222; float s = sin(a), c = cos(a);
    return float3(p.x, y * c - z * s - 15, y * s + z * c - 222);
}
vertex Out solidVertex(uint i [[vertex_id]], const device Solid *v [[buffer(0)]], constant Frame &f [[buffer(1)]], constant float4 *keys [[buffer(2)]]) {
    Solid s = v[i]; Out o; float3 p = s.p; float4 key = s.key < 0 ? float4(0) : keys[int(s.key)];
    if (s.key >= 0) p = press(p, 0.0454 * key.x);
    float top = smoothstep(0.5, 1.0, s.n.y), tint = max(key.x * (0.55 + 0.35 * top), key.y * key.y * 0.42 * top);
    float3 hand = key.z > 0.5 ? float3(0.18, 0.44, 0.92) : float3(0.95, 0.52, 0.12);
    o.p = p; o.n = s.n; o.color = float4(mix(float3(s.c), hand, tint), s.key < 0 ? 0 : 1); o.bio = 0;
    o.pos = f.view * float4(p, 1); return o;
}
vertex float4 solidShadow(uint i [[vertex_id]], const device Solid *v [[buffer(0)]], constant Frame &f [[buffer(1)]], constant float4 *keys [[buffer(2)]]) {
    float3 p = v[i].p; if (v[i].key >= 0) p = press(p, 0.0454 * keys[int(v[i].key)].x);
    return f.light * float4(p, 1);
}

// —— 手：每个顶点跟着最多四节骨头走。用对偶四元数混合，手指弯曲处不会塌
struct Skin { packed_float3 p; packed_float3 n; uchar4 joint; packed_float4 weight; uchar4 bio; };
struct BoneQ { float4 r, d; };
static void deform(Skin s, constant BoneQ *b, thread float3 &p, thread float3 &n) {
    float4 w = s.weight, r = 0, d = 0, first = b[s.joint.x].r;
    for (int k = 0; k < 4; k++) { BoneQ q = b[s.joint[k]]; float g = dot(q.r, first) < 0 ? -w[k] : w[k]; r += g * q.r; d += g * q.d; }
    float l = 1 / length(r); r *= l; d *= l;
    float3 a = s.p, m = s.n;
    p = a + 2 * cross(r.xyz, cross(r.xyz, a) + r.w * a) + 2 * (r.w * d.xyz - d.w * r.xyz + cross(r.xyz, d.xyz));
    n = m + 2 * cross(r.xyz, cross(r.xyz, m) + r.w * m);
}
vertex Out skinVertex(uint i [[vertex_id]], const device Skin *v [[buffer(0)]], constant Frame &f [[buffer(1)]], constant BoneQ *b [[buffer(2)]], constant float &side [[buffer(3)]]) {
    Out o; float3 p, n; deform(v[i], b, p, n); p.x *= side; n.x *= side;
    o.p = p; o.n = n; o.color = float4(0, 0, 0, 2); o.bio = float4(v[i].bio) / 255; if (v[i].joint.x == 16 && v[i].bio.w == 255 && v[i].bio.x == 255) o.color.a = 3;
    o.pos = f.view * float4(p, 1); return o;
}
vertex float4 skinShadow(uint i [[vertex_id]], const device Skin *v [[buffer(0)]], constant Frame &f [[buffer(1)]], constant BoneQ *b [[buffer(2)]], constant float &side [[buffer(3)]]) {
    float3 p, n; deform(v[i], b, p, n); p.x *= side; return f.light * float4(p, 1);
}

static float3 lin(float3 c) { return pow(c, 2.2); }
static float shade(float3 p, float3 n, constant Frame &f, depth2d<float> map, sampler s) {
    float4 q = f.light * float4(p + n * 1.2, 1); float2 uv = q.xy * float2(0.5, -0.5) + 0.5; float sum = 0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) sum += map.sample_compare(s, uv + float2(x, y) * 1.3 / 2048, q.z - 0.0012);
    return sum / 25;
}
static float spec(float3 n, float3 l, float3 v, float rough) {
    float3 h = normalize(l + v); float a = rough * rough, nh = saturate(dot(n, h)), d = nh * nh * (a * a - 1) + 1;
    float vh = saturate(dot(v, h)); return a * a / (4 * d * d * max(0.1, vh * vh) * (rough + 0.5));
}
fragment float4 paint(Out o [[stage_in]], bool front [[front_facing]], constant Frame &f [[buffer(1)]], depth2d<float> map [[texture(0)]], sampler s [[sampler(0)]]) {
    float3 n = normalize(o.n), v = normalize(f.eye.xyz - o.p), l = normalize(f.sun.xyz);
    if (dot(n, v) < 0 && o.color.a >= 2) n = normalize(n - 1.02 * dot(n, v) * v);
    float lit = shade(o.p, n, f, map, s), nl = dot(n, l);
    float3 sky = mix(float3(0.26, 0.22, 0.20), float3(0.56, 0.60, 0.66), n.y * 0.5 + 0.5), sun = float3(1.50, 1.42, 1.30), c;
    // 越靠近键面、朝下的地方越暗
    float near = saturate((o.p.y + 2) / 46), ao = mix(0.62, 1.0, mix(near, 1.0, saturate(n.y)));
    if (o.color.a == 2) {
        float nail = smoothstep(0.29, 0.66, o.bio.x), joint = o.bio.z, back = o.bio.w;
        float3 base = mix(float3(0.90, 0.68, 0.58), float3(0.86, 0.64, 0.53), back);
        base = mix(base, float3(0.88, 0.55, 0.47), joint * 0.4); base = mix(base, float3(0.74, 0.60, 0.58), o.bio.y * 0.18); base = mix(base, float3(0.95, 0.76, 0.70), nail);
        // 皮肤透光：明暗交界处偏红、过渡更柔
        float3 wrap = saturate((nl + float3(0.42, 0.20, 0.12)) / (1 + float3(0.42, 0.20, 0.12)));
        // 手挡在手上的影子不是死黑，透出皮肤的红
        float3 soft = mix(float3(0.42, 0.24, 0.19), float3(1), lit);
        c = lin(base) * (sun * wrap * soft * 0.72 + sky * mix(ao, 1.0, 0.3) * 0.78);
        float rim = pow(1 - saturate(dot(n, v)), 4.0);
        c += sun * lit * saturate(nl) * spec(n, l, v, mix(0.52, 0.26, nail)) * 0.045 + rim * 0.05 * sky;
    } else if (o.color.a == 3) {
        c = lin(float3(0.30, 0.38, 0.50)) * (sun * saturate(nl * 0.8 + 0.2) * lit * 0.8 + sky * 0.8);
    } else {
        c = lin(o.color.rgb) * (sun * saturate(nl) * lit * 0.62 + sky * ao * 0.70);
        c += sun * lit * saturate(nl) * spec(n, l, v, 0.33) * (o.color.a == 1 ? 0.045 : 0.02);
    }
    c = c / (1 + c * 0.16);
    return float4(c, 1);
}
