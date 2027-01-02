// The light of the hour, laid over the finished daylight picture. See Ambience.swift.
// Everything is worked out from the picture and its depth, so no surface of the title has to know the time.
#include "MeadowPost.h"
#include "MeadowNoise.h"

struct Mood {
    float4x4 back, clip;  // picture to world, world to picture
    float4 eye;           // w seconds
    float4 high, low;     // what bright and dark parts are multiplied by; high.w how much colour is left
    float4 sky;           // colour far away and where nothing is drawn; w how much of it
    float4 use;           // glow, shade in corners, strength of the lamps, mirrors on water
    float4 hero;          // x, z, number of lamps, night
};
struct Lamp { float4 at, color; };  // w radius; w how far the light leans to the south

constexpr sampler plain(filter::linear,address::clamp_to_edge);
constexpr sampler exact(filter::nearest,address::clamp_to_edge);

static inline float3 placeOf(float2 uv, float d, constant Mood &m) {
    float4 q=m.back*float4(uv.x*2-1,1-uv.y*2,d,1);
    return q.xyz/q.w;
}
// The side of the surface, from whichever neighbours lie nearer in depth, so that edges stay clean.
static inline float3 sideOf(float2 uv, float d, float3 p, float2 px, depth2d<float> depth, constant Mood &m) {
    float l=depth.sample(exact,uv-float2(px.x,0)), r=depth.sample(exact,uv+float2(px.x,0));
    float u=depth.sample(exact,uv-float2(0,px.y)), b=depth.sample(exact,uv+float2(0,px.y));
    float3 x=abs(l-d)<abs(r-d) ? p-placeOf(uv-float2(px.x,0),l,m) : placeOf(uv+float2(px.x,0),r,m)-p;
    float3 y=abs(u-d)<abs(b-d) ? p-placeOf(uv-float2(0,px.y),u,m) : placeOf(uv+float2(0,px.y),b,m)-p;
    float3 n=cross(y,x);
    return dot(n,n)>1e-12f ? normalize(n) : float3(0,1,0);
}
static inline float ditherOf(float2 at) { return fract(52.9829189f*fract(dot(floor(at),float2(.06711056f,.00583715f)))); }

// Half size. How much of the near surroundings stands in the way of the sky.
fragment float4 moodShade(Screen in [[stage_in]], depth2d<float> depth [[texture(0)]], constant Mood &m [[buffer(0)]]) {
    float d=depth.sample(exact,in.uv);
    if (d>=1.f) return 1.f;
    float2 px=1.f/float2(depth.get_width(),depth.get_height());
    float3 p=placeOf(in.uv,d,m), n=sideOf(in.uv,d,p,px*1.5f,depth,m);
    float range=distance(m.eye.xyz,p), reach=.55f;
    float2 span=reach*float2(length(float3(m.clip[0].x,m.clip[1].x,m.clip[2].x)),length(float3(m.clip[0].y,m.clip[1].y,m.clip[2].y)))*.5f/max(range,1.f);
    float turn=6.2831853f*ditherOf(in.clip.xy), sum=0;
    for (int i=0;i<14;++i) {
        float r=sqrt((i+.5f)/14.f), a=turn+2.3999632f*i;
        float2 uv=in.uv+span*r*float2(cos(a),sin(a));
        float3 v=placeOf(uv,depth.sample(exact,uv),m)-p;
        float s=dot(v,v);
        sum+=max(0.f,dot(v,n)-.02f-.002f*range)/(s+.02f)*saturate(1.6f-s/(reach*reach));
    }
    return float4(saturate(1.f-sum*.055f));
}

static inline float3 tintOf(float3 c, constant Mood &m) {
    float l=dot(c,float3(.25f,.65f,.10f));
    return mix(float3(l),c,m.high.w)*mix(m.low.rgb,m.high.rgb,smoothstep(.02f,.42f,l));
}
fragment float4 moodLight(Screen in [[stage_in]], texture2d<half> image [[texture(0)]], depth2d<float> depth [[texture(1)]],
                          texture2d<half> shade [[texture(2)]], constant Mood &m [[buffer(0)]], constant Lamp *lamps [[buffer(1)]]) {
    half4 raw=image.sample(exact,in.uv,level(0));
    float3 c=float3(raw.rgb);
    float d=depth.sample(exact,in.uv);
    if (d>=1.f) return float4(mix(c*m.high.rgb,m.sky.rgb,m.sky.w),raw.a);
    float2 px=1.f/float2(depth.get_width(),depth.get_height());
    float3 p=placeOf(in.uv,d,m);
    // Water wears half a mark in the last channel, where the title keeps the matte of creatures and of the void. Only ours goes.
    bool ours=m.use.w>0 && raw.a<.6h && p.y<.12f;
    float water=ours ? saturate(2.f*float(raw.a)) : 0.f;
    if (water>0.f) {
        // What stands on the other side, in rippled water. The ray walks through the picture itself.
        float3 V=normalize(p-m.eye.xyz);
        float2 w=p.xz*float2(2.1f,3.3f)+m.eye.w*float2(.25f,.4f);
        float2 chop=float2(softNoise(w)-.5f,softNoise(w*1.7f+9.f)-.5f);
        float3 R=reflect(V,normalize(float3(chop.x*.10f,1.f,chop.y*.22f)));
        float t=.12f, step=.22f; float3 seen=0; float hit=0;
        for (int i=0;i<30;++i) {
            float3 q=p+R*t; float4 s=m.clip*float4(q,1);
            if (s.w<=0) break;
            float2 uv=float2(.5f+.5f*s.x/s.w,.5f-.5f*s.y/s.w);
            if (any(uv<.002f)||any(uv>.998f)) break;
            float there=depth.sample(exact,uv);
            if (there<s.z/s.w) {
                float3 o=placeOf(uv,there,m);
                if (distance(o,q)<step*2.2f+.15f && o.y>p.y+.06f) {
                    float2 rim=smoothstep(0.f,.08f,uv)*smoothstep(1.f,.92f,uv);
                    seen=float3(image.sample(plain,uv,level(0)).rgb); hit=rim.x*rim.y*(1.f-float(i)/30.f); break;
                }
            }
            t+=step; step*=1.09f;
        }
        float face=.16f+.84f*pow(1.f-saturate(-V.y),3.f);
        c=mix(c,seen*float3(.78f,.90f,.96f),hit*water*m.use.w*(.34f+.5f*face));
    }
    float3 day=c;
    if (m.use.y>0) {
        float2 h=1.f/float2(shade.get_width(),shade.get_height());
        float ao=.25f*(float(shade.sample(plain,in.uv+h*float2(.5f,.5f)).r)+float(shade.sample(plain,in.uv+h*float2(-1.5f,.5f)).r)
            +float(shade.sample(plain,in.uv+h*float2(.5f,-1.5f)).r)+float(shade.sample(plain,in.uv+h*float2(-1.5f,-1.5f)).r));
        // Sunlit grass and walls keep their colour: corners darken where the sky is the only light.
        float calm=1.f-.75f*smoothstep(.22f,.55f,dot(c,float3(.25f,.65f,.10f)));
        c*=mix(float3(1),mix(float3(.34f,.36f,.50f),float3(1),ao),m.use.y*calm);
    }
    c=tintOf(c,m);
    int count=int(m.hero.z);
    if (count>0) {
        float3 n=sideOf(in.uv,d,p,px,depth,m), sum=0;
        for (int i=0;i<count;++i) {
            float3 v=lamps[i].at.xyz-p; float s=dot(v,v), r=lamps[i].at.w;
            if (s>=r*r) continue;
            float f=1.f-s/(r*r), facing=.35f+.65f*saturate(dot(n,v*rsqrt(s+.01f))+.15f);
            sum+=lamps[i].color.rgb*(f*f*facing/(.55f+.45f*s));
        }
        c+=(day*1.15f+.012f)*sum*m.use.z;
    }
    float away=distance(p.xz,m.hero.xy);
    c=mix(c,m.sky.rgb,m.sky.w*smoothstep(44.f,86.f,away));
    return float4(c,ours ? 0.f : float(raw.a));
}

// Lit windows: the panes of the houses once more, a hair in front of themselves.
struct Pane { packed_float3 at; packed_float3 color; };
struct PaneOut { float4 clip [[position]]; float3 color; float3 at; };
vertex PaneOut moodPane(uint id [[vertex_id]], const device Pane *panes [[buffer(0)]], constant Mood &m [[buffer(1)]], constant float4 &shift [[buffer(2)]]) {
    float3 p=float3(panes[id].at)+float3(shift.x,0,shift.y);
    return {m.clip*float4(p,1),float3(panes[id].color)*shift.w,p};
}
fragment float4 moodGlow(PaneOut in [[stage_in]], depth2d<float> depth [[texture(0)]], constant Mood &m [[buffer(0)]]) {
    float2 uv=in.clip.xy/float2(depth.get_width(),depth.get_height());
    float3 there=placeOf(uv,depth.sample(exact,uv),m);
    if (distance(there,in.at)>.10f) discard_fragment();
    return float4(in.color*m.use.z,.72f*min(m.use.z,1.f));
}

// Glow: what is brighter than paper, spread wide.
fragment half4 moodBright(Screen in [[stage_in]], texture2d<half> image [[texture(0)]], constant Mood &m [[buffer(0)]]) {
    float2 px=1.f/float2(image.get_width(),image.get_height());
    float3 sum=0; float total=0;
    for (int y=-1;y<2;y+=2) for (int x=-1;x<2;x+=2) {
        float3 c=min(float3(image.sample(plain,in.uv+px*float2(x,y)).rgb),4.f);
        float l=max(c.r,max(c.g,c.b)), cut=mix(.86f,.50f,m.hero.w), w=1.f/(1.f+l);
        sum+=c*(max(l-cut,0.f)/max(l,.001f))*w; total+=w;
    }
    return half4(half3(sum/total),0);
}
fragment half4 moodSpread(Screen in [[stage_in]], texture2d<half> image [[texture(0)]]) {
    float2 px=1.f/float2(image.get_width(),image.get_height());
    half3 c=image.sample(plain,in.uv).rgb*4.h;
    for (int i=0;i<4;++i) { float2 o=float2(i&1 ? 1:-1,i&2 ? 1:-1);
        c+=image.sample(plain,in.uv+px*o).rgb*2.h+image.sample(plain,in.uv+px*o*2.2f).rgb; }
    return half4(c/16.h,0);
}
fragment half4 moodFinish(Screen in [[stage_in]], texture2d<half> image [[texture(0)]], texture2d<half> a [[texture(1)]],
                          texture2d<half> b [[texture(2)]], texture2d<half> c [[texture(3)]], constant Mood &m [[buffer(0)]]) {
    half4 s=image.sample(exact,in.uv);
    float3 x=float3(s.rgb);
    x+=m.use.x*(.50f*float3(a.sample(plain,in.uv).rgb)+.32f*float3(b.sample(plain,in.uv).rgb)+.26f*float3(c.sample(plain,in.uv).rgb));
    x=min(x,.80f)+.20f*(1.f-exp(-max(x-.80f,0.f)/.20f));
    // Dark pictures show the steps of eight bits. Half a step of grain hides them.
    float g=(ditherOf(in.clip.xy)-.5f)/255.f;
    x=max(x+g*2.2f*sqrt(max(x,.0004f)),0.f);
    return half4(half3(x),s.a);
}
