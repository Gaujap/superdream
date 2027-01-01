"""Links translation units and wraps every entry point in a GLSL shader.

Conventions shared with the Metal shim (see ../../PORTING.md, GPU contract):

  push constants   { uint64 vertexOrComputeTable; uint64 fragmentTable }
                   In a kernel the second word is instead the size of the grid in threads, packed as
                   x | y << 21 | z << 42. It must be non-zero for dispatchThreads; 0 means whole threadgroups.
  constants        id n is function_constant(n); id 1000 + n is a bool, "constant n was supplied", which
                   is_function_constant_defined reads. Ids 2000, 2001, 2002 are a kernel's threadgroup size.

Coordinates. Metal's clip space has y up and its window space has y down. The runtime draws with a viewport
of negative height, which gives Vulkan that same mapping, so gl_Position is passed through unchanged. Everything
after the viewport transform then already agrees with Metal:
  - gl_FragCoord is in framebuffer space: origin top-left, pixel centres at .5, z the depth, w = 1/w_clip,
    which is the definition of [[position]] in a fragment function.
  - dFdy is the difference towards larger framebuffer y, i.e. down the screen, like dfdy.
  - gl_FrontFacing comes from the signed area in framebuffer space, measured after the flip. A triangle that is
    clockwise on the screen in Metal is clockwise here, so with VkFrontFace equal to the MTLWinding the results agree.
  - gl_VertexIndex and gl_InstanceIndex include the base vertex and base instance, as [[vertex_id]] and
    [[instance_id]] do.
"""
import copy
from .types import *
from .values import *
from .emit import Code, Emitter, ref_name, tag
from .parser import Func, Node
from . import library

EXTENSIONS = """#version 460
#extension GL_GOOGLE_cpp_style_line_directive : require
#extension GL_EXT_buffer_reference : require
#extension GL_EXT_buffer_reference2 : require
#extension GL_EXT_scalar_block_layout : require
#extension GL_EXT_shader_explicit_arithmetic_types : require
#extension GL_EXT_shader_16bit_storage : require
#extension GL_EXT_shader_8bit_storage : require
#extension GL_EXT_samplerless_texture_functions : require
#extension GL_EXT_spirv_intrinsics : require
"""
TABLES = """layout(push_constant, scalar) uniform Push { uint64_t table0; uint64_t table1; } push;
layout(buffer_reference, scalar, buffer_reference_align = 8) readonly buffer Table { uint64_t at[31]; };
// Metal converts NaN to 0. Without this AMD makes the lowest integer of it, an index far outside of the buffer.
float notNaN(float x) { return isnan(x) ? float(0) : x; }
vec2 notNaN(vec2 x) { return mix(x, vec2(0), isnan(x)); }
vec3 notNaN(vec3 x) { return mix(x, vec3(0), isnan(x)); }
vec4 notNaN(vec4 x) { return mix(x, vec4(0), isnan(x)); }
float16_t notNaN(float16_t x) { return isnan(x) ? float16_t(0) : x; }
f16vec2 notNaN(f16vec2 x) { return mix(x, f16vec2(0), isnan(x)); }
f16vec3 notNaN(f16vec3 x) { return mix(x, f16vec3(0), isnan(x)); }
f16vec4 notNaN(f16vec4 x) { return mix(x, f16vec4(0), isnan(x)); }
"""
# attribute: (GLSL expression, its type)
INPUTS = {
    "vertex": {"vertex_id": ("uint(gl_VertexIndex)", UINT), "instance_id": ("uint(gl_InstanceIndex)", UINT),
               "base_vertex": ("uint(gl_BaseVertex)", UINT), "base_instance": ("uint(gl_BaseInstance)", UINT)},
    "fragment": {"position": ("gl_FragCoord", vec(FLOAT, 4)), "front_facing": ("gl_FrontFacing", BOOL), "point_coord": ("gl_PointCoord", vec(FLOAT, 2)),
                 "sample_id": ("uint(gl_SampleID)", UINT), "sample_mask": ("uint(gl_SampleMaskIn[0])", UINT), "primitive_id": ("uint(gl_PrimitiveID)", UINT),
                 "render_target_array_index": ("uint(gl_Layer)", UINT), "viewport_array_index": ("uint(gl_ViewportIndex)", UINT)},
    "kernel": {"thread_position_in_grid": ("gl_GlobalInvocationID", vec(UINT, 3)), "threadgroup_position_in_grid": ("gl_WorkGroupID", vec(UINT, 3)),
               "thread_position_in_threadgroup": ("gl_LocalInvocationID", vec(UINT, 3)), "thread_index_in_threadgroup": ("gl_LocalInvocationIndex", UINT),
               "threads_per_threadgroup": ("gl_WorkGroupSize", vec(UINT, 3)), "threadgroups_per_grid": ("gl_NumWorkGroups", vec(UINT, 3)),
               "threads_per_grid": ("grid", vec(UINT, 3))},
}
OUTPUTS = {"point_size": "gl_PointSize", "render_target_array_index": "gl_Layer", "viewport_array_index": "gl_ViewportIndex"}
INTERPOLATION = {"center_perspective": "", "centroid_perspective": "centroid ", "sample_perspective": "sample ", "flat": "flat ",
                 "center_no_perspective": "noperspective ", "centroid_no_perspective": "noperspective centroid ",
                 "sample_no_perspective": "noperspective sample "}
MAX_LOCATIONS = 32
CONSTANT_TYPES = {"half": "float", "short": "int", "char": "int", "ushort": "uint", "uchar": "uint"}


def attribute(attrs, *names):
    for n, args in attrs:
        if n in names: return n, args
    return None


def number_of(attr, where):
    try: return int(attr[1][0])
    except (IndexError, ValueError): raise CompileError(f"[[{attr[0]}]] needs a number", where)


def wire(t):
    """Stage interfaces carry 32-bit numbers; 16-bit interfaces are an optional device feature."""
    if t.kind == "array": return array(wire(t.elem), t.n)
    if t.kind == "mat": return mat(FLOAT, t.cols, t.rows)
    p = plain(t)
    if p.kind not in ("scalar", "vec"): return None
    return vec(FLOAT if p.elem.cls == "f" else UINT if p.elem.cls in "ub" else INT, p.n)


def slots(t):
    return t.n * slots(t.elem) if t.kind == "array" else t.cols if t.kind == "mat" else 1


def interface(f):
    """The varying fields of an entry point's stage interface: [(key, Field)]."""
    if f.stage == "vertex": t = f.ret
    else: t = next((p.type for p in f.params if attribute(p.attrs, "stage_in")), None)
    if t is None or t.kind != "struct": return []
    fixed = ("position", "point_size", "clip_distance", "render_target_array_index", "viewport_array_index", *INPUTS["fragment"])
    out = []
    for x in t.fields:
        if attribute(x.attrs, *fixed): continue
        user = attribute(x.attrs, "user")
        out.append((f"user({user[1][0]})" if user else x.name, x))
    return out


class Registry:
    """One location per varying name for the whole game.

    Metal matches vertex outputs and fragment inputs by name. Names that share a struct get different locations,
    assigned greedily in a fixed order, so any two structs that Metal could pair agree without knowing the pipelines.
    """
    def __init__(self, entries):
        size, near = {}, {}
        for f in entries:
            if f.stage == "kernel": continue
            fields = interface(f)
            for key, x in fields:
                w = wire(x.type)
                if w is None: raise CompileError(f"type {x.type} cannot cross shader stages", x.where)
                size[key] = max(size.get(key, 0), slots(w))
                near.setdefault(key, set()).update(k for k, _ in fields if k != key)
        self.at = {}
        for key in sorted(size, key=lambda k: (-len(near[k]), -size[k], k)):
            taken = {self.at[k] + i for k in near[key] if k in self.at for i in range(size[k])}
            at = next(a for a in range(1000) if not any(a + i in taken for i in range(size[key])))
            if at + size[key] > MAX_LOCATIONS: raise CompileError(f"out of interface locations for '{key}'")
            self.at[key] = at


class Program:
    def __init__(self, units, registry=None):
        self.units, self.functions, self.globals, self.names = units, {}, {}, {}
        self.externals, self.variants = {}, {}
        for u in units: self.externals.update(u.externals())
        self.entries = [f for u in units for f in u.entries]
        self.registry = registry or Registry(self.entries)

    def function_name(self, f):
        if f not in self.names:
            key = f"{f.tu.file}|{f.signature()}|{getattr(f, 'suffix', '')}"
            self.names[f] = f"f_{f.name.strip('_')}_{tag(key)}".replace("__", "_u")
        return self.names[f]

    def by_value(self, f, which):
        """A copy of f taking some `constant T&` parameters by value, for arguments that are program constants.

        Those have no buffer address. Reading through the reference and reading a copy are the same for constants."""
        if (f, which) not in self.variants:
            g = copy.copy(f)
            g.params = [copy.copy(p) for p in f.params]
            for i in which: g.params[i].ref = g.params[i].space = None
            g.suffix, g.ast = f"{getattr(f, 'suffix', '')}|value{which}", None
            self.variants[f, which] = g
        return self.variants[f, which]

    def function(self, f, stage):
        if (f, stage) not in self.functions:
            self.functions[f, stage] = Emitter(self, f, stage).run()
        return self.functions[f, stage]

    def global_value(self, g, stage):
        """(value, dependencies) of a file-scope constant, as the parts of a Val."""
        if (g, stage) in self.globals: return self.globals[g, stage]
        d, t = g.decl, g.type
        holder = Func(g.tu, g.tu.root, g.name, VOID, [], None, g.pos, d.where)
        em = Emitter(self, holder, stage)
        em.where = d.where
        constant = attribute(d.attrs, "function_constant")
        if t is SAMPLER: v = library.sampler(em, d)
        elif constant:
            n = number_of(constant, d.where)
            if t.kind != "scalar": raise CompileError("only scalar function constants are supported", d.where)
            wide = SCALAR[CONSTANT_TYPES.get(t.name, t.name)]
            em.code.use("constant", n, wide)
            v = Val(f"fc{n}" if wide is t else f"{t.glsl}(fc{n})", t, cexpr=True)
        else:
            if d.init is None: raise CompileError(f"constant '{g.name}' has no value", d.where)
            v = em.construct(t, d.init.a) if d.init.op in ("init", "args") else em.convert(em.expr(d.init), t)
            if not (t.kind == "scalar" and v.lit is not None):
                text = f"{'const ' if v.cexpr else ''}{{}} = {v.code};\n"
                name = f"g_{g.name}_{tag(em.glsl(t, '') + text)}".replace("__", "_u")
                em.code.use("global", name, text.format(em.glsl(t, name)))
                v = Val(name, t, const=v.const, cexpr=v.cexpr)
        self.globals[g, stage] = Val("", VOID, parts=(v, em.code.deps))
        return self.globals[g, stage]

    # ---- assembling a shader
    def gather(self, root, stage):
        """All dependencies of a function, callees first."""
        order, seen = {}, set()
        def visit(code):
            for (kind, key), value in code.deps.items():
                if kind == "func":
                    if key in seen: continue
                    seen.add(key)
                    c = self.function(key, stage)
                    visit(c)
                    order["func", key] = c.text
                else: order.setdefault((kind, key), value)
        visit(root)
        return order

    def entry(self, f, multisampled=False):
        """(GLSL text, shaders.json record) for one entry point.

        Framebuffer fetch: a fragment argument [[color(n)]] reads the attachment. Vulkan has no portable equivalent for
        dynamic rendering, so the shader reads a copy of attachment n, which the runtime takes before the draw and binds at
        112 + n. The type of a multisampled image differs, hence a second variant that runs once per sample.
        """
        stage = f.stage
        info = {"stage": stage, "spv": f"{f.name}.spv", "buffers": [], "textures": [], "samplers": []}
        fragment = stage == "fragment"
        table, base, sampler_base = ("push.table1", 32, 96) if fragment else ("push.table0", 0, 64)
        em = Emitter(self, f, stage)
        em.where = f.where
        out, decls, args, states = [], [], [], {}

        def texture_arg(t, attrs, where):
            a = attribute(attrs, "texture")
            if not a: raise CompileError("a texture argument needs [[texture(n)]]", where)
            n = number_of(a, where)
            if n >= 32: raise CompileError("texture index is out of range", where)
            sample = {"u": "uint", "i": "int"}.get(t.elem.cls, t.elem.name)
            info["textures"].append({"index": n, "binding": base + n, "kind": "storage" if t.storage else "sampled", "dim": t.dim, "sample": sample,
                                     **({"access": t.access} if t.storage else {})})
            decls.append(f"layout(set = 0, binding = {base + n}) uniform {t.glsl} t{n};")
            return f"t{n}"

        for i, p in enumerate(f.params):
            t, where, name = p.type, p.where, f"a{i}"
            a = attribute(p.attrs, "buffer")
            if a:
                n = number_of(a, where)
                if n >= 31: raise CompileError("buffer index is out of range", where)
                to = t if p.ref else t.to
                code = f"{em.ref(to)}(Table({table}).at[{n}])"
                optional = attribute(p.attrs, "function_constant")
                if optional:
                    c = em.convert(em.expr(Node("name", where, [optional[1][0]])), BOOL)
                    code = f"{em.ref(to)}({c.code} ? Table({table}).at[{n}] : 0ul)"
                info["buffers"].append(n)
                out.append(f"{em.ref(to)} {name} = {code};"); args.append(name)
            elif t.kind == "texture": args.append(texture_arg(t, p.attrs, where))
            elif t.kind == "struct" and t.resources: args += [texture_arg(x.type, x.attrs, x.where) for x in t.fields]
            elif t is SAMPLER: raise CompileError("[[sampler(n)]] arguments are not supported yet", where)
            elif fragment and attribute(p.attrs, "color"):
                n, w = number_of(attribute(p.attrs, "color"), where), wire(t)
                prefix, suffix = {"f": "", "i": "i", "u": "u"}[w.elem.cls], "MS" if multisampled else ""
                decls.append(f"layout(set = 0, binding = {112 + n}) uniform {prefix}texture2D{suffix} fetch{n};")
                texel = f"texelFetch(fetch{n}, ivec2(gl_FragCoord.xy), {'gl_SampleID' if multisampled else '0'}).{'xyzw'[:w.n]}"
                args.append(em.convert(Val(texel, w), t, True).code)
                info.setdefault("framebufferFetch", []).append({"color": n, "binding": 112 + n})
            elif attribute(p.attrs, "stage_in"):
                if not fragment: raise CompileError("[[stage_in]] is only supported in fragment functions", where)
                out.append(f"{em.glsl(t, name)};")
                varying = {id(x): key for key, x in interface(f)}
                for x in t.fields:
                    if id(x) in varying: self.varying(em, x, varying[id(x)], f"{name}.m_{x.name}", "in", decls, out)
                    elif attribute(x.attrs, "clip_distance"): raise CompileError("reading clip distances is not supported", x.where)
                    else: out.append(f"{name}.m_{x.name} = {self.builtin(em, x.attrs, x.type, stage, x.where)};")
                args.append(name)
            else: args.append(self.builtin(em, p.attrs, t, stage, where))
        call = f"{self.function_name(f)}({', '.join(args)})"
        em.code.use("func", f)
        if stage == "kernel":
            info["threadgroup"] = self.group(f)
            info["threadgroupConstants"] = [2000, 2001, 2002]
            x, y, z = info["threadgroup"]
            decls.append(f"layout(local_size_x_id = 2000, local_size_y_id = 2001, local_size_z_id = 2002) in;")
            decls.append(f"layout(local_size_x = {x}, local_size_y = {y}, local_size_z = {z}) in;")
            out[:0] = ["uvec3 grid = uvec3(push.table1 & 0x1ffffful, (push.table1 >> 21) & 0x1ffffful, (push.table1 >> 42) & 0x1ffffful);",
                       "if (push.table1 == 0ul) grid = gl_NumWorkGroups * gl_WorkGroupSize;",
                       "// dispatchThreads may end inside a threadgroup; the surplus threads do not exist in Metal",
                       "if (any(greaterThanEqual(gl_GlobalInvocationID, grid))) return;"]
            out.append(call + ";")
        elif f.ret is VOID: out.append(call + ";")
        else:
            em.need_type(f.ret)
            out.append(f"{em.glsl(f.ret, 'r')} = {call};")
            (self.fragment_outputs if fragment else self.vertex_outputs)(em, f, decls, out)
        order = self.gather(em.code, stage)
        constants = {k: v for (kind, k), v in order.items() if kind == "constant"}
        info["constants"] = []
        for n in sorted(constants):
            info["constants"].append({"id": n, "type": constants[n].name, "definedId": 1000 + n})
        samplers = sorted(((k, v) for (kind, k), v in order.items() if kind == "sampler"))
        for i, (name, state) in enumerate(samplers):
            info["samplers"].append({"binding": sampler_base + i, **state})
            decls.append(f"layout(set = 0, binding = {sampler_base + i}) uniform sampler{'Shadow' if state['compare'] else ''} {name};")
        info["buffers"].sort(); info["textures"].sort(key=lambda x: x["index"])
        if ("feature", "subgroup") in order: info["subgroupSize"] = 32
        return self.assemble(order, constants, decls, out), info

    def assemble(self, order, constants, decls, main):
        text = [EXTENSIONS]
        if any(k[0] == "helper" and k[1][0] == "h_demote" for k in order): text.append("#extension GL_EXT_demote_to_helper_invocation : require\n")
        if ("feature", "subgroup") in order: text.append("#extension GL_KHR_shader_subgroup_vote : require\n")
        text.append(TABLES)
        structs, memory = {}, {}
        def value(t):
            while t.kind == "array": t = t.elem
            if t.kind != "struct" or t in structs: return
            for f in t.fields: value(f.type)
            structs[t] = f"struct {t.glsl} {{ {' '.join(spelled(f.type, 'm_' + f.name) + ';' for f in t.fields)} }};\n"
        def stored(t):
            while t.kind == "array": t = t.elem
            if t.kind != "struct" or t in memory: return
            for f in t.fields: stored(f.type)
            memory[t] = memory_struct(t)
        refs = [k for kind, k in order if kind == "ref"]
        for kind, k in order:
            if kind == "struct" and not k.resources: value(k)
        for t in refs: value(t); stored(t)
        text += structs.values(); text += memory.values()
        for t in refs:
            inner, dims = t, ""
            while inner.kind == "array": dims += f"[{inner.n}]"; inner = inner.elem
            text.append(f"layout(buffer_reference, scalar, buffer_reference_align = {min(t.align, 16)}) buffer {ref_name(t)} {{ {memory_glsl(inner)} v[]{dims}; }};\n")
        for n in sorted(constants):
            t = constants[n]
            text.append(f"layout(constant_id = {n}) const {t.glsl} fc{n} = {literal(0, t).code};\nlayout(constant_id = {1000 + n}) const bool fc{n}_set = false;\n")
        text += [v + "\n" for (kind, _), v in order.items() if kind == "helper"]
        text += [d + "\n" for d in decls]
        text += [v for (kind, _), v in order.items() if kind == "global"]
        text += [v for (kind, _), v in order.items() if kind == "func"]
        text.append("void main() {\n  " + "\n  ".join(main) + "\n}\n")
        return "".join(text)

    def builtin(self, em, attrs, t, stage, where):
        for n, args in attrs:
            if n in INPUTS[stage]:
                code, have = INPUTS[stage][n]
                if have.kind == "vec" and plain(t).n < have.n: code, have = f"{code}.{'xyzw'[:plain(t).n]}", vec(have.elem, plain(t).n)
                return em.convert(Val(code, have), t, True).code
        raise CompileError(f"unsupported {stage} argument {[a[0] for a in attrs]}", where)

    def varying(self, em, x, key, target, way, decls, out):
        """Declare one interface variable and copy it."""
        w, at = wire(x.type), self.registry.at[key]
        style = attribute(x.attrs, *INTERPOLATION)
        scalar = w
        while scalar.kind == "array": scalar = scalar.elem
        whole = scalar.elem.cls in "iu"
        if whole and not style and way == "in": raise CompileError(f"integer input '{x.name}' must be [[flat]]", x.where)
        mode = "flat " if whole else INTERPOLATION[style[0]] if style else ""
        name = f"io{at}"
        decls.append(f"layout(location = {at}) {mode}{way} {spelled(w, name)};")
        source, t = (Val(name, w), x.type) if way == "in" else (Val(target, x.type), w)
        if t.kind == "array":
            for i in range(t.n):
                e = em.convert(em.element(source, literal(i, INT)), t.elem, True).code
                out.append(f"{target}[{i}] = {e};" if way == "in" else f"{name}[{i}] = {e};")
        else:
            e = em.convert(source, t, True).code
            out.append(f"{target} = {e};" if way == "in" else f"{name} = {e};")

    def vertex_outputs(self, em, f, decls, out):
        if f.ret.kind != "struct":
            out.append("gl_Position = r;")
            return
        varying = {id(x): key for key, x in interface(f)}
        for x in f.ret.fields:
            v, clip = f"r.m_{x.name}", attribute(x.attrs, "clip_distance")
            special = attribute(x.attrs, *OUTPUTS)
            if attribute(x.attrs, "position"): out.append(f"gl_Position = {em.convert(Val(v, x.type), vec(FLOAT, 4), True).code};")
            elif clip:
                n = x.type.n if x.type.kind == "array" else 1
                decls.append(f"out gl_PerVertex {{ vec4 gl_Position; float gl_PointSize; float gl_ClipDistance[{n}]; }};")
                out += [f"gl_ClipDistance[{i}] = float({v}{f'[{i}]' if x.type.kind == 'array' else ''});" for i in range(n)]
            elif special:
                to = FLOAT if special[0] == "point_size" else INT
                out.append(f"{OUTPUTS[special[0]]} = {em.convert(Val(v, x.type), to, True).code};")
            else: self.varying(em, x, varying[id(x)], v, "out", decls, out)

    def fragment_outputs(self, em, f, decls, out):
        fields = [(x.attrs, x.type, f"r.m_{x.name}", x.where) for x in f.ret.fields] if f.ret.kind == "struct" else [(f.attrs, f.ret, "r", f.where)]
        for attrs, t, v, where in fields:
            color = attribute(attrs, "color")
            guard = attribute(attrs, "function_constant")
            head = ""
            if guard:
                c = em.convert(em.expr(Node("name", where, [guard[1][0]])), BOOL)
                head = f"if ({c.code}) "         # the member does not exist while the constant is false
            if attribute(attrs, "depth"):
                kind = attribute(attrs, "depth")[1]
                if kind and kind[0] in ("less", "greater"): decls.append(f"layout(depth_{kind[0]}) out float gl_FragDepth;")
                out.append(f"{head}gl_FragDepth = {em.convert(Val(v, t), FLOAT, True).code};")
            elif attribute(attrs, "sample_mask"):
                # A SPIR-V module that declares the mask must always write it. Left alone it is undefined: every sample on
                # NVIDIA, whatever was in the register on AMD, which punched holes in all flat surfaces.
                if head: out.append("gl_SampleMask[0] = -1;")
                out.append(f"{head}gl_SampleMask[0] = {em.convert(Val(v, t), INT, True).code};")
            elif color or f.ret.kind != "struct":
                n, index, w = number_of(color, where) if color else 0, attribute(attrs, "index"), wire(t)
                name = f"color{n}" + (f"_{index[1][0]}" if index else "")
                decls.append(f"layout(location = {n}{', index = ' + index[1][0] if index else ''}) out {w.glsl} {name};")
                out.append(f"{head}{name} = {em.convert(Val(v, t), w, True).code};")
            else: raise CompileError("a fragment output needs [[color(n)]], [[depth(...)]] or [[sample_mask]]", where)

    @staticmethod
    def group(f):
        """A default threadgroup size; the runtime replaces it with the size of the dispatch."""
        if any(attribute(p.attrs, "thread_index_in_threadgroup") for p in f.params): return [32, 1, 1]
        for p in f.params:
            if attribute(p.attrs, "thread_position_in_grid"): return {1: [32, 1, 1], 2: [8, 8, 1], 3: [4, 4, 4]}[plain(p.type).n]
        return [1, 1, 1]


def memory_struct(t):
    """A struct whose scalar layout has exactly Metal's offsets, by means of explicit padding."""
    items, at, pads = [], 0, 0
    def pad(to):
        nonlocal at, pads
        if to > at:
            items.append(f"uint8_t pad{pads}[{to - at}];")
            at, pads = to, pads + 1
    for f in t.fields:
        pad(t.offsets[f.name])
        inner, dims = f.type, ""
        while inner.kind == "array": dims += f"[{inner.n}]"; inner = inner.elem
        items.append(f"{memory_glsl(inner)} m_{f.name}{dims};")
        at += f.type.size
    pad(t.size)
    return f"struct {memory_glsl(t)} {{ {' '.join(items)} }};\n"
