// Painted grass, ground and trees. Palette in GroveLook.h, wind in Wind.h.
// Grass, ground, trees with real volume. One light rule for all of them.
#include "Meadow.h"
using namespace metal;
#include "Wind.h"
#include "GroveLook.h"
using geometry::Vertex;
using geometry::Draw;
using Look = meadow::Frame;
struct Seat { float4 at; float4 rect; float4 more; };   // x z of the map in the world, its dissolve, cut at its northern edge; first corner and size of its field; first leaf corner, leaves, detail, fixed share
constant bool opens [[function_constant(0)]];   // only crowns near the player may open for them
constant bool veiled [[function_constant(2)]];  // a map that comes or goes, or ends inside another
static inline bool veil(float2 pixel, float v) { if (v == 0.f) return false; float grain = fract(52.9829189f*fract(dot(floor(pixel),float2(.06711056f,.00583715f)))); return (grain < abs(v)) == (v > 0.f); }
// While the cartridge picture turns into the scene, everything grows out of its pixels. See TransformStage.h.
#ifdef TRANSFORM
#include "TransformStage.h"
#define GROW(p,q,casting) float3 q = p; if (x.cart.w == 0 && p.y > 0) { q.y *= max(sin(x.view.x),.004f); q.z -= x.cart.z*p.y*cos(x.view.x); if (casting) q.y *= smoothstep(.42f,.62f,x.state.x); }
#define GROWN(p) o.whole = 0; o.cart = transformCart(p,x);
#else
#define TRANSFORM_VARYINGS
#define TRANSFORM_BUFFER
#define TRANSFORM_MESH
#define TRANSFORM_PLATES
#define TRANSFORM_PLACE o.clip = (d.flags.w ? f.sun : f.clip)*float4(p,1);
#define GROW(p,q,casting) float3 q = p;
#define GROWN(p)
#define TRANSFORM_NATURE
#endif
struct Blade { float4 a, b, c; };   // a root.x root.z t side   b height width out phase   c outward.x outward.z shade -
struct Tuft { float4 at, form, tone, more; }; // at x y z height   form radius yaw kind lean   tone, climate, light, seed   slope of the light, foot of a tree, under a crown
struct Leafy { float3 p; float3 n; float ao, tone, t, wind, give; bool core; };   // t: -1 wood, 0 core, up to 1 along a leaf
struct SlimTuft { ushort4 at; uchar4 form, tone, more, hang; };   // see bake: map.swift
struct SlimLeaf { packed_short3 c; packed_char3 o, n; uchar ao, row, thin, tone; };   // row: wood, core, four rows of a leaf; plus eight times its cluster
struct Rooted { float4 at; packed_float4 push[7]; float palette, give, pad[2]; };   // one tree: x y z size, and for each cluster where it went and its size
static inline Tuft grown(SlimTuft s, constant Seat &seat, thread float2 &hang) {
    float4 form = float4(s.form)/255.f, tone = float4(s.tone), more = float4(s.more); Tuft g;
    g.at = float4(float(s.at.x)/256.f+seat.rect.x+seat.at.x,float(s.at.y)/512.f-64.f,float(s.at.z)/256.f+seat.rect.y+seat.at.y,float(s.at.w)/16384.f);
    g.form = float4(form.x*.6f,form.y*6.2832f,form.z,form.w*.6f); g.tone = float4((tone.x-128.f)/127.f,tone.y/255.f,tone.z/255.f,(tone.w-128.f)/127.f);
    g.more = float4((more.xy-128.f)/63.f,more.zw/255.f); hang = (float2(s.hang.xy)-128.f)/42.f; return g;
}
constant float3 leaves[30] = { LOOK_LEAVES };
constant float3 bushes[6] = { LOOK_BUSH };

// All pixels in a lattice cell use the same random numbers. Keep the
// interpolation and the moving coordinates in the shader. Only the hashes
// are shared, evaluated once with the same GPU math as the procedural path.
static inline float4 corners(float2 i) {
  return fract(sin(float4(dot(i, float2(12.7f, 31.1f)),
                          dot(i + float2(1, 0), float2(12.7f, 31.1f)),
                          dot(i + float2(0, 1), float2(12.7f, 31.1f)),
                          dot(i + 1.f, float2(12.7f, 31.1f)))) *
               4375.5f);
}
static inline float3 stroke(float2 k) {
  return fract(
      sin(float3(dot(k, float2(12.7f, 31.1f)), dot(k, float2(26.9f, 18.3f)),
                 dot(k, float2(41.3f, 7.7f)))) *
      4375.5f);
}
// A zero span compiles down to the original shader if allocation fails.
constant uint pigmentSpan [[function_constant(5)]];
static inline float origin(uint side) { return -.25f * float(side); }
// Out-of-range scenery keeps its own colours, never a repeating pattern.
static inline int pigment(float2 cell) {
  // Cell and origin coordinates are integral. Unsigned bounds catch
  // both edges of the cache in a single test.
  uint2 p = uint2(int2(cell - origin(pigmentSpan)));
  if (any(p >= pigmentSpan))
    return -1;
  return int(p.y) * int(pigmentSpan) + int(p.x);
}
static inline float value(float2 p, const device float4 *table = nullptr) {
  float2 i = floor(p), u = p - i;
  u = u * u * (3.f - 2.f * u);
  int index = table ? pigment(i) : -1;
  float4 h = index >= 0 ? table[index] : corners(i);
  return mix(mix(h.x, h.y, u.x), mix(h.z, h.w, u.x), u.y);
}
// Gravel and cobbles vary by cell. Lighting, wear and the exact outline
// vary by pixel. The same values are computed directly beyond the cache.
static inline float3 stones(float2 c, bool gravel) {
  if (gravel)
    return float3(value(c * 5.3f + 1.5f), value(c * 2.9f + 6.5f),
                  value(c * 4.1f + 8.5f));
  return float3(value(c * 7.3f + .5f), value(c * 3.1f + 9.5f),
                value(c * 5.7f + 2.5f));
}
// Keep the camera's patch of each paint pattern. They have different
// pitches and directions, so a single world-space square misses most cells
// on a long route. Offsets are integral lattice coordinates, never UVs.
struct Patch {
  float2 leaf, fleck, gravel, cobble, grass, detail;
};
enum Paint { Leaf, Fleck, Gravel, Cobble, Grass, Detail };
static inline uint start(Paint layer, uint span) {
  return span * span + uint(layer) * (span / 2u) * (span / 2u);
}
static inline int paintCell(float2 p, Paint layer) {
  uint2 extent = layer == Grass ? uint2(pigmentSpan / 4u, pigmentSpan)
                                : uint2(pigmentSpan / 2u);
  uint2 at = uint2(int2(p));
  if (any(at >= extent))
    return -1;
  return int(start(layer, pigmentSpan) + at.y * extent.x + at.x);
}
static inline float detail(float2 p, Paint layer, float2 base,
                           const device float4 *table) {
  float2 i = floor(p), u = p - i;
  u = u * u * (3.f - 2.f * u);
  int index = paintCell(i - base, layer);
  float4 h = index >= 0 ? table[index] : corners(i);
  return mix(mix(h.x, h.y, u.x), mix(h.z, h.w, u.x), u.y);
}
static inline float3 stones(float2 c, bool gravel, const device float4 *table,
                            constant Patch &patch) {
  int index = gravel ? paintCell(c - patch.gravel, Gravel)
                     : paintCell(c - patch.cobble, Cobble);
  return index >= 0 ? table[index].xyz : stones(c, gravel);
}
#ifndef TRANSFORM
kernel void grovePigments(uint2 at [[thread_position_in_grid]],
                          uint2 size [[threads_per_grid]],
                          device float4 *table [[buffer(0)]],
                          constant Patch &patch [[buffer(1)]]) {
  uint span = size.x;
  uint index = at.y * span + at.x;
  table[index] = corners(float2(at) + origin(span));
  uint side = span / 2u;
  if (all(at < side)) {
    uint i = at.y * side + at.x;
    float2 p = float2(at);
    table[start(Leaf, span) + i] = float4(stroke(p + patch.leaf), 0);
    table[start(Fleck, span) + i] = float4(stroke(p + patch.fleck), 0);
    table[start(Gravel, span) + i] = float4(stones(p + patch.gravel, true), 0);
    table[start(Cobble, span) + i] = float4(stones(p + patch.cobble, false), 0);
    table[start(Grass, span) + i] =
        corners(float2(i % (span / 4u), i / (span / 4u)) + patch.grass);
    table[start(Detail, span) + i] = corners(p + patch.detail);
  }
}
#endif
constant float3 key = float3(.8300f,.5124f,.2203f);
static inline float3 ramp(float t, float3 a, float3 b, float3 c, float3 d, float3 e, float3 g) {
    float x = saturate(t)*5.f; float3 o = mix(a,b,saturate(x)); o = mix(o,c,saturate(x-1.f)); o = mix(o,d,saturate(x-2.f));
    o = mix(o,e,saturate(x-3.f)); return mix(o,g,saturate(x-4.f));
}
// 0 deep foot, .2 shade, .4 turning, .6 body, .8 light, 1 crest
static inline float3 grassTone(float t) { return ramp(t,LOOK_GRASS); }
static inline float3 tallTone(float t) { return ramp(t,LOOK_TALL); }
static inline float3 leafTone(float t, int kind) { float x = clamp(t,0.f,.999f)*5.f; int i = int(x); return kind > 4 ? mix(bushes[i],bushes[i+1],x-i) : mix(leaves[kind*6+i],leaves[kind*6+i+1],x-i); }
// a tree's shade on the meadow: deeper and cooler than that of a cloud, deepest at the trunk
static inline float3 shaded(float3 c, float s, float under, float foot) { float k = max(under*(1.f-s)*.85f,foot*mix(1.f,.80f,s)); return c*mix(float3(1),float3(.42f,.56f,.70f),k); }
static inline float3 roadTone(float t) {
    return ramp(t,float3(0.1200f,0.0820f,0.0650f),float3(0.2050f,0.1280f,0.0660f),float3(0.3550f,0.2120f,0.0840f),float3(0.5900f,0.3280f,0.0920f),float3(0.8100f,0.4250f,0.1040f),float3(0.8900f,0.5600f,0.1900f)); }
static inline float sunAt(float3 p, constant float4x4 &sun, depth2d<float> map, float wide, float bias) {
    constexpr sampler cmp(coord::normalized, filter::linear, compare_func::less_equal, address::clamp_to_edge);
    float3 q = (sun*float4(p,1)).xyz; float2 st = q.xy*float2(.5f,-.5f)+.5f; float z = q.z-bias;
    float2 o = float2(.00062f,.00030f)*wide, r = float2(-o.y,o.x);
    return .2f*(map.sample_compare(cmp,st,z)+map.sample_compare(cmp,st+o,z)+map.sample_compare(cmp,st-o,z)
               +map.sample_compare(cmp,st+r,z)+map.sample_compare(cmp,st-r,z));
}
// warm and cool places, several tiles wide
static inline float3 climate(float3 c, float k) { return c*mix(LOOK_COOL,LOOK_WARM,smoothstep(.25f,.75f,k)); }
// broad light of the meadow: one rule for blades and for what shows between them
static inline float broad(float L, float s) { return LOOK_BROAD0+LOOK_BROAD1*L+s*(LOOK_BROAD2+LOOK_BROAD3*L); }
// Flecks of sun that slip through a moving crown.
static inline float flecks(float2 w, float2 lean, float t,
                           const device float4 *table = nullptr) {
  float2 q = w * 3.6f + lean * 2.6f +
             .25f * float2(value(w * .6f + t * .35f, table),
                           value(w * .6f - t * .31f, table));
  return smoothstep(.56f, .80f,
                    .62f * value(q, table) +
                        .38f * value(q * 1.9f + 4.f, table)) *
         smoothstep(.30f, .62f, value(w * .8f + 20.f, table));
}
// ---- ground
struct SoilOut { float4 clip [[position]]; float3 world; float3 n; TRANSFORM_VARYINGS };
struct Spot { float3 world; float road, cover, tall, dry, under; };
vertex SoilOut groveSoilVertex(const device Vertex *v [[buffer(0)]], constant Look &f [[buffer(2)]], constant Draw &d [[buffer(3)]], uint id [[vertex_id]] TRANSFORM_MESH) {
    Vertex a = v[id]; float3 p = geometry::position(a); float3 n = geometry::normal(a);
    if (d.action.z > 0) { float c = cos(d.pose.z), s = sin(d.pose.z); float2x2 r = float2x2(c,-s,s,c); p *= d.motion.y; p.xz = r*p.xz+d.pose.xy; p.y += d.motion.x; n.xz = r*n.xz; }
    SoilOut o; o.world = p; o.n = normalize(n); TRANSFORM_PLACE return o;
}
fragment half4 groveSoil(
    SoilOut in [[stage_in]], constant Look &f [[buffer(2)]],
    constant Seat &seat [[buffer(6)]], depth2d<float> map [[texture(3)]],
    texture2d_array<float> field [[texture(5)]],
    texture2d_array<float> wind [[texture(6)]], constant Air &air [[buffer(7)]],
    const device float4 *clouds [[buffer(8)]],
    constant Patch &patch [[buffer(17)]],
    const device float4 *table [[buffer(16)]] TRANSFORM_PLATES) {
  if (veiled && (veil(in.clip.xy, seat.at.z) ||
                 (seat.at.w > 0.f &&
                  in.world.z < seat.at.y - .5f - 1.5f * fwidth(in.world.z))))
    discard_fragment();
  constexpr sampler smp(filter::linear, address::clamp_to_edge);
  float2 uv = (in.world.xz - seat.at.xy - seat.rect.xy) / seat.rect.zw;
  float4 q4 = field.sample(smp, uv, 0), q5 = field.sample(smp, uv, 1);
  float foot = field.sample(smp, uv, 2).x; // road, under, tall, light climate
  Spot g = {in.world, q4.x * 2.f - 1.f, q5.x, q4.z, q4.w, q4.y};
  float3 n = normalize(in.n);
  float2 w = g.world.xz;
  float fleck = g.under > 0.f ? g.under * flecks(w, windAt(wind, w, air).crown,
                                                 air.sky.x, table)
                              : 0.f;
  float shade = windCloud(w, air, clouds);
  // The dirt edge varies by at most .13, with another .05 of grass
  // fringe. Outside this band every dependent smoothstep has saturated.
  float d = g.road, grass;
  if (d > .24f)
    grass = 1.f;
  else if (d < -.45f)
    grass = 0.f;
  else {
    d = g.road + .16f * (value(w * 2.6f, table) - .5f) +
        .10f *
            (detail(w * float2(9.f, 6.f) + 7.f, Detail, patch.detail, table) -
             .5f);
    grass = smoothstep(-.03f, .05f,
                       d + .10f * (value(w * float2(17.f, 12.f), table) - .5f));
  }
  // The low shadow only reaches soil, banks and the pads under trees.
  // Open meadow uses the separate sample at blade height below.
  float s = 0.f;
  if (grass < 1.f || g.under > 0.f || foot > 0.f || n.y < .80f) {
    float3 lift = g.world + n * .02f;
    s = max((sunAt(lift, f.sun, map, 4.f, .0006f) +
             sunAt(lift + float3(.05f, 0, .04f), f.sun, map, 9.f, .0009f) +
             sunAt(lift - float3(.05f, 0, .04f), f.sun, map, 9.f, .0009f)) /
                3.f,
            LOOK_FLECK * fleck) *
        shade;
  }
  float slope = mix(.97f, saturate(dot(n, key) * 1.9f), .40f);
  // Keep derivatives outside divergent flow. A pure meadow sample needs no
  // gravel, dust or stone shading, and a path needs no extra grass shadow.
  float edge = fwidth(w.x) * 2.6f, fe = fwidth(w.x) * 2.3f;
  float3 green = 0, earth = 0;
  if (grass > 0.f) {
    float s2 = max(sunAt(float3(g.world.x, g.world.y + .55f, g.world.z), f.sun,
                         map, 3.f, .0012f),
                   LOOK_FLECK * fleck) *
               shade,
          L = g.dry;
    float2 crosswind = float2(w.x * .86f - w.y * .51f, w.x * .51f + w.y * .86f);
    float t = broad(L, s2) - .10f - .10f * LOOK_ACCENT +
              .05f * (detail(float2(crosswind.x * 4.f, crosswind.y * 17.f),
                             Grass, patch.grass, table) -
                      .5f);
    green = climate(mix(grassTone(t), tallTone(t), g.tall), g.cover);
  }
  if (grass < 1.f) {
    float worn = smoothstep(
        -.16f, -.62f,
        g.road + .22f * (value(w * float2(.9f, 1.2f) + 3.f, table) -
                         .5f)); // the middle is trodden pale and smooth
    float r = .37f + .47f * s * slope + .07f * worn +
              .09f * (value(w * float2(.8f, 1.3f) + 3.f, table) - .5f) +
              .05f * (value(w * float2(2.6f, 4.1f) + 17.f, table) - .5f) *
                  (1.f - .5f * worn);
    // short sweeps of dust lying across each other, a few with a decided edge
    float2 a1 = float2(w.x * .93f + w.y * .36f, w.y * .93f - w.x * .36f);
    float sweep =
        value(a1 * float2(1.1f, 3.4f) + 31.f, table) +
        .20f *
            (detail(w * float2(8.f, 4.f), Detail, patch.detail, table) - .5f);
    r += .045f * smoothstep(.56f, .66f, sweep) -
         .045f * smoothstep(.36f, .27f, sweep);
    r -= .07f * smoothstep(-.17f, -.02f, d); // a little damp under the turf
    // gravel: many small grains at the sides, next to none in the middle
    float2 gc = floor(w * 7.f), gi = fract(w * 7.f) - .5f;
    float3 gravel = stones(gc, true, table, patch);
    float ga = gravel.x, gb = gravel.y;
    gi -= .3f * float2(ga - .5f, gb - .5f);
    float grain = step(.78f - .16f * (1.f - worn), gravel.z) * step(d, -.05f) *
                  smoothstep(.02f, -.04f,
                             length(gi * float2(1.f, 1.4f)) - .06f - .12f * gb);
    r += grain * (.10f * (gi.x - gi.y) * 6.f * s - .05f * (1.f - ga));
    float2 cell = floor(w * 2.6f), in2 = fract(w * 2.6f) - .5f;
    float3 cobble = stones(cell, false, table, patch);
    float a = cobble.x, e = cobble.y;
    in2 -= .25f * float2(a - .5f, e - .5f);
    float stone = length(in2 * float2(1.f, 1.35f + .5f * e)) - .07f - .12f * a;
    float has = step(.70f, cobble.z) * step(d, -.16f);
    float body = has * smoothstep(edge, -edge, stone),
          under = has * smoothstep(.07f, -.02f,
                                   length((in2 + float2(.05f, .02f)) *
                                          float2(1.f, 1.35f + .5f * e)) -
                                       .07f - .12f * a);
    // worn patches, and flat stones trodden level with the earth, in loose
    // groups down the middle. Quiet: half a tone at most
    float inside = smoothstep(-.10f, -.30f, d),
          patchy = value(w * float2(1.5f, 2.1f) + 53.f, table) +
                   .16f * (detail(w * float2(6.f, 8.f) + 5.f, Detail,
                                  patch.detail, table) -
                           .5f);
    r += inside * (.050f * smoothstep(.55f, .62f, patchy) -
                   .050f * smoothstep(.40f, .34f, patchy));
    float2 fw = w * float2(1.9f, 2.7f);
    fw.x += .5f * fmod(abs(floor(fw.y)), 2.f);
    float2 fc = floor(fw);
    int index = paintCell(fc - patch.fleck, Fleck);
    float3 fh = index >= 0 ? table[index].xyz : stroke(fc);
    float2 fi = fract(fw) - .5f - .20f * (fh.xy - .5f);
    float laid = inside * step(.30f, fh.y) *
                 smoothstep(.44f, .50f,
                            value(w * float2(.55f, .75f) + 71.f, table) +
                                .12f * (fh.z - .5f));
    float level = 0.f;
    if (laid > 0.f) {
      float fr = .20f + .17f * fh.z, turn = 6.28f * fh.x,
            ang = atan2(fi.y, fi.x);
      float slab = length(fi) - fr * (1.f + .13f * sin(3.f * ang + turn) +
                                      .07f * sin(5.f * ang - turn));
      r -= laid * .085f * smoothstep(.055f, .0f, abs(slab - .012f)) *
           saturate(
               .45f +
               1.6f * (fi.x + fi.y)); // the seam, on the side away from the sun
      level = laid * smoothstep(fe, -fe, slab);
      r += level * (.070f + .070f * (fh.x - .5f) + .05f * (fi.x - fi.y) * s);
    }
    earth = mix(roadTone(r - .10f * under) *
                    mix(float3(1), float3(.96f, .99f, 1.10f), level),
                roadTone(r + .05f + .10f * (in2.x - in2.y) * s) *
                    float3(.93f, .97f, 1.06f),
                body);
    earth *= q5.yzw * (255.f / 128.f);
  }
  float3 c = shaded(mix(earth, green, grass), s, g.under, foot);
  // a cut bank: bare soil in the path's colours, cooler and darker towards its
  // foot
  float bare = smoothstep(.80f, .62f, n.y),
        lit = saturate(dot(n, key) * 1.3f) * s;
  if (bare > 0.f) {
    float3 bankTone = roadTone(
        .22f + .42f * lit +
        .10f * (value(float2(w.x * 3.1f + w.y * 2.f, g.world.y * 9.f), table) -
                .5f) +
        .10f * n.y);
    c = mix(c, bankTone, bare);
  }
  float hide = 0;
  for (int i = 0; i < 4; ++i) {
    float2 e = w - f.contacts[i].xy;
    hide = max(hide, f.contacts[i].w * exp(-dot(e, e) * f.contacts[i].z));
  }
  c *= 1.f - .75f * hide * float3(1.f, .93f, .80f);
  TRANSFORM_NATURE
  return half4(half3(c), 0);
}
// ---- grass
struct Out { float4 clip [[position]]; half3 color [[centroid_perspective]]; float veil [[flat]]; TRANSFORM_VARYINGS };
struct Shadow { float4 clip [[position]]; TRANSFORM_VARYINGS };
static inline float3 tuftPoint(Blade b, Tuft g, float2 hang, constant Look &f, constant Air &air, Lean w, thread float3 &dome, thread float &rel) {
    float t = b.a.z, H = g.at.w*b.b.x, R = g.form.x;
    float cy = cos(g.form.y), sy = sin(g.form.y);
    float2 root = float2(b.a.x*cy-b.a.y*sy,b.a.x*sy+b.a.y*cy), out = float2(b.c.x*cy-b.c.y*sy,b.c.x*sy+b.c.y*cy);
    // The whole tuft leans with its place in the gust; each blade a little more or less, tips tremble.
    float reach = smoothstep(.12f,.62f,g.at.w), give = mix(.55f,1.25f,reach), blow = length(w.low), id = b.b.w*37.f+g.tone.w*91.f;
    float2 lean = float2(.80f,-.42f)*g.form.w*.80f+mix(w.low,w.late,reach)*give*(.78f+.44f*fract(id*3.7f));
    lean += (1.f-.85f*air.sky.y)*t*(.05f+.34f*blow)*float2(value(float2(id,air.sky.x*3.1f))-.5f,value(float2(id+40.f,air.sky.x*2.7f))-.5f);
    float2 go = out*b.b.z+lean;
    float bend = t*t;
    float3 p = float3(g.at.x+root.x*R+go.x*H*bend,g.at.y+H*(t-.22f*bend*dot(go,go)),g.at.z+root.y*R+go.y*H*bend);
    // over a lip: out and down
    p.xz += hang*H*(.55f*t+.10f*bend); p.y -= length(hang)*H*(.95f*bend-.10f*t);
    // wade: give way around the feet
    float2 v = p.xz-f.player.xy; float r = length(v), near = 1.f-smoothstep(.16f,.62f,r);
    float up = p.y-g.at.y;
    p.xz += v/max(r,.08f)*near*min(.34f,up*.95f);
    // the trail: grass he walked through stays down for a moment and rises again
    float down = .62f*near;
    if (f.direction.w < 0 && distance(g.at.xz,f.player.xy) < 5.5f) {
        float2 push = 0; float most = 0;
        for (int i = 0; i < 8; ++i) { float4 k = f.tracks[i]; float2 u = g.at.xz+root*R-k.xy; float q = length(u), a = k.z*(1.f-smoothstep(.10f,max(.11f,k.w),q));
            push += u/max(q,.09f)*max(0.f,a-most); most = max(most,a); }
        p.xz += push*min(.32f,up*.95f)*(1.f-near); down = max(down,.68f*most);
    }
    p.y = g.at.y+up*(1.f-down);
    dome = normalize(float3(root.x*1.3f+out.x*.30f,.55f,root.y*1.3f+out.y*.30f)); rel = saturate(t*b.b.x);
    return p;
}
static inline float keep(float q, float detail) { return detail*mix(mix(1.f,.55f,smoothstep(13.f,24.f,q)),.24f,smoothstep(24.f,38.f,q)); }
vertex Out groveTuft(texture2d_array<float> wind [[texture(6)]], constant Air &air [[buffer(7)]], const device float4 *clouds [[buffer(8)]], uint i [[vertex_id]], uint k [[instance_id]], const device Blade *v [[buffer(0)]], const device SlimTuft *tufts [[buffer(1)]],
                      constant Look &f [[buffer(2)]], depth2d<float> map [[texture(3)]], constant Seat &seat [[buffer(6)]] TRANSFORM_BUFFER) {
    Blade b = v[i]; float2 hang; Tuft g = grown(tufts[k],seat,hang); float3 dome; float rel;
    // Far away fewer and wider strokes; each one shrinks before it is left out.
    float low = g.at.w < .105f ? .62f : 1.f, full = keep(distance(f.eye.xyz,g.at.xyz),seat.more.z)*low, stay = full > .995f ? 1.f : saturate((full-b.c.w)*7.f);
    // All seven vertices of a retired stroke have zero width. Cull the
    // degenerate triangles before evaluating the gust, tangent and sun.
    if (stay == 0.f) { Out gone = {}; gone.clip = float4(2,2,2,1); return gone; }
    b.b.x *= mix(.3f,1.f,stay); b.b.y *= stay*pow(full/low,-.5f);
    Lean lean = windAt(wind,g.at.xz,air);
    float3 p = tuftPoint(b,g,hang,f,air,lean,dome,rel);
    Blade c = b; c.a.z = min(1.f,b.a.z+.12f); if (b.a.z > .88f) c.a.z = b.a.z-.12f;
    float3 e; float r2; float3 q = tuftPoint(c,g,hang,f,air,lean,e,r2), along = normalize(b.a.z > .88f ? p-q : q-p);
    float3 side = normalize(cross(along,normalize(f.eye.xyz-p)));
    float T = b.a.z, w = b.b.y*g.form.x*mix(.70f,1.f,smoothstep(0.f,.35f,T))*mix(.36f,1.f,smoothstep(.10f,.42f,g.at.w))*(1.f-smoothstep(.45f,1.f,T));
    float3 at = p+side*b.a.w*w;
    Out o; GROW(at,put,false) o.clip = f.clip*float4(put,1); GROWN(at) o.veil = seat.at.z;
        float A = LOOK_ACCENT, tall = g.form.z;
    float over = sunAt(float3(p.x,g.at.y+g.at.w*1.25f+.16f,p.z),f.sun,map,3.f,.0012f), own = sunAt(p+key*(.05f+.14f*rel),f.sun,map,2.4f,.0012f);
    over = max(over,.8f*(g.more.w > 0.f ? g.more.w*flecks(g.at.xz,lean.crown,air.sky.x) : 0.f));
    float s = over*mix(1.f,own,.55f*A)*windCloud(g.at.xz,air,clouds), L = saturate(g.tone.z+dot(g.more.xy,clamp(p.xz-g.at.xz,-.4f,.4f)));
    float face = smoothstep(-.20f,.85f,dot(dome,key)), up = smoothstep(0.f,.75f,rel), body = smoothstep(.05f,.32f,g.at.w);
    float t = broad(L,s);
    t += A*((.40f*(up-.62f))*mix(.45f,1.f,body)+.26f*(face-.5f)*s+.26f*g.tone.x+.12f*g.tone.w);                      // foot, side, neighbour
    t += A*.42f*s*smoothstep(.60f,1.05f,rel)*smoothstep(.35f,1.f,T)*smoothstep(.30f,.80f,L)*body+b.c.z*(.6f+2.f*A);   // pale tips on the sunlit rises
    t += .06f*(up-.5f); t = mix(t,.46f+.80f*(t-.52f),tall);
    t -= .12f*saturate(lean.trod);
    // Bent over by the gust, the blades show their paler backs: a band of light runs with the front.
    float turned = smoothstep(.26f,.80f,dot(mix(lean.low,lean.late,smoothstep(.12f,.62f,g.at.w)),windWay))*(1.f-saturate(lean.trod*2.f))*mix(.45f,1.f,body);
    t += turned*(LOOK_BAND0+LOOK_BAND1*up*smoothstep(.2f,.9f,T))*(.40f+.60f*s);
    float3 col = climate(mix(grassTone(t),tallTone(t),tall),g.tone.y*(1.f-.7f*tall));
    col = mix(col,float3(dot(col,float3(.25f,.65f,.10f)))*float3(1.05f,1.12f,.46f),LOOK_PALE*turned*up);
    o.color = half3(shaded(col,over,g.more.w,g.more.z)); return o;
}
vertex Shadow groveTuftCast(texture2d_array<float> wind [[texture(6)]], constant Air &air [[buffer(7)]], uint i [[vertex_id]], uint k [[instance_id]], const device Blade *v [[buffer(0)]], const device SlimTuft *tufts [[buffer(1)]], constant Look &f [[buffer(2)]], constant Seat &seat [[buffer(6)]] TRANSFORM_BUFFER) {
    Blade b = v[i]; float2 hang; Tuft g = grown(tufts[k],seat,hang); Lean lean = windAt(wind,g.at.xz,air); float3 dome; float rel; float3 p = tuftPoint(b,g,hang,f,air,lean,dome,rel);
    float w = b.b.y*g.form.x*(1.f-smoothstep(.45f,1.f,b.a.z))*2.6f; p += normalize(cross(key,float3(0,1,0)))*b.a.w*w;
    Shadow o; GROW(p,put,true) o.clip = f.sun*float4(put,1); GROWN(p) return o;
}
fragment half4 grovePlain(Out in [[stage_in]] TRANSFORM_PLATES) { if (veiled && veil(in.clip.xy,in.veil)) discard_fragment(); float3 c = float3(in.color); TRANSFORM_NATURE return half4(half3(c),0); }
// ---- trees and bushes
// Bushes answer soon, crowns late and slowly; masses shift, single leaves flutter.
static inline float3 sway(Leafy l, constant Look &f, texture2d_array<float> wind, constant Air &air) {
    float3 p = l.p; Lean w = windAt(wind,p.xz,air); float2 a = w.low, c = w.crown; float up = smoothstep(.45f,1.7f,p.y), h = smoothstep(.1f,4.2f,p.y), T = air.sky.x;
    bool wood = l.t < -.5f; float still = 1.f-.85f*air.sky.y;
    float2 lean = wood ? c*.46f*h*h : mix(a*.16f*smoothstep(.05f,.8f,p.y),c*.46f*h,up); float g = length(mix(a,c,.5f*up));
    lean *= .70f+.60f*value(p.xz*.75f+p.y*.6f); lean += still*(wood ? .3f : 1.f)*(.015f+.07f*g)*h*(float2(value(p.xz*.5f+T*.45f),value(p.xz*.5f+9.f-T*.41f))-.5f);
    lean *= l.give; float3 q = p+float3(lean.x,-.30f*length(lean)*h,lean.y);
    if (l.t > -.5f && l.wind > .9f) { float id = fract(sin(dot(float3(l.n),float3(127.1f,311.7f,74.7f)))*4375.5f)*97.f;
        q += still*l.t*(.012f+.11f*g*g+.025f*g)*(float3(value(float2(id,T*4.3f)),value(float2(id+31.f,T*4.9f)),value(float2(id+63.f,T*3.9f)))-.5f)*1.6f; }
    return q;
}
static float rimNoise(float2 p) {
    float2 i=floor(p), f=p-i; f=f*f*(3.f-2.f*f);
    float4 h=fract(sin(float4(0,1,57,58)+i.x+57.f*i.y)*43758.55f);
    return mix(mix(h.x,h.y,f.x),mix(h.z,h.w,f.x),f.y);
}
struct Bough { float4 clip [[position]]; float3 rest; float3 n; float ao, kind, thin, sun, tone, own, open; int palette [[flat]]; float veil [[flat]]; TRANSFORM_VARYINGS };
struct Stand { float4 pose; uint4 flags; };
static inline float crownKeep(float q, float detail) { return clamp(detail*mix(mix(mix(1.f,.62f,smoothstep(8.f,15.f,q)),.20f,smoothstep(16.f,27.f,q)),.07f,smoothstep(27.f,42.f,q)),.03f,1.f); }
// Crowns between the camera and a person thin out, leaf by leaf; so do those that hang right before the lens.
static inline float crownOpen(float3 c, constant Look &f) {
    if (f.eye.w >= 1) return 0;
    float open = 1.f-smoothstep(5.f,10.5f,distance(f.eye.xyz,c)), other = saturate(1.5f*f.contacts[3].w)*(1.f-smoothstep(2.4f,3.2f,distance(f.contacts[3].xy,f.player.xy)));
    for (int i = 0; i < 2; ++i) { float2 who = i ? f.contacts[3].xy : f.player.xy; float reach = (f.eye.z-who.y)/(f.eye.y-1.f);
        open = max(open,(i ? other : 1.f)*(1.f-smoothstep(1.05f,2.7f,length(float2(c.x-who.x-(c.y-1.f)*meadow::across(f.eye.xyz,f.player.xy,1.f),c.z-who.y-(c.y-1.f)*reach))))); }
    return open*smoothstep(.3f,.8f,c.y);
}
// Which small clusters go first: leaves and the body behind them share the answer, so nothing floats alone.
static inline float crownLuck(float3 c) { float2 q = float2(c.x,c.z-c.y*.62f)*2.6f; return .16f+.74f*smoothstep(.15f,.85f,value(q)); }
// A corner of one tree: its cluster in its place, and of its leaves as many and as large as the distance asks for.
// The brush: every dab is one slanted leaf and takes one value. It paints the body behind the real leaves.
static inline float2 dab(float2 p, const device float4 *table, float2 base) {
  float2 q = float2(p.x * .80f - p.y * .60f, (p.x * .60f + p.y * .80f) * 1.7f),
         c = floor(q);
  float best = 9.f, next = 9.f, own = 0.f;
  for (int y = -1; y < 2; ++y)
    for (int x = -1; x < 2; ++x) {
      float2 k = c + float2(x, y);
      int index = paintCell(k - base, Leaf);
      float3 h = index >= 0 ? table[index].xyz : stroke(k);
      float2 u = k + .15f + .7f * h.xy - q;
      float d = abs(u.x) * 1.15f + dot(u, u) * .8f;
      if (d < best) {
        next = best;
        best = d;
        own = h.z;
      } else
        next = min(next, d);
    }
  return float2(own, next - best);
}
static inline Rooted rooted(const device Rooted *trees, uint k, constant Seat &seat) { Rooted r = trees[k]; r.at.xz += seat.at.xy; return r; }
static inline Leafy planted(SlimLeaf s, uint id, thread const Rooted &r, constant Seat &seat, constant packed_float4 *hearts, constant Look &f, bool casting, thread float &open) {
    int row = s.row&7, m = min(int(s.row>>3),6); float4 a = float4(r.push[m]); float size = r.at.w; float3 c = float3(short3(s.c))/6000.f, o = float3(char3(s.o))/360.f;
    Leafy l; l.n = float3(char3(s.n))/127.f; l.ao = s.ao/255.f; l.give = r.give; l.core = row == 1; l.tone = (s.tone-128.f)/400.f; l.wind = 1.f+(row ? s.thin/255.f : 0.f); l.t = row == 0 ? -1.f : row < 3 ? 0.f : row == 3 ? .34f : row == 4 ? .72f : 1.f;
    float3 centre = float3(r.at.xyz)+c*size; open = 0;
    if (row == 0) centre += a.xyz*(s.thin/255.f);
    else { float3 heart = float3(r.at.xyz)+float3(float4(hearts[m]).xyz)*size; centre = heart+a.xyz+(centre-heart)*a.w; o *= mix(.7f,1.f,a.w)*step(.01f,a.w); }
    if (row > 1) {
        float rank = (float((id-uint(seat.more.x))/7u)+.5f)/seat.more.y, q = distance(f.eye.xyz,float3(r.at.x,1.f,r.at.z)), full = casting ? seat.more.w : crownKeep(q,seat.more.z);
        float stay = full > .995f ? 1.f : saturate((full-rank)*9.f/max(full,.12f));
        if (opens && !casting) { open = crownOpen(centre,f); stay *= smoothstep(-.02f,.12f,crownLuck(centre)-open); }
        o *= stay*clamp(pow(full,-.5f),1.f,casting ? 3.2f : 3.4f)*.92f;
    }
    l.p = centre+o*size; return l;
}
vertex Bough groveLeaf(texture2d_array<float> wind [[texture(6)]], constant Air &air [[buffer(7)]], const device float4 *clouds [[buffer(8)]], uint id [[vertex_id]], uint k [[instance_id]], const device SlimLeaf *v [[buffer(0)]], const device Rooted *trees [[buffer(1)]], constant packed_float4 *hearts [[buffer(4)]], constant ushort *seen [[buffer(5)]], constant Seat &seat [[buffer(6)]], constant Look &f [[buffer(2)]], depth2d<float> map [[texture(3)]] TRANSFORM_MESH) {
    Rooted r = rooted(trees,seen[k],seat); float open; Leafy l = planted(v[id],id,r,seat,hearts,f,false,open); float3 p = sway(l,f,wind,air), n = normalize(l.n);
    Bough o; { Stand d = { float4(r.at.xz,0,0), uint4(0) }; TRANSFORM_PLACE } o.veil = seat.at.z; o.own = fract(sin(dot(floor(r.at.xz-seat.at.xy+.5f),float2(12.99f,78.23f)))*437.5f); o.rest = l.p; o.n = n; o.ao = l.ao; o.kind = l.core ? -.25f : l.t; o.tone = l.tone; o.thin = l.t < -.5f ? 0.f : saturate(l.wind-1.f);
    o.open = opens ? crownOpen(l.p,f) : 0.f; o.palette = int(r.palette); o.sun = sunAt(p+n*.12f+key*.10f,f.sun,map,4.f,.0014f)*windCloud(p.xz,air,clouds); return o;
}
fragment half4 grovePaint(Bough in [[stage_in]],
                          constant Patch &patch [[buffer(17)]],
                          const device float4 *table [[buffer(16)]],
                          constant Look &f [[buffer(2)]] TRANSFORM_PLATES) {
  if (veiled && veil(in.clip.xy, in.veil))
    discard_fragment();
  if (opens && in.kind > -.5f && in.kind < -.2f &&
      in.open >
          .05f + .20f * crownLuck(in.rest) +
              .10f *
                  (rimNoise((in.rest.xz + in.rest.y * float2(.7f, .4f)) * 7.f) -
                   .5f))
    discard_fragment();
  if (opens && in.kind < -.5f &&
      in.open > .18f + .22f * rimNoise(in.rest.xz * 3.f + in.rest.y) &&
      in.rest.y > 1.35f + .3f * in.own)
    discard_fragment();
  float3 n = normalize(in.n);
  float face = smoothstep(-.10f, 1.06f, dot(n, key)) * 1.12f,
        lit = face * mix(.10f, 1.f, smoothstep(.2f, .8f, in.sun));
  if (in.kind < -.5f) {
    float3 c = mix(LOOK_BARK, saturate(.12f + .85f * lit) * in.ao);
    TRANSFORM_NATURE return half4(half3(c), 0);
  }
  // Few large masses: the light top, the body, a dark lower third that takes no
  // sun from the grass below.
  float A = LOOK_ACCENT, t = .10f + .24f * in.ao * (.60f + .40f * n.y) +
                             .50f * lit * mix(.30f, 1.f, in.ao);
  t += (.40f + .9f * A) * in.tone + A * .13f * (in.kind - .45f) *
                                        mix(.5f, 1.f, in.sun) *
                                        step(.001f, in.kind);
  t += in.thin * (.03f + .10f * in.sun) * in.ao *
       smoothstep(-.5f, .4f, dot(n, key)); // light through the thin edge
  if (in.kind < -.2f) {
    float2 d =
        dab(float2(in.rest.x, in.rest.y * .70f - in.rest.z * .72f) * 6.2f,
            table, patch.leaf);
    t += .26f * (d.x - .42f) * (.45f + .55f * in.ao);
  }
  float3 c = leafTone(min(t + .08f * (in.own - .55f), .96f), in.palette);
  TRANSFORM_NATURE
  return half4(half3(c), 0);
}
vertex Shadow groveLeafCast(texture2d_array<float> wind [[texture(6)]], constant Air &air [[buffer(7)]], uint id [[vertex_id]], uint k [[instance_id]], const device SlimLeaf *v [[buffer(0)]], const device Rooted *trees [[buffer(1)]], constant packed_float4 *hearts [[buffer(4)]], constant ushort *seen [[buffer(5)]], constant Seat &seat [[buffer(6)]], constant Look &f [[buffer(2)]] TRANSFORM_MESH) {
    Rooted r = rooted(trees,seen[k],seat); float open; float3 p = sway(planted(v[id],id,r,seat,hearts,f,true,open),f,wind,air);
#ifdef TRANSFORM
    float3 n = float3(0,1,0);
#endif
    Shadow o; Stand d = { float4(r.at.xz,0,0), uint4(0,0,0,1) }; TRANSFORM_PLACE return o; }

#ifndef TRANSFORM
// ---- what flies: loose leaves, butterflies, a bird (Life.swift)
struct Mote { packed_float3 p; packed_float3 c; };
vertex Out groveMote(uint i [[vertex_id]], const device Mote *v [[buffer(0)]], constant Look &f [[buffer(2)]], constant Air &air [[buffer(7)]], const device float4 *clouds [[buffer(8)]], depth2d<float> map [[texture(3)]]) {
    float3 p = v[i].p; Out o; o.clip = f.clip*float4(p,1); o.veil = 0; o.color = half3(float3(v[i].c)*mix(.45f,1.f,sunAt(p+key*.12f,f.sun,map,2.f,.0014f)*windCloud(p.xz,air,clouds))); return o; }
#endif
