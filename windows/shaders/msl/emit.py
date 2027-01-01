"""Turns one Metal function into GLSL text, checking types on the way."""
import zlib
from .types import *
from .values import *
from .parser import Func, Global, EnumValue, METAL, Parser, Decl, Node
from . import library

SWIZZLE = {c: i for s in ("xyzw", "rgba") for i, c in enumerate(s)}
COMPARE = {"<": "lessThan", ">": "greaterThan", "<=": "lessThanEqual", ">=": "greaterThanEqual", "==": "equal", "!=": "notEqual"}


class Code:
    """The GLSL of one function and everything that text refers to."""
    def __init__(self, name):
        self.name, self.text, self.deps = name, "", {}

    def use(self, kind, key, value=True):
        self.deps.setdefault((kind, key), value)


class Emitter:
    def __init__(self, program, func, stage):
        self.program, self.func, self.stage = program, func, stage
        self.parser = Parser(func.tu, func.scope, func.pos, func.bindings)
        self.parser.limit = func.pos
        self.env, self.used, self.lines, self.depth = [{}], {}, [], 1
        self.code = Code(program.function_name(func))
        self.where = func.where
        self.last, self.ret, self.capture = None, func.ret, None

    def fail(self, text):
        raise CompileError(text, self.where)

    # ---- text
    def put(self, text):
        if self.where != self.last and self.where:
            self.lines.append(f'#line {self.where[1]} "{self.where[0]}"')
            self.last = self.where
        self.lines.append("  " * self.depth + text)
        self.last = (self.last[0], self.last[1] + 1) if self.last else None

    def unique(self, name):
        name = ("v_" + name).replace("__", "_u")
        k = self.used.get(name, 0)
        self.used[name] = k + 1
        return f"{name}_{k}" if k else name

    def need_type(self, t):
        while t.kind in ("array", "pointer"): t = t.elem if t.kind == "array" else t.to
        if t.kind == "struct": self.code.use("struct", t)

    def ref(self, t):
        """Name of the buffer_reference block that views memory as an array of t."""
        self.need_type(t)
        self.code.use("ref", t)
        return ref_name(t)

    def glsl(self, t, name=""):
        if t.kind == "pointer": return f"{self.ref(t.to)}{' ' if name else ''}{name}"
        self.need_type(t)
        return spelled(t, name)

    def helper(self, name, t=None):
        return library.helper(self, name, t)

    # ---- conversions
    def load(self, v):
        """GLSL text of the value form."""
        if v.mem and v.pure and v.type.kind == "vec" and v.type.packed and v.type.elem is not BOOL and v.type.elem.size < 4:
            # AMD's driver rounds the address of a small vector down to four bytes, although the load says Aligned 2.
            # geometry::Vertex.uv sits at offset 6, so every texture coordinate was wrong. Scalars are read correctly.
            return f"{v.type.glsl}({', '.join(f'{v.code}.{c}' for c in 'xyzw'[:v.type.n])})"
        if not v.mem or same_memory(v.type): return v.code
        t = v.type
        if t is BOOL: return f"({v.code} != uint8_t(0))"
        if t.kind == "vec":
            if t.elem is BOOL:
                swz = ".xyz" if t.n == 3 and not t.packed else ""
                return f"notEqual({v.code}{swz}, u8vec{t.n}(0))"
            return f"{v.code}.xyz"
        if t.kind == "mat": return f"{t.glsl}({v.code})"
        if not v.pure: self.fail("loading an aggregate through an address with side effects is not supported")
        if t.kind == "array":
            return array_ctor(t, [self.load(self.element(v, literal(i, INT))) for i in range(t.n)])
        if t.kind == "struct":
            self.need_type(t)
            return f"{t.glsl}({', '.join(self.load(self.member(v, f.name)) for f in t.fields)})"
        self.fail(f"cannot load a value of type {t}")

    def value(self, v):
        """The same expression as a plain value."""
        if v.type is INIT: self.fail("an initializer list is not allowed here")
        if not v.mem: return v
        return Val(self.load(v), v.type, pure=v.pure)

    def scalar_cast(self, code, a, b):
        """Scalar or component-wise conversion of GLSL text between element types."""
        ea, eb, n = a.elem, b.elem, b.n
        if ea is eb: return code
        if eb is BOOL:
            return f"({code} != {a.glsl}(0))" if n == 1 else f"notEqual({code}, {a.glsl}(0))"
        if ea.cls == "f" and eb.cls in "iu": return f"{b.glsl}(notNaN({code}))"  # Metal converts NaN to 0, SPIR-V leaves it undefined
        return f"{b.glsl}({code})"

    def convert(self, v, t, explicit=False):
        """Convert to type t as an assignment or argument would (or a cast, when explicit)."""
        if v.type is INIT: return self.construct(t, v.parts)
        if t.kind == "pointer":
            if v.type is NULLPTR or v.const == 0: return Val(f"{self.ref(t.to)}(uint64_t(0))", t, cexpr=False)
            if v.type.kind == "array" and v.type.elem is t.to and v.mem and v.space == t.space:      # array to pointer
                return Val(self.address(self.element(v, literal(0, INT))), t, pure=v.pure)
            if v.type.kind != "pointer": self.fail(f"cannot convert {v.type} to {t}")
            if v.type.to is not t.to or v.type.space != t.space: self.fail(f"cannot convert {v.type} to {t}")
            return v
        a, b = plain(v.type), plain(t)
        if a is b: return Val(self.load(v), t, const=v.const, lit=v.lit, cexpr=v.cexpr, pure=v.pure, parts=v.parts)
        if b.kind == "scalar" and (a.kind == "scalar" or a.kind == "pointer" and b is BOOL):
            if t.kind == "enum" and not explicit: self.fail(f"cannot implicitly convert {v.type} to {t}")
            if a.kind == "pointer": return Val(f"(uint64_t({v.code}) != 0ul)", BOOL, pure=v.pure)
            if v.lit is not None and not (b.cls in "iu" and a.cls == "f" and abs(v.lit) >= 2**31): return literal(v.lit, t)
            return Val(self.scalar_cast(self.load(v), a, b), t, cexpr=v.cexpr, pure=v.pure)
        if b.kind == "vec" and a.kind == "scalar":
            one = self.convert(v, b.elem)
            return Val(f"{b.glsl}({one.code})", t, cexpr=v.cexpr, pure=v.pure)
        if b.kind == "vec" and a.kind == "vec" and explicit and a.n == b.n:
            return Val(self.scalar_cast(self.load(v), a, b), t, cexpr=v.cexpr, pure=v.pure)
        if b.kind == "mat" and explicit and (a.kind == "scalar" or a.kind == "mat" and (a.cols, a.rows) == (b.cols, b.rows)):
            one = self.convert(v, b.elem) if a.kind == "scalar" else self.value(v)
            return Val(f"{b.glsl}({one.code})", t, cexpr=v.cexpr, pure=v.pure)
        self.fail(f"cannot {'' if explicit else 'implicitly '}convert {v.type} to {t}")

    def zero(self, t):
        t = plain(t)
        if t.kind == "scalar": return literal(0, t)
        if t.kind == "vec": return self.convert(literal(0, t.elem), t)
        if t.kind == "mat": return Val(f"{t.glsl}({literal(0, t.elem).code})", t, cexpr=True)
        if t.kind in ("array", "struct"): return self.construct(t, [])
        if t.kind == "pointer": return self.convert(Val("", NULLPTR), t)
        self.fail(f"cannot zero-initialize {t}")

    def construct(self, t, items):
        """T(items...) or T{items...}; items are syntax nodes or values."""
        if t.kind == "array":
            if len(items) > t.n: self.fail(f"too many initializers for {t}")
            vals = [self.convert(self.item(x, t.elem), t.elem) for x in items]
            vals += [self.zero(t.elem)] * (t.n - len(vals))
            self.need_type(t)
            return Val(array_ctor(t, [v.code for v in vals]), t, cexpr=all(v.cexpr for v in vals), pure=all(v.pure for v in vals))
        if t.kind == "struct":
            if len(items) == 1 and not (isinstance(items[0], Node) and items[0].op == "init"):
                one = self.item(items[0], t)
                if one.type is t: return self.value(one)
            if len(items) > len(t.fields): self.fail(f"too many initializers for {t}")
            vals = []
            for k, f in enumerate(t.fields):
                x = items[k] if k < len(items) else f.init
                vals.append(self.convert(self.item(x, f.type), f.type) if x is not None else self.zero(f.type))
            self.need_type(t)
            return Val(f"{t.glsl}({', '.join(v.code for v in vals)})", t, cexpr=all(v.cexpr for v in vals), pure=all(v.pure for v in vals))
        if not items: return self.zero(t)
        vals = [self.item(x, t) for x in items]
        if len(vals) == 1: return self.convert(vals[0], t, True)
        b = plain(t)
        if b.kind not in ("vec", "mat"): self.fail(f"too many arguments to construct {t}")
        cols = b.kind == "mat" and all(v.type.kind == "vec" for v in vals)
        out, total = [], 0
        for v in vals:
            p = plain(v.type)
            if p.kind not in ("scalar", "vec"): self.fail(f"cannot construct {t} from {v.type}")
            if cols and (p.n != b.rows): self.fail(f"cannot construct {t} from columns of type {v.type}")
            total += p.n
            out.append(self.convert(v, vec(b.elem, p.n), True))
        if total != (b.n if b.kind == "vec" else b.cols * b.rows): self.fail(f"wrong number of components to construct {t}")
        return Val(f"{b.glsl}({', '.join(v.code for v in out)})", t, cexpr=all(v.cexpr for v in out), pure=all(v.pure for v in out))

    def item(self, x, t):
        if isinstance(x, Val): return x
        return self.construct(t, x.a) if x.op == "init" else self.expr(x)

    # ---- addresses
    def address(self, v):
        """Pointer text for a memory lvalue."""
        if not v.mem or not v.addr: self.fail("cannot take the address of this expression; only buffer memory is addressable")
        base, offset, terms = v.addr
        r = self.ref(v.type)
        if not offset and not terms: return base if base.startswith(r + "(") else f"{r}({base})"
        text = f"uint64_t({base})" + (f" + {offset}ul" if offset else "")
        return f"{r}({text}{''.join(f' + {scaled(i, s)}' for i, s in terms)})"

    def deref(self, p, index=None):
        """p[index], or *p."""
        t = p.type.to
        if t.kind == "void": self.fail("cannot dereference a void pointer")
        base = p.code
        self.ref(t)
        if index is None: return Val(f"{base}.v[0]", t, True, True, (base, 0, []), pure=p.pure, space=p.type.space)
        i = self.index_value(index)
        addr = (base, i.const * t.size, []) if i.const is not None and i.const >= 0 else (base, 0, [(i, t.size)])
        return Val(f"{base}.v[{i.code}]", t, True, True, addr, pure=p.pure and i.pure, space=p.type.space)

    def index_value(self, i):
        t = plain(i.type)
        if t.kind != "scalar" or t.cls == "f": self.fail(f"array index has type {i.type}")
        return self.convert(i, UINT if t is UINT else INT, True)

    def element(self, v, index):
        t = v.type
        if t.kind == "pointer": return self.deref(v, index)
        if t.kind not in ("array", "vec", "mat"): self.fail(f"cannot index a value of type {t}")
        i = self.index_value(index)
        n = t.n if t.kind != "mat" else t.cols
        if i.const is not None and not 0 <= i.const < n: self.fail(f"index {i.const} is outside {t}")
        elem = t.col if t.kind == "mat" else t.elem
        addr = None
        if v.addr:
            base, offset, terms = v.addr
            addr = (base, offset + i.const * elem.size, terms) if i.const is not None else (base, offset, [*terms, (i, elem.size)])
        return Val(f"{v.code}[{i.code}]", elem, v.lv, v.mem, addr, pure=v.pure and i.pure, space=v.space)

    def member(self, v, name):
        t = v.type
        if t.kind == "struct":
            f = t.index.get(name)
            if not f: self.fail(f"no member named '{name}' in {t}")
            if t.resources: return v.parts[name]
            addr = (v.addr[0], v.addr[1] + t.offsets[name], v.addr[2]) if v.addr else None
            return Val(f"{v.code}.m_{name}", f.type, v.lv, v.mem, addr, pure=v.pure, space=v.space)
        if t.kind == "vec":
            ids = [SWIZZLE.get(c, 9) for c in name]
            if not 1 <= len(name) <= 4 or max(ids) >= t.n or len({c in "xyzw" for c in name}) != 1: self.fail(f"invalid component '{name}' of {t}")
            out = vec(t.elem, len(name))
            lv = v.lv and len(set(ids)) == len(ids)
            if t.elem is BOOL and v.mem: v, lv = self.value(v), False
            addr = (v.addr[0], v.addr[1] + ids[0] * t.elem.size, v.addr[2]) if v.addr and len(ids) == 1 else None
            # a swizzle of a memory vector is already in value form
            return Val(f"{v.code}.{name}", out, lv, bool(addr) and v.mem, addr, pure=v.pure, space=v.space)
        self.fail(f"no member named '{name}' in {t}")

    # ---- names and calls
    def find(self, parts):
        if len(parts) == 1:
            for scope in reversed(self.env):
                if parts[0] in scope: return scope[parts[0]]
        return self.parser.lookup(parts)

    def name(self, node):
        found = self.find(node.a)
        if isinstance(found, Val):
            if self.capture is not None: self.capture.add(node.a[0])
            return found
        for s in found[:1]:
            if isinstance(s, EnumValue): return Val(str(s.value), s.type, const=s.value, lit=s.value, cexpr=True)
            if isinstance(s, Global): return self.global_(s)
            if isinstance(s, Func): self.fail(f"'{s.name}' is a function; function pointers are not supported")
        if node.a[-1].startswith("memory_order_"): return Val("0", INT, const=0)     # only relaxed exists in MSL 3.2 for device memory
        self.fail(f"use of undeclared identifier '{'::'.join(node.a)}'")

    def global_(self, g):
        v = self.program.global_value(g, self.stage)
        for key, value in v.parts[1].items(): self.code.use(*key, value)
        v = v.parts[0]
        return Val(v.code, v.type, const=v.const, lit=v.lit, cexpr=v.cexpr, parts=v.parts)

    def call(self, node):
        parts, args = node.a, [self.expr(a) if a.op != "init" else Val("", INIT, parts=a.a) for a in node.b]
        found = self.find(parts)
        if isinstance(found, Val):
            if found.type is not LAMBDA: self.fail(f"'{parts[0]}' is not a function")
            return self.call_lambda(found, args)
        funcs = [f for f in found if isinstance(f, Func)]
        if parts[-1] in library.FUNCTIONS and (len(parts) == 1 or parts[0] in ("metal", "precise", "fast")):
            best = self.resolve(funcs, args, node, quiet=True) if funcs else None
            # a user overload hides the library function only when it fits better
            if not best or best[0] and max(best[0]) > 0 and library.accepts(parts[-1], args):
                return library.FUNCTIONS[parts[-1]](self, args)
            return self.call_user(best[1], args)
        if not funcs: self.fail(f"use of undeclared function '{'::'.join(parts)}'")
        return self.call_user(self.resolve(funcs, args, node)[1], args)

    def rank(self, v, p):
        """Cost of passing v to parameter p, or None when it cannot be passed."""
        t = p.type
        if p.ref and p.space in ("constant", "device"):
            return 0 if v.type is t and (v.space == p.space if v.mem else p.space == "constant") else None
        if p.ref and not p.const: return 0 if v.type is t and v.lv and not v.mem else None
        if v.type is INIT: return 1 if t.kind in ("struct", "array", "vec") else None
        if v.type is NULLPTR: return 1 if t.kind == "pointer" else None
        if v.type is t: return 0
        if v.type.kind == "array" and t.kind == "pointer": return 1 if v.type.elem is t.to and v.mem and v.space == t.space else None
        if v.type.kind in ("pointer", "texture", "sampler", "struct", "array", "lambda") or t.kind in ("pointer", "texture", "sampler", "struct", "array"): return None
        a, b = plain(v.type), plain(t)
        if t.kind == "enum": return None
        if a is b: return 1
        if a.kind == b.kind == "scalar":
            return 1 if (a.rank < 3 and b is INT) or (a is HALF and b is FLOAT) else 2
        return 3 if b.kind == "vec" and a.kind == "scalar" else None

    def resolve(self, funcs, args, node, quiet=False):
        fits = []
        for f in funcs:
            if f.template is not None:
                f = self.deduce(f, args, node.c)
                if not f: continue
            elif node.c: continue
            if len(args) > len(f.params) or any(p.init is None for p in f.params[len(args):]): continue
            ranks = [self.rank(v, p) for v, p in zip(args, f.params)]
            if None not in ranks: fits.append((ranks, f))
        if not fits:
            if quiet: return None
            self.fail(f"no matching function for call to '{'::'.join(node.a)}({', '.join(v.type.name for v in args)})'")
        fits.sort(key=lambda x: sum(x[0]))
        best = fits[0]
        for other in fits[1:]:
            if not all(a <= b for a, b in zip(best[0], other[0])) or best[0] == other[0]:
                if other[1].signature() == best[1].signature(): continue
                self.fail(f"call to '{'::'.join(node.a)}' is ambiguous")
        return best

    def deduce(self, f, args, explicit):
        if f.params is None or len(args) > len(f.params): return None
        known = {}
        for (n, _), v in zip(f.template, explicit or []): known[n] = v
        def unify(p, t):
            if p.kind == "param":
                return known.setdefault(p.name, t) is t
            if p.kind == "pointer": return t.kind == "pointer" and p.space == t.space and unify(p.to, t.to)
            return True
        for v, p in zip(args, f.params):
            if not unify(p.type, v.type): return None
        if any(n not in known for n, _ in f.template): return None
        return self.parser.instantiate(f, known)

    def argument(self, v, p):
        """GLSL argument texts for one parameter."""
        if p.type.kind == "struct" and p.type.resources: return [v.parts[f.name].code for f in p.type.fields]
        if p.ref and p.space in ("constant", "device"): return [self.address(v)]
        if p.ref and not p.const: return [v.code]
        if p.type.kind == "sampler": self.fail("samplers cannot be passed to functions")
        if p.type.kind == "texture": return [v.code]
        return [self.convert(v, p.type).code]

    def call_user(self, f, args):
        if f.body is None:
            linked = self.program.externals.get(f.signature())
            if not linked: self.fail(f"undefined function '{f.qualname}', declared at {f.where[0]}:{f.where[1]}")
            inits, f = f.params, linked
        else: inits = f.params
        args = list(args) + [self.expr(p.init) for p in inits[len(args):]]
        loose = tuple(i for i, (v, p) in enumerate(zip(args, f.params)) if p.ref and p.space == "constant" and not v.mem)
        if loose: f = self.program.by_value(f, loose)
        texts = [x for v, p in zip(args, f.params) for x in self.argument(v, p)]
        self.code.use("func", f)
        self.need_type(f.ret)
        return Val(f"{self.program.function_name(f)}({', '.join(texts)})", f.ret, pure=False)

    def call_lambda(self, lam, args):
        name, params, ret, captures = lam.parts
        if len(args) != len(params): self.fail("wrong number of arguments to lambda")
        if self.capture is not None: self.capture |= set(captures)
        texts = [x for v, p in zip(args, params) for x in self.argument(v, p)]
        for c in captures:
            v = self.find([c])
            texts += [x.code for x in v.parts.values()] if v.type.kind == "struct" and v.type.resources else [v.parts[2] if v.mem else v.code]
        return Val(f"{name}({', '.join(texts)})", ret, pure=False)

    # ---- expressions
    def expr(self, node):
        where, self.where = self.where, node.where
        v = getattr(self, "x_" + OPS.get(node.op, node.op))(node)
        self.where = where
        return v

    x_name = name
    x_call = call

    def x_num(self, n): return literal(n.a, n.b)
    def x_null(self, n): return Val("0", NULLPTR, const=0)
    def x_paren(self, n): return self.expr(n.a)
    def x_init(self, n): return Val("", INIT, parts=n.a)
    def x_construct(self, n):
        if n.a is VOID:          # (void)x marks a parameter as used
            v = self.expr(n.b.a[0])
            return Val("" if v.pure else v.code, VOID, pure=v.pure)
        return self.construct(n.a, n.b.a)
    def x_member(self, n): return self.member(self.expr(n.a), n.b)
    def x_index(self, n): return self.element(self.expr(n.a), self.expr(n.b))
    def x_comma(self, n):
        a, b = self.expr(n.a), self.value(self.expr(n.b))
        return Val(f"({a.code}, {b.code})", b.type, pure=False)

    def x_sizeof(self, n):
        return literal((n.a if isinstance(n.a, Type) else self.expr(n.a).type).size, ULONG)

    def x_bitcast(self, n):
        v = self.value(self.expr(n.b.a[0]))
        return library.as_type(self, v, n.a)

    def x_method(self, n):
        t = self.expr(n.a)
        if t.type.kind != "texture": self.fail(f"{t.type} has no member function '{n.b}'")
        return library.texture_method(self, t, n.b, n.c)

    def x_ternary(self, n):
        c = self.expr(n.a)
        if c.type.kind == "vec": self.fail("a vector condition needs select()")
        c = self.convert(c, BOOL, True)
        a, b = self.expr(n.b), self.expr(n.c)
        if NULLPTR in (a.type, b.type) or a.type.kind == "pointer":
            t = a.type if b.type is NULLPTR else b.type
            a, b = self.convert(a, t), self.convert(b, t)
            return Val(f"{self.ref(t.to)}({c.code} ? uint64_t({a.code}) : uint64_t({b.code}))", t)
        t = self.common(a, b)
        a, b = self.convert(a, t), self.convert(b, t)
        if t.kind in ("texture", "sampler"): self.fail("resources cannot be selected at run time")
        const = (a if c.const else b).const if c.const is not None else None
        return Val(f"({c.code} ? {a.code} : {b.code})", t, const=const, cexpr=a.cexpr and b.cexpr and c.cexpr, pure=a.pure and b.pure and c.pure)

    def common(self, a, b):
        if a.type is b.type: return a.type
        ta, tb = plain(a.type), plain(b.type)
        if ta is tb: return ta
        if ta.kind == tb.kind == "scalar": return BOOL if ta is tb is BOOL else arithmetic(ta, tb)
        if ta.kind == "vec" and tb.kind == "scalar": return ta
        if tb.kind == "vec" and ta.kind == "scalar": return tb
        self.fail(f"incompatible operand types {a.type} and {b.type}")

    def x_unary(self, n):
        op = n.a
        if op == "&":
            v = self.expr(n.b)
            return Val(self.address(v), pointer(v.type, v.space), pure=v.pure)
        v = self.expr(n.b)
        if op == "*":
            if v.type.kind != "pointer": self.fail(f"cannot dereference {v.type}")
            return self.deref(v)
        if op in ("++", "--"): return self.step(v, op, True)
        t = plain(v.type)
        if t.kind == "pointer" and op == "!": v = self.convert(v, BOOL); t = BOOL
        if op == "!":
            if t.kind == "vec":
                return Val(f"not({self.convert(v, vec(BOOL, t.n), True).code})", vec(BOOL, t.n), pure=v.pure)
            b = self.convert(v, BOOL, True)
            return Val(f"(!{b.code})", BOOL, const=None if b.const is None else int(not b.const), cexpr=b.cexpr, pure=v.pure)
        if t.kind == "scalar":
            t = arithmetic(t, t)
            v = self.convert(v, t)
            if v.lit is not None:
                if op == "-": return literal(-v.lit, t)
                if op == "+": return v
                if t.cls != "f": return literal(~v.lit, t)
        elif t.kind not in ("vec", "mat"): self.fail(f"invalid operand {v.type} to unary '{op}'")
        if op == "~" and t.elem.cls == "f": self.fail(f"invalid operand {v.type} to '~'")
        v = self.convert(v, t)
        return v if op == "+" else Val(f"({op}{v.code})", t, cexpr=v.cexpr, pure=v.pure)

    def step(self, v, op, prefix):
        if not v.lv or plain(v.type).kind != "scalar": self.fail(f"invalid operand to '{op}'")
        if v.type is BOOL: self.fail("cannot increment a bool")
        return Val(f"({op}{v.code})" if prefix else f"({v.code}{op})", v.type, pure=False)

    def x_post(self, n): return self.step(self.expr(n.b), n.a, False)

    def x_binary(self, n): return self.binary(n.a, self.expr(n.b), self.expr(n.c))

    def binary(self, op, a, b):
        pure, cexpr = a.pure and b.pure, a.cexpr and b.cexpr
        if "pointer" in (a.type.kind, b.type.kind) or NULLPTR in (a.type, b.type): return self.pointer_math(op, a, b)
        ta, tb = plain(a.type), plain(b.type)
        for t in (ta, tb):
            if t.kind not in ("scalar", "vec", "mat"): self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
        if op in ("&&", "||"):
            n = max(ta.n, tb.n)
            a, b = self.convert(a, vec(BOOL, ta.n), True), self.convert(b, vec(BOOL, tb.n), True)
            if n > 1:
                a, b = self.convert(a, vec(BOOL, n)), self.convert(b, vec(BOOL, n))
                return Val(f"bvec{n}(uvec{n}({a.code}) {op[0]} uvec{n}({b.code}))", vec(BOOL, n), pure=pure)
            const = fold(op, a.const, b.const) if a.const is not None and b.const is not None else None
            return Val(f"({a.code} {op} {b.code})", BOOL, const=const, cexpr=cexpr, pure=pure)
        if "mat" in (ta.kind, tb.kind): return self.matrix_math(op, a, b, ta, tb)
        shift = op in ("<<", ">>")
        if ta.kind == tb.kind == "scalar":
            t = BOOL if ta is tb is BOOL and op in ("==", "!=") else arithmetic(ta, ta if shift else tb)
            t2 = arithmetic(tb, tb) if shift else t
        else:
            if ta.kind == tb.kind and ta is not tb and not (shift and ta.n == tb.n): self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
            t = ta if ta.kind == "vec" else tb
            t2 = vec(tb.elem, t.n) if shift else t
        if op in "%&|^<<>>" and op not in "<>" and t.elem.cls == "f": self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
        a, b = self.convert(a, t), self.convert(b, t2)
        if op in COMPARE:
            if t.n == 1:
                const = fold(op, a.const, b.const) if a.const is not None and b.const is not None else None
                return Val(f"({a.code} {op} {b.code})", BOOL, const=const, cexpr=cexpr, pure=pure)
            return Val(f"{COMPARE[op]}({a.code}, {b.code})", vec(BOOL, t.n), pure=pure)
        if t.elem is BOOL:
            if op not in "&|^": self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
            return Val(f"bvec{t.n}(uvec{t.n}({a.code}) {op} uvec{t.n}({b.code}))", t, pure=pure)
        if a.const is not None and b.const is not None and t.n == 1 and t.cls in "iu":
            r = fold(op, a.const, b.const)
            if r is not None: return literal(r, t)
        if shift:
            # Metal takes the count modulo the width of the type; GLSL leaves larger counts undefined
            count = b.code if b.const is not None else f"({b.code} & {self.convert(literal(t.elem.size * 8 - 1, INT), t2).code})"
            return Val(f"({a.code} {op} {count})", t, pure=pure)
        if op == "%" and t.elem.cls == "i":
            # C's remainder truncates; GLSL's % on signed operands becomes OpSMod
            return Val(f"{self.helper('crem', t)}({a.code}, {b.code})", t, pure=pure)
        return Val(f"({a.code} {op} {b.code})", t, cexpr=cexpr, pure=pure)

    def matrix_math(self, op, a, b, ta, tb):
        pure, cexpr = a.pure and b.pure, a.cexpr and b.cexpr
        if op not in ("+", "-", "*", "/"): self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
        e = (ta if ta.kind == "mat" else tb).elem
        if "scalar" in (ta.kind, tb.kind) and op in "*/" and not (op == "/" and tb.kind == "mat"):
            t = ta if ta.kind == "mat" else tb
            a, b = (self.convert(v, e) if k.kind == "scalar" else self.value(v) for v, k in ((a, ta), (b, tb)))
        elif op in "+-" and ta is tb: t = ta
        elif op == "*" and ta.kind == "mat" and tb.kind == "vec" and ta.cols == tb.n and tb.elem is e: t = vec(e, ta.rows)
        elif op == "*" and tb.kind == "mat" and ta.kind == "vec" and tb.rows == ta.n and ta.elem is e: t = vec(e, tb.cols)
        elif op == "*" and ta.kind == tb.kind == "mat" and ta.cols == tb.rows and ta.elem is tb.elem: t = mat(e, tb.cols, ta.rows)
        else: self.fail(f"invalid operands to '{op}': {a.type} and {b.type}")
        return Val(f"({self.load(a)} {op} {self.load(b)})", t, cexpr=cexpr, pure=pure)

    def pointer_math(self, op, a, b):
        pure = a.pure and b.pure
        if op in ("&&", "||"): return self.binary(op, *(self.convert(v, BOOL) if v.type.kind == "pointer" else v for v in (a, b)))
        if op in ("==", "!="):
            a, b = (f"uint64_t({v.code})" if v.type.kind == "pointer" else "0ul" for v in (a, b))
            return Val(f"({a} {op} {b})", BOOL, pure=pure)
        if op == "+" and b.type.kind == "pointer": a, b = b, a
        if op in ("+", "-") and a.type.kind == "pointer" and plain(b.type).kind == "scalar":
            i = self.index_value(b)
            step = scaled(i, a.type.to.size)
            return Val(f"{self.ref(a.type.to)}(uint64_t({a.code}) {op} {step})", a.type, pure=pure)
        self.fail(f"invalid pointer operands to '{op}': {a.type} and {b.type}")

    def x_assign(self, n):
        op, target = n.a, self.expr(n.b)
        t = target.type
        if not target.lv or target.space == "constant": self.fail("expression is not assignable")
        v = self.expr(n.c) if n.c.op != "init" else self.construct(t, n.c.a)
        if op != "=":
            ta, tb = plain(t), plain(v.type)
            op = op[:-1]
            simple = (ta.kind in ("vec", "scalar") and ta.elem is not BOOL and (ta.kind == "vec" or ta.rank >= 3) and op in ("+", "-", "*", "/")
                      and (tb is ta or tb.kind == "scalar" and (ta.kind == "vec" or arithmetic(ta, tb) is ta)) and same_memory_or_value(target))
            if simple:
                return Val(f"({target.code} {op}= {self.convert(v, ta if tb is ta else ta.elem).code})", t, pure=False)
            if not target.pure: self.fail("compound assignment through an address with side effects is not supported")
            v = self.binary(op, target, v)
            if ta.kind == "scalar" and v.type.kind != "scalar": self.fail(f"cannot assign {v.type} to {t}")
            v = self.convert(v, t, True)
        return self.store(target, v)

    def store(self, target, v):
        t = target.type
        v = self.convert(v, t)
        if not target.mem or same_memory(t): return Val(f"({target.code} = {v.code})", t, pure=False)
        if t is BOOL: return Val(f"(({target.code} = uint8_t({v.code})) != uint8_t(0))", t, pure=False)
        if t.kind == "vec":
            if t.elem is BOOL: return Val(f"notEqual({target.code}{'.xyz' if t.n == 3 and not t.packed else ''} = u8vec{t.n}({v.code}), u8vec{t.n}(0))", t, pure=False)
            return Val(f"({target.code}.xyz = {v.code})", t, pure=False)
        if t.kind == "struct" or t.kind == "array" or t.kind == "mat":
            if not target.pure: self.fail("storing an aggregate through an address with side effects is not supported")
            if not self.statement_level: self.fail("aggregate stores to buffers must be statements")
            tmp = self.unique("whole")
            self.put(f"{self.glsl(t, tmp)} = {v.code};")
            self.scatter(target, Val(tmp, t, True))
            return Val("", VOID)
        self.fail(f"cannot store a value of type {t}")

    def scatter(self, target, v):
        t = target.type
        if t.kind == "struct": pairs = [(self.member(target, f.name), self.member(v, f.name)) for f in t.fields]
        elif t.kind in ("array", "mat"):
            pairs = [(self.element(target, literal(i, INT)), self.element(v, literal(i, INT))) for i in range(t.n if t.kind == "array" else t.cols)]
        else: return self.put(self.store(target, v).code + ";")
        for a, b in pairs: self.scatter(a, b)

    def x_lambda(self, n):
        self.fail("a lambda can only initialize an 'auto' variable")

    statement_level = False

    # ---- statements
    def block(self, items):
        self.env.append({})
        for s in items: self.statement(s)
        self.env.pop()

    def braces(self, head, body, tail="}"):
        self.put(head + " {")
        self.depth += 1
        self.block(body if isinstance(body, list) else [body])
        self.depth -= 1
        self.lines.append("  " * self.depth + tail)
        self.last = None

    def statement(self, s):
        self.where = s.where
        getattr(self, "s_" + s.op)(s)

    def s_block(self, s):
        if s.a: self.braces("", s.a)

    def s_expr(self, s):
        self.statement_level = s.a.op == "assign"
        v = self.expr(s.a)
        self.statement_level = False
        if v.code: self.put(v.code + ";")

    def s_if(self, s):
        if s.d:
            self.put("{"); self.depth += 1; self.env.append({})
            self.statement(s.d)
        cond = self.expr(s.a)
        if cond.type.kind == "vec": self.fail("a vector cannot be used as a condition")
        cond = self.convert(cond, BOOL, True)
        # branches ruled out at translation time still have to be valid, so they are emitted
        self.braces(f"if ({cond.code})", s.b, "} else {" if s.c else "}")
        if s.c:
            self.depth += 1
            self.block([s.c])
            self.depth -= 1
            self.lines.append("  " * self.depth + "}")
            self.last = None
        if s.d: self.env.pop(); self.depth -= 1; self.lines.append("  " * self.depth + "}"); self.last = None

    def condition(self, node):
        return self.convert(self.expr(node), BOOL, True).code if node else "true"

    def s_for(self, s):
        self.put("{"); self.depth += 1; self.env.append({})
        if s.a: self.statement(s.a)
        cond, step = self.condition(s.b), self.expr(s.c).code if s.c else ""
        self.braces(f"for (; {cond}; {step})", s.d)
        self.env.pop(); self.depth -= 1
        self.lines.append("  " * self.depth + "}")

    def s_while(self, s): self.braces(f"while ({self.condition(s.a)})", s.b)

    def s_do(self, s):
        self.braces("do", s.a, "")
        self.lines.pop()
        self.where = s.b.where
        self.put(f"}} while ({self.condition(s.b)});")

    def s_switch(self, s):
        v = self.value(self.expr(s.a))
        t = UINT if plain(v.type) is UINT else INT
        self.put(f"switch ({self.convert(v, t, True).code}) {{")
        self.depth += 1; self.env.append({})
        for k in s.b:
            self.where = k.where
            if k.op == "case":
                c = self.expr(k.a)
                if c.const is None: self.fail("case label is not a constant")
                self.put(f"case {literal(c.const, t).code}:")
            elif k.op == "default": self.put("default:")
            else: self.statement(k)
        if s.b and s.b[-1].op in ("case", "default"): self.put("break;")
        self.env.pop(); self.depth -= 1
        self.put("}")

    def s_break(self, s): self.put("break;")
    def s_continue(self, s): self.put("continue;")

    def s_return(self, s):
        if s.a is None: return self.put("return;")
        if self.ret is None:        # a lambda without a declared result
            self.ret = self.value(self.expr(s.a)).type
        v = self.construct(self.ret, s.a.a) if s.a.op == "init" else self.expr(s.a)
        if self.ret is VOID: self.put(v.code + ";"); return self.put("return;")
        self.put(f"return {self.convert(v, self.ret).code};")

    def s_decl(self, s):
        for d in s.a:
            self.where = d.where
            self.variable(d)

    def variable(self, d):
        if d.init is not None and d.init.op == "lambda": return self.lambda_(d)
        if d.space == "threadgroup": self.fail("threadgroup variables are not supported")
        if d.type is SAMPLER:
            self.env[-1][d.name] = library.sampler(self, d)
            return
        t, name = d.type, self.unique(d.name)
        init = None
        if d.init is not None:
            if d.init.op == "init" and d.type: init = self.construct(t, d.init.a)
            elif d.init.op == "args": init = self.construct(t, d.init.a)
            else: init = self.expr(d.init)
        if t is None: t = plain(init.type) if not d.ref else init.type
        if d.ref:
            if init is None or init.type is not t: self.fail("reference does not match its initializer")
            if init.mem:
                self.put(f"{self.ref(t)} {name} = {self.address(init)};")
                v = Val(f"{name}.v[0]", t, True, True, (name, 0, []), space=init.space, parts=(None, None, name))
            elif d.space in ("constant", "device"): self.fail("reference to constant data outside a buffer is not supported")
            elif d.const: 
                self.put(f"{self.glsl(t, name)} = {init.code};")
                v = Val(name, t)
            else: self.fail("references to local variables are not supported")
            self.env[-1][d.name] = v
            return
        if t.kind == "pointer":
            v = self.convert(init, t) if init else self.zero(t)
            self.put(f"{self.ref(t.to)} {name} = {v.code};")
            self.env[-1][d.name] = Val(name, t, True)
            return
        if t.kind in ("texture", "struct") and (t.kind == "texture" or t.resources): self.fail("local copies of textures are not supported")
        if init is None and t.kind == "struct" and any(f.init for f in t.fields): init = self.construct(t, [])
        if init is not None: init = self.convert(init, t)
        fixed = "const " if t.kind == "array" and d.const and init and init.cexpr else ""
        self.put(f"{fixed}{self.glsl(t, name)}{' = ' + init.code if init else ''};")
        known = init and d.const and init.const is not None
        self.env[-1][d.name] = Val(name, t, not d.const, const=init.const if known else None, lit=init.const if known else None)

    def lambda_(self, d):
        """A lambda becomes a function; what it captures is passed by reference."""
        node = d.init
        name = f"{self.code.name}_{d.name}"
        saved = self.lines, self.depth, self.last, self.ret, self.capture
        self.lines, self.depth, self.last, self.ret, self.capture = [], 1, None, node.c, set()
        outer = {k: v for scope in self.env for k, v in scope.items()}
        self.env.append({})
        texts = [self.parameter(p) for p in node.a]
        mine = set(self.env[-1])
        for s in node.b: self.statement(s)
        self.env.pop()
        captures = sorted(c for c in self.capture if c in outer and c not in mine)
        for c in captures:
            v = outer[c]
            if v.type.kind == "struct" and v.type.resources: texts += [f"{x.type.glsl} {x.code}" for x in v.parts.values()]
            elif v.type.kind == "texture": texts.append(f"{v.type.glsl} {v.code}")
            elif v.mem: texts.append(f"{self.ref(v.type)} {v.parts[2]}")
            elif v.type is LAMBDA or v.type is SAMPLER: continue
            else: texts.append(f"{'inout ' if v.lv else ''}{self.glsl(v.type, v.code)}")
        captures = [c for c in captures if outer[c].type not in (LAMBDA, SAMPLER)]
        ret = self.ret or VOID
        text = f"{self.glsl(ret)} {name}({', '.join(texts)}) {{\n" + "\n".join(self.lines) + "\n}\n"
        self.lines, self.depth, self.last, self.ret, self.capture = saved
        self.code.text += text
        self.env[-1][d.name] = Val(name, LAMBDA, parts=(name, node.a, ret, captures))

    # ---- functions
    def parameter(self, p):
        """Declare a parameter; returns its GLSL text."""
        t, scope = p.type, self.env[-1]
        name = self.unique(p.name or "unused")
        if t.kind == "struct" and t.resources:
            parts = {f.name: Val(f"{name}_{f.name}", f.type) for f in t.fields}
            scope[p.name] = Val("", t, parts=parts)
            return ", ".join(f"{f.type.glsl} {name}_{f.name}" for f in t.fields)
        if p.ref and p.space in ("constant", "device"):
            scope[p.name] = Val(f"{name}.v[0]", t, True, True, (name, 0, []), space=p.space, parts=(None, None, name))
            return f"{self.ref(t)} {name}"
        if t.kind == "sampler": self.fail("samplers cannot be passed to functions")
        if t.kind == "array": self.fail("array parameters are not supported")
        scope[p.name] = Val(name, t, t.kind != "texture" and not (p.const and p.ref))
        if t.kind == "texture": return f"{t.glsl} {name}"
        return f"{'inout ' if p.ref and not p.const else ''}{self.glsl(t, name)}"

    def run(self):
        f = self.func
        body = f.tu.parse_body(f)
        self.parser.scope = f.body_scope
        params = [self.parameter(p) for p in f.params]
        self.block(body)
        self.where = f.where
        self.code.text += f"{self.glsl(f.ret)} {self.code.name}({', '.join(params)}) {{\n" + "\n".join(self.lines) + "\n}\n"
        return self.code


OPS = {"?": "ternary", "un": "unary", "bin": "binary"}


def same_memory_or_value(v):
    return not v.mem or same_memory(v.type)


def scaled(i, size):
    """A byte offset for an index, sign-extended for signed indices."""
    if i.const is not None and i.const >= 0: return f"{i.const * size}ul"
    wide = f"uint64_t({i.code})" if plain(i.type) is UINT else f"uint64_t(int64_t({i.code}))"
    return f"{wide} * {size}ul"


def ref_name(t):
    if t.kind == "struct": return f"R{t.glsl}"
    return "R_" + "".join(c if c.isalnum() else "_" for c in t.name)


def tag(text): return f"{zlib.crc32(text.encode()):08x}"
