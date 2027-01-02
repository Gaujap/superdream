import Foundation
import MetalKit
import simd

// A separate, transient render pass. The game continues running every frame,
// including the ordinary battery write and the waits for each party cry.
private let inductionMetal = """
#include <metal_stdlib>
using namespace metal;
struct Stage {
    float4 lens;      // NDC center and scale
    float4 cues;      // clock, beam, aperture, team
    float4 sockets;   // count, loaded, fusion, pulse
    float4 light;     // focus.x, confetti, camera height, route scene
};
struct Pose {
    float4 body;      // world base + scale
    float4 motion;    // yaw, kind (0 bind, 1 skin, 2 vertex animation, 3 with a painted sheet), sample, mirror
    float4 detail;    // uv delta, arrival, bind center
};
float glow(float x) { return exp2(-abs(x)); }
float sq(float x) { return x*x; }
float2x2 rotate(float a) { return float2x2(cos(a),sin(a),-sin(a),cos(a)); }
float hash(float n) { return fract(sin(n*291.951f)*2791.295f); }
float line(float x, float w, float aa) { return 1-smoothstep(w,w+aa,abs(x)); }
float peak(float x) { return abs(fract(x)-.5f); }
float jewel(float2 p) { return abs(p.x)*1.6f + abs(p.y); }
float gleam(float2 p) {
    return glow(9*length(p)) + glow(100*p.x)*glow(3*p.y)+glow(3*p.x)*glow(112*p.y);
}
constant float3 gold(1.0,.59,.17);
constant float3 pale(1.0,.91,.58);
constant float3 ice(.15,.89,1.0);
constant float tau=6.283185307f;
struct World { float4 position [[position]]; float2 xy; };
vertex World dome(uint i [[vertex_id]], constant Stage &s [[buffer(0)]]) {
    float2 p=float2(i==1 ? 3 : -1, i==2 ? 3 : -1);
    return {float4(p,.999,1),(p-s.lens.xy)/s.lens.zw};
}

// Spun brass around a light well. The outer arc carries inlaid stars,
// individual minute marks, and a sweeping specular highlight.
float3 wheel(float2 p, float t, float aa) {
    float r=length(p), a=atan2(p.x,p.y)/tau;
    float spokes=peak(36*a-.35*t);
    float stars=peak(12*a-.117*t);
    float3 ink=gold*(.21*glow(23*(r-1.037))+.35*glow(37*(r-.837)));
    float w=.88*line(r-.949,.004,aa) + .52*line(r-.77,.0015,aa);
    w+=line(r-.873,.021,aa)*line(spokes,.098,aa*3);
    w+=line(r-.88,.039,aa)*line(stars,.028,aa);
    w+=line(r-1.02,.002,aa)*smoothstep(.07f,.15f,stars);
    float d=jewel(float2(stars*.38f,r-1.02));
    w+=line(d-.056,.004,aa) + line(d,.025,aa);
    float shine=pow(max(0.f,cos((a+.13*t)*tau*2)),12.f);
    ink+=mix(gold,pale,shine)*w*(.73+shine);
    ink+=pale*gleam(rotate(.57*t)*p-float2(0,.949))*.81;
    return ink;
}

float3 sphere(float2 p, float lift, float aa, float t) {
    float r=length(p);
    float3 n=float3(p,sqrt(saturate(1-dot(p,p))));
    float3 key=float3(-.42,.76,.51);
    float3 lacquer=mix(float3(.98,.96,.81),float3(.99,.016,.023),step(0.f,p.y));
    float d=length(float2(p.x,p.y+.07f));
    float rim=1-n.z, edge=max(line(p.y+.07*n.z,.077,aa),line(d,.323,aa));
    lacquer=mix(lacquer,float3(.011,.018,.033),edge);
    lacquer=mix(lacquer,float3(1,.99,.93),line(d,.221,aa));
    lacquer*=float3(.27,.32,.43)+saturate(dot(n,key))*.91;
    lacquer+=pale*.73*pow(saturate(dot(n,normalize(float3(-.34,.51,.84)))),69.f);
    lacquer+=ice*sq(rim)*.71+pale*(lift+glow(d*7)*(.85+.25*cos(t*6)));
    return lacquer;
}
// The five rides share a moving horizon. Distant ridges, surf, tree
// crowns, cottage lights and the near verge pass at different speeds.
float3 homeward(float2 p, float t, int scene) {
    float x=p.x, y=p.y, aa=max(fwidth(y),.001f);
    bool dusk=scene==2, forest=scene==3 || scene==4, night=scene==5;
    float3 zenith=night ? float3(.013,.023,.093) : dusk ? float3(.23,.15,.43) : float3(.083,.49,.89);
    float3 dawn=night ? float3(.092,.16,.34) : dusk ? float3(1.18,.41,.16) : float3(.97,.9,.62);
    float3 sky=mix(dawn,zenith,smoothstep(-.54f,1.43f,y));
    float sx=x+.82-.017*t;
    float r=length(float2(x-.82,y-(dusk ? -.05:.61)));
    sky+=(night ? ice*.45:pale)*(.29*glow(r*3.1)+.8*line(r,.131,.007));
    if (night) {
        float2 stars=float2(sx*8,y*7);
        float k=hash(dot(floor(stars),float2(17,63)));
        sky+=step(.86f,k)*ice*glow(28*length(fract(stars)-k*.68))*(.64+.23*sin(31*k+t));
    } else {
        for(int i=0;i<2;i++) {
            float u=sx*.45-t*.013+i*.58;
            float d=abs(fract(u)-.5), h=hash(floor(u)+11*i);
            float floorY=.11+.58*h+.015*sin(17*u);
            float crown=.076+.21*h-2*d*d+.03*sin(24*u)+.011*sin(41*u);
            float cloud=(1-smoothstep(crown-.064,crown+.01,y-floorY))*smoothstep(-.032f,.08f,y-floorY);
            sky=mix(sky,mix(dawn,pale,smoothstep(0.f,.24f,y-floorY)),cloud*.61);
        }
    }
    float h=-.22+.105*sin(sx*1.83)+.049*cos(sx*5.14)+.026*sin(sx*12.7);
    float3 c=mix(sky,mix(zenith,dawn,.39),1-smoothstep(h-aa,h+aa,y));
    float3 pine=night ? float3(.019,.051,.087) : dusk ? float3(.136,.088,.12) : float3(.026,.19,.157);
    if (!forest && !night) {
        float chop=.51*sin(73*y+t*1.4)+.28*sin(43*y-1.9*t+4*x)+.21*cos(35*x+105*y);
        float shimmer=glow(abs(x-.82)*4)*smoothstep(.06f,.46f,chop);
        float3 sea=mix(zenith*.51,dawn*.81,smoothstep(-.93f,-.34f,y));
        c=mix(c,sea+pale*(.68*shimmer+.06*chop),1-smoothstep(-.339f,-.325f,y));
    } else {
        for(int layer=0;layer<2;layer++) {
            float u=x-t*(.067+layer*.22);
            float cell=floor(u+.5), k=hash(cell+9*layer);
            float w=abs(fract(u+.5)-.5);
            if (night && layer==1) {
                float span=.805+.38*k;
                float ridge=.28*k-.036, roof=ridge-.72*max(.112,w/span);
                float glowY=y+.46;
                float2 pane=float2(w-.258,glowY);
                float trim=max(abs(pane.x)-.074,abs(glowY)-.119);
                float cross=max(line(pane.x,.006,aa),line(glowY,.008,aa));
                float win=(1-smoothstep(.001f,aa+.001f,trim))*(1-.81*cross);
                float3 lamp=mix(float3(1.2,.46,.087),pale,k);
                float3 wall=float3(.057,.091,.156)*(.83+.085*sin(y*71));
                wall=mix(wall,pine*1.37,line(w,.09,aa)*step(y,-.29f));
                wall+=lamp*(win*.88+.146*glow(9*length(pane)));
                wall+=ice*.12*line(trim-.011,.006,aa);
                float chimney=line(w-.207,.029,aa)*step(y,ridge);
                float gable=1-smoothstep(roof-.02,roof+.01,y);
                float3 slate=mix(float3(.026,.043,.089),float3(.121,.081,.187),k);
                slate+=ice*(.022*sin((y+ridge)*77)+.16*line(y-roof+.011,.013,aa));
                wall=mix(wall,slate,smoothstep(-.058f,.015f,y-ridge+.323));
                float house=max(chimney,gable*line(w,span*.39,aa));
                c=mix(c,wall,house);
                c+=lamp*.09*glow(length(pane)*5);
            } else {
                float crest=.074+.41*sin(u*1.87)+.14*cos(u*4.24)+.042*sin(27*u);
                crest+=.11*cos(u*9.7)+.036*sin(68*u)-.12*layer;
                float mist=smoothstep(-.64f,.58f,y);
                float light=.82+.18*cos(u*12+3*y)+.1*sin(38*u+6*y);
                float3 leaves=pine*(1.32-.58*layer)*(.58+.62*mist)*light;
                leaves+=float3(.32,.47,.11)*glow((y-crest)*6)*(night?.05:.61);
                c=mix(c,leaves,1-smoothstep(crest-aa,crest+aa,y));
            }
        }
    }
    if (forest) {
        float u=x-.59*t, a=fract(u*.43)-.5, k=hash(floor(u*.43));
        float trunk=abs(a-.037*sin(2*y+.11))-.031+.014*y;
        float3 bark=float3(.072,.066,.041)+pale*.087*glow(73*trunk);
        c=mix(c,bark,1-smoothstep(-aa,aa,trunk));
        float roof=.75+.33*sin(3*u+k)+.12*cos(11*u)+.035*sin(56*u);
        c=mix(c,pine*.82+pale*.14*glow((y-roof)*6),smoothstep(roof-aa,roof+aa,y));
        float shaft=sin(7*(u-.55*y))+.42*cos(19*(u-.55*y));
        c+=pale*.158*max(.0f,shaft)*(1-smoothstep(.3f,.8f,y));
    }
    float bank=x-t*.94;
    float verge=-.73+.045*sin(7*bank)+.022*sin(21*bank)+.016*sin(72*bank);
    float3 road=night?float3(.13,.14,.21):dusk?float3(.51,.25,.17):float3(.71,.51,.24);
    float3 grassy=pine*1.32+pale*(night?.06:.27)*glow(11*(y-verge));
    c=mix(c,grassy,1-smoothstep(verge-aa,verge+aa,y));
    float u=x-t*1.5;
    float grit=sin(25*y+sin(u*5))*cos(56*y+u*3);
    c=mix(c,road*(.92+.06*grit),1-smoothstep(-.88f,-.86f,y));
    float edge=-1.21+.042*cos(u*4)+.012*sin(u*23)+.009*sin(u*51);
    float blade=hash(floor(u*21))*(1-2*abs(fract(u*21)-.5));
    edge+=.077*blade;
    float3 brush=pine*.75+ice*.031*glow(9*(y-edge));
    c=mix(c,brush,1-smoothstep(edge-.043,edge+.043,y));
    return mix(float3(.005,.011,.039),c,smoothstep(-1.64f,-1.05f,y));
}

fragment half4 vault(World v [[stage_in]], constant Stage &s [[buffer(0)]]) {
    float2 p=v.xy;
    if(s.light.w>0) return half4(half3(homeward(p,s.cues.x,int(s.light.w))),1);
    float t=s.cues.x, beam=s.cues.y, aperture=s.cues.z, team=s.cues.w;
    float aa=fwidth(p.y)*.95;
    float2 center=float2(s.light.x,.19+.16*team);
    float2 q=p-center;
    float3 color=float3(.006,.009,.05);
    float arch=.025+.115*glow(q.x*.88);
    color+=float3(.13,.72,.95)*arch*glow(q.y*.58);
    // Recessed vertical windows and brass flutes recede into the dome.
    float x=abs(p.x)/max(.5f,1.f+p.y*.038f);
    float cell=abs(fract(x*1.22+.5)-.5);
    float ramp=smoothstep(.28f,2.1f,x);
    color+=ramp*(float3(.015,.067,.112)*glow(cell*9)+
           float3(.01,.029,.056)*line(cell,.312,aa)+gold*.17*line(cell-.311,.003,aa));
    float angle=atan2(q.x,q.y-2.33);
    float ray=sq(saturate(.5+.29*cos(39*angle+.36*t)+.19*sin(146*angle-.52*t)+.16*sin(angle*15)));
    color+=ice*(.09+.17*beam)*ray*smoothstep(-1.f,1.5f,p.y);
    color+=gold*.22*glow(dot(q,q)*1.49);
    color+=wheel(q/max(.24f,aperture),t,aa)*aperture;
    float floorY=-.57;
    float depth=floorY-p.y;
    if (depth>0) {
        float2 tile=float2(p.x/s.light.z,(p.y+.974)*4.8);
        float r=length(tile), a=atan2(tile.x,tile.y);
        float3 stone=float3(.004,.009,.037)+ice*.055*glow(depth*1.5);
        stone+=color*.46*glow(2*depth);
        stone+=ice*.19*glow(3*p.x)*glow(1.1*(p.y+1));
        stone+=gold*(.38*line(r-1.36,.016,aa*4)+.48*line(r-1.29,.003,aa*4));
        stone+=ice*.55*line(r-1.58,.015,aa*4);
        stone+=gold*.5*line(r-1.48,.04,aa*4)*line(peak(a*10.186),.14,aa*4);
        stone+=ice*.14*glow((r-1.52)*16)+gold*.28*glow((r-1.35)*18);
        color=mix(color,stone,smoothstep(0.f,.24f,depth));
    }
    color+=(ice*.32+pale*.47)*glow(q.x*4)*beam;
    color+=pale*line(q.x,.005,aa)*beam*.86;
    int count=int(s.sockets.x);
    if (count<0) {
        float2 uv=(p-float2(0,.175+.073*sin(t*2.4)))/.49;
        float r=length(uv);
        if (r<1+aa) color=mix(color,sphere(rotate(.17*sin(t*1.6))*uv,0,aa*2,t),
                                1-smoothstep(.99f,1.f+aa,r));
        color+=pale*(.31*glow((r-1)*14)+.89*gleam(rotate(-t)*uv-float2(-.51,.86)));
        color+=ice*line(r-1.13,.005,aa*2)*smoothstep(-1.f,1.f,cos(t*2+atan2(uv.y,uv.x)));
    } else if (count>0) {
        float fusion=s.sockets.z;
        float2 xy=p-float2(0,.11);
        for(int i=0;i<count;i++) {
            float a=(float(i)-.5*(count-1))*tau/max(6.f,float(count));
            float2 loc=float2(sin(a),-cos(a))*(.76-.66*fusion);
            float2 u=xy-loc;
            float loaded=step(float(i+1),s.sockets.y);
            float flare=(i+1==int(s.sockets.y))?s.sockets.w:0.f;
            color+=pale*(.6+.33*flare)*line(length(u)-.263,.008,aa);
            color+=mix(ice,pale,loaded)*(.56+.8*flare)*glow(22*(length(u)-.25));
            color+=gold*glow(5*length(u))*loaded;
            if (loaded>0 && length(u)<.221+aa)
                color=mix(color,sphere(u/.221,fusion*1.4,aa/.221,t),line(length(u)-.11,.109,aa));
            color+=pale*gleam(u-float2(-.07,.09))*flare;
        }
        color+=pale*(1.3*glow(length(xy)*4)+.64*gleam(xy*.63))*(.24+fusion*.52);
    }
    color*=1-.6*smoothstep(1.16f,2.25f,abs(p.y));
    return half4(half3(color),1);
}

float4 project(float3 p, constant Stage &s) {
    float w=1-.087*p.z;
    return float4(s.lens.xy*w+s.lens.zw*float2(p.x,p.y-.11*p.z),.5-.133*p.z,w);
}
struct Vertex {
    packed_short3 position;
    packed_short2 uv;
    uchar nx,ny,nz,wind,r,g,b,tree;
    ushort pad;
};
struct Skin { uchar4 joints, weights; };
struct Surface {
    float4 pos [[position]];
    float3 p, n, color;
    float2 uv;
};
vertex Surface winner(uint i [[vertex_id]], device const Vertex *mesh [[buffer(0)]],
                      constant Stage &s [[buffer(1)]], constant Pose &pose [[buffer(2)]],
                      device const Skin *bones [[buffer(3)]], constant float4x4 *rig [[buffer(4)]],
                      device const Vertex *next [[buffer(5)]]) {
    Vertex v=mesh[i];
    float3 p=float3(short3(v.position)),n=float3(v.nx,v.ny,v.nz)-128;
    if (pose.motion.y==1) {
        Skin b=bones[i];
        float4 w=float4(b.weights);
        w/=max(1.f,dot(w,float4(1)));
        float4x4 m=rig[b.joints.x]*w.x+rig[b.joints.y]*w.y+rig[b.joints.z]*w.z+rig[b.joints.w]*w.w;
        p=(m*float4(p/768,1)).xyz;
        n=(m*float4(n,0)).xyz;
    } else {
        if (pose.motion.y>=2) {
            Vertex a=next[i];
            p=mix(p,float3(short3(a.position)),pose.motion.z);
            n=mix(n,float3(a.nx,a.ny,a.nz)-128,pose.motion.z);
        }
        p/=768;
    }
    p.z-=pose.detail.w;
    p.xz=rotate(-pose.motion.x)*p.xz;
    n.xz=rotate(-pose.motion.x)*n.xz;
    p=p*pose.body.w+pose.body.xyz;
    if (pose.motion.w>0) p.y=-1.96-p.y;
    float3 pigment=float3(v.r,v.g,v.b)/160;
    return {project(p,s),p,normalize(n+float3(0,.001,0)),pigment*pigment,
            float2(short2(v.uv))/1024+pose.detail.xy};
}
fragment half4 enamel(Surface v [[stage_in]], constant Pose &pose [[buffer(2)]],
                       texture2d<half> atlas [[texture(0)]]) {
    constexpr sampler paint(filter::linear,mip_filter::linear,address::repeat);
    half4 texel=pose.motion.y==2 ? half4(1) : atlas.sample(paint,v.uv);
    texel.rgb*=half3(v.color);
    if(texel.a<.42h) discard_fragment();
    float3 n=normalize(v.n);
    float3 eye=normalize(float3(0,1.26,11.49)-v.p);
    float3 key=normalize(float3(-.58,.73,.78));
    float lit=smoothstep(-.18f,.39f,dot(key,n));
    float3 light=mix(float3(.41,.49,.68),float3(1.13,1.06,.95),lit);
    float rim=pow(1-saturate(dot(n,eye)),3.2f);
    float3 col=float3(texel.rgb)*light;
    col+=mix(ice,pale,saturate(.37+n.y-n.x))*.73*rim;
    col+=pale*.095*pow(saturate(dot(normalize(key+eye),n)),22.f);
    if(pose.detail.z<0) {
        half opacity=half(1+pose.detail.z);
        return half4(half3(col)*opacity,opacity);
    }
    col=mix(col,pale*1.38,pose.detail.z);
    if(pose.motion.w>0) {
        float alpha=.28*glow(6*(v.p.y+.98));
        return half4(half3(col)*half(alpha),half(alpha));
    }
    return half4(half3(col),1);
}
float2 corner(uint i) { return float2(i&1,(i>>1)&1)*2-1; }
vertex World footprint(uint i [[vertex_id]], constant Stage &s [[buffer(1)]],
                       constant Pose &pose [[buffer(2)]]) {
    float2 uv=corner(i);
    float3 p=float3(pose.body.x,-.98,pose.body.z);
    p.xz+=uv*pose.detail.xy;
    return {project(p,s),uv};
}
fragment half4 shadow(World w [[stage_in]]) {
    float d=dot(w.xy,w.xy);
    return half4(.002h,.003h,.008h,half(.84*glow(d*5)));
}
struct Spark { float4 pos [[position]]; float2 uv; float4 tint; };
vertex Spark foil(uint i [[vertex_id]], uint id [[instance_id]], constant Stage &s [[buffer(0)]]) {
    float a=hash(id+1.77), b=hash(id+.21), c=hash(id+7.1);
    float t=s.cues.x;
    float2 p=corner(i);
    bool paper=id>=96;
    float speed=.036+.125*b;
    float spin=4*t+61*b;
    float fall=fract(c-speed*t);
    float x=(a-.5)*6.18;
    float2 uv=paper?float2(.051*cos(spin),.018):float2(.049);
    float2 origin=float2(x+.18*sin(9*b+2*fall*tau), (paper ? fall-.5:.5-fall)*4);
    origin+=(paper?rotate(spin*.41):rotate(0))*p*uv;
    float3 hue=b<.43 ? pale : (b<.72 ? gold : ice);
    float power=paper?s.light.y:.37+.24*sin(spin);
    power*=1-smoothstep(1.12f,1.95f,abs(origin.y));
    return {float4(s.lens.xy+origin*s.lens.zw,.01,1),p,float4(hue,power)};
}
fragment half4 glint(Spark s [[stage_in]]) {
    float density=s.tint.w*(s.tint.w>.69?1.f:gleam(s.uv));
    return half4(half3(s.tint.rgb*density),0);
}
"""

private enum HallError: Error { case pack, metal }
private typealias HallVector = SIMD4<Float>
private struct HallUniforms {
  var lens, cues, sockets, light: HallVector
}
private struct HallPose {
  var body, motion, detail: HallVector
}

private func ease(_ a: Float, _ b: Float, _ x: Float) -> Float {
  let t = min(1, max(0, (x - a)/(b - a)))
  return t*t*(3 - 2*t)
}

private struct HallHuman {
  private struct Pack: Decodable {
    struct Mesh: Decodable { let poses, vertex, stride, start, count: Int; let tex: Int? }
    let bytes: Int
    let chunks: [Mesh]
  }
  struct Part {
    let vertex, stride, offset, count: Int
    let texture: MTLTexture?
  }
  let buffer: MTLBuffer
  let parts: [Part]
  let cycling: Bool

  init(_ device: MTLDevice, directory: URL, ride: Bool = false) throws {
    let pack = try JSONDecoder().decode(Pack.self, from: Data(
      contentsOf: directory.appendingPathComponent("scene.json")))
    let data = try Packs.data(directory.appendingPathComponent("scene.bin"))
    guard pack.bytes == data.count, let poses = pack.chunks.first?.poses,
          poses == 13 || (ride && poses == 19), pack.chunks.count <= 32 else { throw HallError.pack }
    cycling = poses == 19
    // Public trainers and bicycles may have separate body, detail and wheel
    // chunks. Each has a local index range and the same animation clock.
    var sheets = [Int: MTLTexture]()
    parts = try pack.chunks.map { m in
      guard m.poses == poses, m.vertex >= 0, m.vertex % 4 == 0, m.vertex < data.count,
        m.stride > 0, m.stride <= (data.count-m.vertex)/poses, m.stride%20 == 0,
        m.start >= m.vertex + m.stride*poses, m.start%4 == 0, m.start <= data.count,
        m.count > 0, m.count <= (data.count - m.start)/4, m.count%3 == 0
      else { throw HallError.pack }
      try data.withUnsafeBytes { bytes in
        for i in 0..<m.count where bytes.loadUnaligned(
          fromByteOffset: m.start + 4*i, as: UInt32.self) >= m.stride/20 {
          throw HallError.pack
        }
      }
      let tex = m.tex ?? 0
      guard tex >= 0 else { throw HallError.pack }
      if tex > 0 && sheets[tex] == nil {
        let sheet = directory.appendingPathComponent("t\(tex).png")
        sheets[tex] = try MTKTextureLoader(device: device).newTexture(URL: sheet, options: [
          .SRGB: true, .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
      }
      return Part(vertex: m.vertex, stride: m.stride, offset: m.start, count: m.count, texture: sheets[tex])
    }
    buffer = try data.withUnsafeBytes { bytes in
      guard let p = bytes.baseAddress, let b = device.makeBuffer(
        bytes: p, length: data.count, options: .storageModeShared)
      else { throw HallError.metal }
      return b
    }
  }
}

struct HallCast {
  fileprivate struct Actor {
    let pack: SpeciesAppearance
    let mesh: EvolutionMesh
  }
  fileprivate let actors: [Actor]
  fileprivate let humans: [HallHuman]
  fileprivate let catalog: SpeciesAppearance.Catalog

  init(_ device: MTLDevice, root: URL, page: HallPage) throws {
    guard let catalog = SpeciesAppearance.Catalog(directory: RealPokemon.dex(root)),
      !page.team.isEmpty else { throw HallError.pack }
    self.catalog = catalog
    var loaded = [URL: Actor]()
    actors = try page.team.map { card in
      let rare = SpeciesAppearance.isShiny(personality: card.personality, trainerID: card.trainer)
      guard let pack = catalog.lookup(card.species, personality: card.personality, shiny: rare)
      else { throw HallError.pack }
      if let cached = loaded[pack.directory] { return cached }
      let mesh = try EvolutionMesh(device, root: root, species: Int(card.species), shiny: rare,
                                   directory: pack.directory, actor: pack.pack.actor)
      let actor = Actor(pack: pack, mesh: mesh)
      loaded[pack.directory] = actor
      return actor
    }
    humans = [try HallHuman(device, directory: RealPeople.home(root).appendingPathComponent(
      page.labels.female ? "humans/89" : "humans/0"))]
  }

  // Construct on the session's serial load queue. Keep the existing
  // riders and common meshes while prefetching the next few portraits.
  init(_ device: MTLDevice, root: URL, female: Bool, needed: [Int32], previous: HallCast?) throws {
    guard let catalog = previous?.catalog ?? SpeciesAppearance.Catalog(directory: RealPokemon.dex(root))
    else { throw HallError.pack }
    self.catalog = catalog
    if let previous, previous.humans.count == 2 {
      humans = previous.humans
    } else {
      humans = try (female ? [90,1] : [1,90]).map { id in
        try HallHuman(device, directory: RealPeople.home(root).appendingPathComponent("humans/\(id)"), ride: true)
      }
    }
    actors = try Set(needed).sorted().map { id in
      if let cached = previous?.actors.first(where: { $0.mesh.species == id }) { return cached }
      guard let pack = catalog.lookup(id, personality: 0) else { throw HallError.pack }
      let directory = pack.pack.joints == 0 && id == 277 ? nil : pack.directory
      return Actor(pack: pack, mesh: try EvolutionMesh(device, root: root, species: Int(id),
        shiny: false, directory: directory, actor: pack.pack.actor))
    }
  }
}

// Per-joint victory idles in bind space. Salute on the actual cry, ease
// into a group portrait, and keep offset wing, tail and ear follow-through.
private func hallRig(_ mesh: EvolutionMesh, time t: Float, salute: Float) -> [simd_float4x4] {
  if let real = RealPokemon.saluting(mesh, t, salute) { return real }
  var result = [simd_float4x4]()
  for (i, joint) in mesh.joints.enumerated() {
    let side: Float = joint.name.hasPrefix("L") ? 1 : -1
    let breath = sin(t * 2.9)
    var angle = SIMD3<Float>.zero
    switch joint.name {
    case "Spine1", "Spine":
      angle.x = 0.037*breath - 0.11*salute
    case "Head":
      angle.x = 0.04*sin(2.9*t - 0.8) - 0.14*salute
      angle.y = 0.17*sin(1.62*t + 0.32)
      angle.z = 0.079*sin(t*1.77)
    case "Jaw", "Mandible":
      angle.x = 0.23*salute
    case "LArm", "RArm", "L_UpperArm_010", "R_UpperArm_019":
      if mesh.species == 277 || mesh.species == 278 {
        angle.z = side * (-1.22 + 0.08*breath + (side > 0 ? 2.2*salute : 0))
        angle.y = -side*0.12
      } else if mesh.species == 279 {
        angle.z = side * (-1.14 + 0.07*breath) + (side > 0 ? 1.85*salute : 0)
        angle.y = -side*0.09
      } else if mesh.species == 184 {
        angle.z = side * (-0.57 + 0.18*breath + 1.38*salute)
      } else {
        angle.z = side*0.053*breath
      }
    case "LElbow", "RElbow":
      if mesh.species == 277 { angle.y = -side*(0.56+0.13*breath) }
    case "LForeArm", "RForeArm":
      if mesh.species == 279 { angle.y = -side*(0.66 + 0.24*salute) }
    case "LShoulder", "RShoulder":
      if mesh.species == 309 { angle.z = side*(0.58*sin(7.37*t) + 0.22*salute) }
    case "LWrist", "RWrist":
      if mesh.species == 309 { angle.z = side*(0.46*sin(7.37*t - 1.36) - 0.13) }
    case "LHand", "RHand":
      if mesh.species == 309 { angle.z = side*0.21*sin(7.37*t - 2.05) }
    case "Castform":
      angle.z = 0.14*sin(3.51*t)
    case "Cloud", "Curl1", "Curl2", "Curl3":
      angle.x = 0.11*sin(t*3.6 - Float(i)*0.55)
    case "LEar1", "REar1", "LEar2", "REar2":
      angle.z = side*(-0.08 + 0.16*sin(t*4.5 - Float(i)*0.34) + 0.1*salute)
      angle.x = 0.16*breath
    case "Tail1", "Tail2", "Tail3", "Tail4", "Tail5":
      angle.y = 0.13*sin(t*2.58 - Float(i)*0.52)
    default: break
    }
    let x = simd_quatf(angle: angle.x, axis: SIMD3(1,0,0))
    let y = simd_quatf(angle: angle.y, axis: SIMD3(0,1,0))
    let z = simd_quatf(angle: angle.z, axis: SIMD3(0,0,1))
    var local = simd_float4x4(z*y*x)
    local.columns.3 = SIMD4(joint.pivot - (local * SIMD4(joint.pivot, 0)).xyzHall, 1)
    result.append(joint.parent < 0 ? local : result[joint.parent] * local)
  }
  return result.isEmpty ? [matrix_identity_float4x4] : mesh.oneFace(result)
}

private extension SIMD4 where Scalar == Float {
  var xyzHall: SIMD3<Float> { SIMD3(x,y,z) }
}

private struct HallActor {
  let member: Int?
  var pose: HallPose
  let contact: Float
  let palette: [simd_float4x4]
  var step = 0, next = 0, human = 0
  var expression = SpeciesAppearance.Tiles.Expression.rest
}

private struct HallShot {
  var uniforms: HallUniforms
  var actors = [HallActor]()
  var credits = false

  init?(_ frame: CreditFrame, _ layout: HallLayout, _ cast: HallCast, reduced: Bool) {
    let box = layout.bounds, view = layout.journey, s = frame.signal
    let units = min(view.height/2.7, view.width/4.95)
    let lens = HallVector(Float(2*view.midX/box.width-1), Float(1-2*view.midY/box.height),
                          Float(2*units/box.width), Float(2*units/box.height))
    let time = reduced ? Float(0) : Float(s.frame % 360000) / 60
    let road = s.cycling ? Float(s.scene+1) : 0
    credits = true
    uniforms = HallUniforms(lens: lens, cues: HallVector(time,0,1,1),
                            sockets: .zero, light: HallVector(0,0,1,road))
    if s.cycling {
      guard cast.humans.count == 2 else { return nil }
      for (i, position) in [s.player, s.rival].enumerated() {
        guard position > -32 && position < 272 else { continue }
        let rider = cast.humans[i].cycling
        let x = Float(position-120) * Float(view.width/units) / 227
        let z: Float = i == 0 ? 0.29 : -0.29
        let rate: Float = rider ? 1.28 : 1.55
        let clock = time*rate + Float(i)*0.42
        let stride = (clock-floor(clock))*12
        let start = rider ? 6 : 1
        let body = HallVector(x, -0.98, z, 1.01)
        let pose = HallPose(body: body, motion: HallVector(-1.31,2,stride-floor(stride),0),
                            detail: .zero)
        var lead = HallActor(member: nil, pose: pose, contact: 0.86, palette: [matrix_identity_float4x4])
        lead.human = i
        lead.step = start + Int(stride)
        lead.next = start + (Int(stride)+1)%12
        actors.append(lead)
      }
    } else {
      for card in frame.portraits {
        let id = frame.roll[Int(card.slide)]
        guard let index = cast.actors.firstIndex(where: { $0.mesh.species == id }) else { return nil }
        let mesh = cast.actors[index].mesh
        let x = Float(card.x-120)/50
        let grow = reduced ? Float(1) : ease(0,256,Float(card.scale))
        let t = time + Float(card.slide)
        let scale = min(1.89/mesh.extent.y, 0.67/max(mesh.extent.x,mesh.extent.z*0.6,0.01))
        let z: Float = 0.16-abs(x)*0.14
        let yaw = -0.27*x + 0.16*sin(1.61*t)
        let body = HallVector(x, -0.98, z, max(0.015,scale*grow))
        let pose = HallPose(body: body, motion: HallVector(yaw,1,0,0),
                            detail: HallVector(0,0,Float(card.opacity)/16-1,0))
        let cheer: Float = reduced ? 0 : 0.84*sin(grow*2.13)+0.12*sin(6.3*t)
        var actor = HallActor(member: index, pose: pose, contact: 0.71*grow*Float(card.opacity)/16,
                              palette: hallRig(mesh,time:t,salute:cheer))
        actor.expression = .happy
        actors.append(actor)
      }
    }
  }

  init(_ page: HallPage, _ layout: HallLayout, _ cast: HallCast?, reduced: Bool) {
    let box = layout.bounds, view = layout.stage
    let phase = page.phase, n = Int(page.signal.count)
    let age = Float(page.phaseAge)
    let t: Float = reduced ? 0 : Float(page.age % 360000) / 60
    let group = phase >= HallTeam
    let turn = phase == HallTrainer ? ease(0, 32, age) : phase > HallTrainer ? Float(1) : 0
    let zoom = phase == HallTeam ? ease(0, 38, age) : group ? Float(1) : 0
    let single = min(view.height/2.64, view.width/3.06)
    let flight = n >= 3 ? cast?.actors.firstIndex { $0.mesh.species == 309 } : nil
    let places = n - (flight == nil ? 0 : 1)
    let wide = min(view.height/2.72, view.width/CGFloat(max(3.2, Float(places)*1.18)))
    let units = single + (wide-single)*CGFloat(zoom*(1-turn))
    let lens = HallVector(Float(2*view.midX/box.width-1), Float(1-2*view.midY/box.height),
                          Float(2*units/box.width), Float(2*units/box.height))
    let trainerX = min(1.09, Float(layout.card.width / units)*0.52)
    let fusion = phase == HallGather ? ease(45,260,age) : 0
    let arrival = phase == HallSummon ? ease(1,45,age) : Float(1)
    let beam = phase == HallSummon ? 1-arrival : phase == HallSaving ? ease(230,330,age) : fusion
    let aperture = (1 + 0.28*zoom - 0.37*turn) * (0.96 + 0.04*arrival)
    let socketCount = phase <= HallGather ? Float(n) : phase == HallSaving ? -1 : 0
    let pulse = age - 25*Float(max(0, page.signal.loaded-1))
    let sockets = HallVector(socketCount,Float(page.signal.loaded),fusion,1-ease(1,22,pulse))
    // Let the last member clear center before the portrait fills in.
    // Keep the pullback and the final marks on the original team clock.
    let delayed = phase == HallTeam && n > 1 && !reduced
    let ensemble = delayed ? ease(18,38,age) : zoom
    let showTeam = group && (!delayed || ensemble > 0)
    let paperStart: Float = delayed ? 38 : 10
    let paper = reduced ? 0 : (phase == HallTeam ? ease(paperStart,paperStart+45,age) : group ? Float(1) : 0)
    let stretch = 1 + max(0, Float(places)*0.36-1)*zoom*(1-turn)
    uniforms = HallUniforms(lens: lens, cues: HallVector(t,beam,aperture,zoom),
                            sockets: sockets, light: HallVector(trainerX*turn,paper,stretch,0))
    guard let cast, phase >= HallSummon else { return }
    let slot = Int(page.signal.index)
    if turn < 1 {
      for (index, actor) in cast.actors.enumerated() where showTeam || index == slot {
        let mesh = actor.mesh, size = mesh.extent
        let wing = mesh.species == 309
        let floating = mesh.species == 385
        let localTime = t + Float(index)*1.31
        let salute = phase == HallMember && !reduced ? ease(0,18,age)*(1-ease(55,98,age)) : 0
        let bodyWidth = size.x * (mesh.species == 279 ? 0.65 : 1)
        let scale = min(1.91 / size.y, 1.23 / max(bodyWidth, size.z*0.54, 0.01))
        let above = index == flight
        let maxHeight: Float = floating ? 0.90 : 1.48
        let span: Float = above ? 0.94 : 0.50
        let groupScale = min(scale, maxHeight / size.y, span / max(bodyWidth, 0.01))
        let place = index > (flight ?? n) ? index-1 : index
        let lineup: Float = above ? 0 : Float(place) - Float(places-1)*0.5
        let solo = index == slot ? 1-zoom : 0
        let fade = index == slot ? arrival : ensemble
        let reveal = reduced ? 1 : max(0.025,fade)*(1-turn)
        let growth = (scale*solo + groupScale*(1-solo))*reveal
        let x = lineup*(1-solo)*1.05
        let z = (above ? -0.64 : 0.13-abs(lineup)*0.21)*(1-solo)
        let bob = 0.074*sin(localTime*(wing ? 7.37 : 3.51))
        let floatHeight: Float = wing ? 0.74+bob : floating ? 0.27+bob : 0
        let hop: Float = mesh.species == 184 ? 0.20*sin(salute*3.14159) : 0
        let height = (floatHeight+hop)*(0.81+0.19*solo)
        let y = -0.98 + height + (1-reveal) + (above ? 0.99*(1-solo) : 0)
        let yaw = (-0.43 + 0.19*sin(localTime*1.44))*solo - 0.18*x
        let body = HallVector(x,y,z,growth)
        let center = mesh.species == 279 ? Float(0.54) : mesh.species == 184 ? 0.43 : 0
        let white = reduced ? 0 : min(1,beam + turn + (index == slot ? 0 : (1-ensemble)))
        let pose = HallPose(body: body, motion: HallVector(yaw,1,0,0),
                            detail: HallVector(0,0,white,center))
        var subject = HallActor(member: index, pose: pose, contact: (0.67+solo*0.3)*reveal,
                                palette: hallRig(mesh, time: localTime, salute: salute))
        subject.expression = salute > 0.45 ? .happy : .rest
        actors.append(subject)
      }
    }

    if turn > 0 {
      let walking = phase == HallTrainer && !reduced
      let walk = walking ? min(36,age*0.28) : 36
      let x = trainerX*(walking ? 0.63+ease(12,113,age)*0.37 : 1)
      let facing: Float = walking ? 0.41-0.8*ease(84,143,age) : -0.39
      let body = HallVector(x, -0.98, -(1-ease(6,119,walking ? age : 120))*2.4, 1.055)
      let pose = HallPose(body: body, motion: HallVector(facing,2,walk.rounded(.down).distance(to: walk),0),
                          detail: HallVector(0,0,(reduced ? 0 : 1-turn),0))
      var lead = HallActor(member: nil, pose: pose, contact: 0.67,
                           palette: [matrix_identity_float4x4])
      lead.step = walk >= 36 ? 0 : 1+Int(walk)%12
      lead.next = walk >= 35 ? 0 : 1+(Int(walk)+1)%12
      actors.append(lead)
    }
  }
}

final class HallStage {
  private let queue: MTLCommandQueue
  private let vault, shadow, enamel, glint: MTLRenderPipelineState
  private let solid, glass: MTLDepthStencilState
  private var depth: MTLTexture?
  private let blank: MTLTexture

  init(_ device: MTLDevice) throws {
    guard let q = device.makeCommandQueue() else { throw HallError.metal }
    queue = q
    guard let empty = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm,
      width: 1, height: 1, mipmapped: false)) else { throw HallError.metal }
    blank = empty
    let library = try device.makeLibrary(source: inductionMetal, options: nil)
    func pipeline(_ vs: String, _ fs: String, plus: Bool = false) throws -> MTLRenderPipelineState {
      let d = MTLRenderPipelineDescriptor()
      d.vertexFunction = library.makeFunction(name: vs)
      d.fragmentFunction = library.makeFunction(name: fs)
      d.depthAttachmentPixelFormat = .depth32Float
      let a = d.colorAttachments[0]!
      a.pixelFormat = .bgra8Unorm_srgb
      a.isBlendingEnabled = fs != "vault"
      a.destinationRGBBlendFactor = plus ? .one : .oneMinusSourceAlpha
      a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      return try device.makeRenderPipelineState(descriptor: d)
    }
    vault = try pipeline("dome", "vault")
    enamel = try pipeline("winner", "enamel")
    shadow = try pipeline("footprint", "shadow")
    glint = try pipeline("foil", "glint", plus: true)
    let d = MTLDepthStencilDescriptor()
    d.depthCompareFunction = .less
    d.isDepthWriteEnabled = true
    guard let opaque = device.makeDepthStencilState(descriptor: d) else { throw HallError.metal }
    solid = opaque
    d.depthCompareFunction = .always
    d.isDepthWriteEnabled = false
    guard let transparent = device.makeDepthStencilState(descriptor: d) else { throw HallError.metal }
    glass = transparent
  }

  func encode(_ page: HallPage, cast: HallCast?, layout: HallLayout, reduced: Bool,
              into image: MTLTexture) -> MTLCommandBuffer? {
    if page.phase >= HallSummon && page.team.count != cast?.actors.count { return nil }
    return draw(HallShot(page, layout, cast, reduced: reduced), cast: cast, into: image)
  }

  func encode(_ credits: CreditFrame, cast: HallCast, layout: HallLayout, reduced: Bool,
              into image: MTLTexture) -> MTLCommandBuffer? {
    guard let shot = HallShot(credits, layout, cast, reduced: reduced) else { return nil }
    return draw(shot, cast: cast, into: image)
  }

  private func draw(_ input: HallShot, cast: HallCast?, into image: MTLTexture) -> MTLCommandBuffer? {
    if depth?.width != image.width || depth?.height != image.height {
      let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float,
        width: image.width, height: image.height, mipmapped: false)
      spec.storageMode = .private
      spec.usage = .renderTarget
      depth = queue.device.makeTexture(descriptor: spec)
    }
    guard let depth, let command = queue.makeCommandBuffer() else { return nil }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = image
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    guard let draw = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
    var shot = input
    let stageSize = MemoryLayout<HallUniforms>.stride
    let poseSize = MemoryLayout<HallPose>.stride
    draw.setDepthStencilState(glass)
    draw.setRenderPipelineState(vault)
    draw.setVertexBytes(&shot.uniforms, length: stageSize, index: 0)
    draw.setFragmentBytes(&shot.uniforms, length: stageSize, index: 0)
    draw.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

    if let cast, !shot.actors.isEmpty {
      draw.setVertexBytes(&shot.uniforms, length: stageSize, index: 1)
      draw.setRenderPipelineState(shadow)
      for a in shot.actors {
        var foot = a.pose
        foot.detail = HallVector(a.contact, a.contact*0.82, 0, 0)
        draw.setVertexBytes(&foot, length: poseSize, index: 2)
        draw.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      }
      draw.setRenderPipelineState(enamel)
      draw.setDepthStencilState(solid)
      for a in shot.actors {
        a.palette.withUnsafeBytes {
          draw.setVertexBytes($0.baseAddress!, length: $0.count, index: 4)
        }
        func paint(_ buffer: MTLBuffer, count: Int, offset: Int, skin: Int,
                   texture: MTLTexture, pose: HallPose, vertex: Int = 0, stride: Int = 0) {
          draw.setVertexBuffer(buffer, offset: vertex + stride*a.step, index: 0)
          draw.setVertexBuffer(buffer, offset: skin, index: 3)
          draw.setVertexBuffer(buffer, offset: vertex + stride*a.next, index: 5)
          draw.setFragmentTexture(texture, index: 0)
          var state = pose
          for pass in 0...(shot.credits ? 0 : 1) {
            state.motion.w = Float(pass)
            draw.setVertexBytes(&state, length: poseSize, index: 2)
            draw.setFragmentBytes(&state, length: poseSize, index: 2)
            draw.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32,
                                       indexBuffer: buffer, indexBufferOffset: offset)
          }
        }
        if let i = a.member {
          let actor = cast.actors[i]
          for part in actor.mesh.parts {
            var pose = a.pose
            pose.motion.y = part.skin == 0 ? 0 : 1
            if let tiles = actor.pack.material(for: part.textureIndex)?.tiles {
              let delta = tiles.offset(for: a.expression)
              pose.detail.x = delta.x
              pose.detail.y = delta.y
            }
            paint(part.buffer, count: part.count, offset: part.start, skin: part.skin,
                  texture: part.texture, pose: pose)
          }
        } else {
          let body = cast.humans[a.human]
          for part in body.parts {
            var pose = a.pose
            if part.texture != nil { pose.motion.y = 3 }
            paint(body.buffer, count: part.count, offset: part.offset, skin: 0,
                  texture: part.texture ?? blank, pose: pose, vertex: part.vertex, stride: part.stride)
          }
        }
      }
    }
    draw.setDepthStencilState(glass)
    draw.setRenderPipelineState(glint)
    draw.setVertexBytes(&shot.uniforms, length: stageSize, index: 0)
    draw.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                        instanceCount: shot.uniforms.light.y > 0 ? 264 : 96)
    draw.endEncoding()
    return command
  }
}
