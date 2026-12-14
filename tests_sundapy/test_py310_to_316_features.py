import sys
import sysconfig
import os
import math
import itertools
import functools
import warnings
import typing
import string
import string.templatelib as templatelib
import annotationlib
import compression
from compression import zstd


def test_with_variadic_and_3arg_exit():
    log = []

    class VarCtx:
        def __enter__(self):
            log.append("var_enter")
            return 101

        def __exit__(self, *args):
            log.append(("var_exit", len(args), args[0] is not None))
            return True

    with VarCtx() as v:
        assert v == 101
        raise ValueError("suppressed by varargs")

    class ThreeCtx:
        def __enter__(self):
            return 202

        def __exit__(self, exc_type, exc_val, exc_tb):
            log.append(("three_exit", exc_type is None))
            return False

    with ThreeCtx() as v2:
        assert v2 == 202

    assert log[0] == "var_enter"
    assert log[1][0] == "var_exit" and log[1][1] == 3 and log[1][2] is True
    assert log[2] == ("three_exit", True)


class Pt:
    __match_args__ = ("x", "y")

    def __init__(self, x, y):
        self.x = x
        self.y = y


def test_pep634_patterns():
    def match_seq(seq):
        match seq:
            case [first, *mid, last]:
                return ("bookend", first, mid, last)
            case [only, *rest]:
                return ("head", only, rest)
            case _:
                return ("other",)

    assert match_seq([1, 2, 3, 4]) == ("bookend", 1, [2, 3], 4)
    assert match_seq([10, 20]) == ("bookend", 10, [], 20)
    assert match_seq([99]) == ("head", 99, [])

    def match_map(m):
        match m:
            case {"kind": k, **rest}:
                return (k, rest)
            case _:
                return None

    res_m = match_map({"kind": "point", "x": 3, "y": 4})
    assert res_m[0] == "point"
    assert res_m[1] == {"x": 3, "y": 4}

    def match_cls(obj):
        match obj:
            case Pt(x=0, y=vy):
                return ("axis", vy)
            case Pt(vx, vy):
                return ("pos", vx, vy)
            case _:
                return ("none",)

    assert match_cls(Pt(0, 7)) == ("axis", 7)
    assert match_cls(Pt(5, 9)) == ("pos", 5, 9)


def test_pep654_except_star():
    eg = ExceptionGroup("batch", [ValueError("v1"), KeyError("k1"), ValueError("v2")])
    assert eg.message == "batch"
    assert len(eg.exceptions) == 3

    sub_v = eg.subgroup(lambda e: isinstance(e, ValueError))
    assert sub_v is not None and len(sub_v.exceptions) == 2

    matched_s, rest_s = eg.split(lambda e: isinstance(e, KeyError))
    assert matched_s is not None and len(matched_s.exceptions) == 1
    assert rest_s is not None and len(rest_s.exceptions) == 2

    caught_vals = []
    caught_keys = []
    try:
        raise ExceptionGroup("multi", [ValueError("bad_v"), KeyError("bad_k")])
    except* ValueError as vg:
        for e in vg.exceptions:
            caught_vals.append(str(e))
    except* KeyError as kg:
        for e in kg.exceptions:
            caught_keys.append(str(e))
    assert len(caught_vals) == 1 and "bad_v" in caught_vals[0]
    assert len(caught_keys) == 1 and "bad_k" in caught_keys[0]

    unhandled_escaped = False
    try:
        try:
            raise ExceptionGroup("partial", [ValueError("v"), TypeError("t")])
        except* ValueError as vg2:
            assert len(vg2.exceptions) == 1
    except ExceptionGroup as rem:
        unhandled_escaped = len(rem.exceptions) == 1
    assert unhandled_escaped


type BoxedList[T] = list[T]
type NumOrStr = int | str


def id(val):
    return ("user_id", val)


def test_pep695_and_id_shadowing():
    assert BoxedList.__name__ == "BoxedList"
    assert len(BoxedList.__type_params__) == 1
    assert NumOrStr.__name__ == "NumOrStr"
    assert id(42) == ("user_id", 42)
    ta = typing.TypeAliasType("Pair", "tuple[int, int]")
    assert ta.__name__ == "Pair"
    assert ta.__value__ == "tuple[int, int]"


def test_pep750_template_strings():
    name = "SundaPy"
    val = 3.14159
    tmpl = t"hi {name!r}, v={val:.2f}!"
    assert tmpl.strings == ("hi ", ", v=", "!")
    assert len(tmpl.interpolations) == 2
    assert tmpl.interpolations[0].value == "SundaPy"
    assert tmpl.interpolations[0].expression == "name"
    assert tmpl.interpolations[0].conversion == "r"
    assert tmpl.interpolations[1].format_spec == ".2f"
    assert tmpl.values == ("SundaPy", 3.14159)

    raw_tmpl = rt"path\n{name}"
    assert raw_tmpl.strings == ("path\\n", "")
    assert raw_tmpl.values == ("SundaPy",)

    ip = templatelib.Interpolation(99, "x", None, "d")
    manual = templatelib.Template("a=", ip, ";")
    assert manual.strings == ("a=", ";")
    assert manual.values == (99,)


def typed_fn(a: int, b: str) -> bool:
    return a > 0 and len(b) > 0


class AnnotatedBox:
    count: int
    label: str


def test_pep649_annotations():
    fn_anns = typed_fn.__annotations__
    assert "a" in fn_anns and "b" in fn_anns and "return" in fn_anns
    cls_anns = AnnotatedBox.__annotations__
    assert "count" in cls_anns and "label" in cls_anns

    got_val = annotationlib.get_annotations(typed_fn, format=annotationlib.Format.VALUE)
    got_str = annotationlib.get_annotations(AnnotatedBox, format=annotationlib.Format.STRING)
    assert "a" in got_val
    assert "count" in got_str
    assert annotationlib.Format.VALUE == 1
    assert annotationlib.Format.FORWARDREF == 3
    assert annotationlib.Format.STRING == 4


class Vec:
    def __init__(self, x, y):
        self.x = x
        self.y = y

    def __add__(self, other):
        return Vec(self.x + other.x, self.y + other.y)

    def __radd__(self, other):
        return Vec(self.x + other, self.y + other)

    def __sub__(self, other):
        return Vec(self.x - other.x, self.y - other.y)

    def __mul__(self, k):
        return Vec(self.x * k, self.y * k)

    def __truediv__(self, k):
        return Vec(self.x / k, self.y / k)

    def __matmul__(self, other):
        return self.x * other.x + self.y * other.y

    def __imatmul__(self, other):
        self.x = self.x * other.x
        self.y = self.y * other.y
        return self

    def __eq__(self, other):
        return self.x == other.x and self.y == other.y

    def __lt__(self, other):
        return (self.x + self.y) < (other.x + other.y)

    def __len__(self):
        return 2

    def __getitem__(self, idx):
        return self.x if idx == 0 else self.y

    def __setitem__(self, idx, val):
        if idx == 0:
            self.x = val
        else:
            self.y = val

    def __contains__(self, val):
        return val == self.x or val == self.y

    def __call__(self, scale):
        return (self.x * scale, self.y * scale)

    def __str__(self):
        return f"Vec({self.x},{self.y})"

    def __repr__(self):
        return f"Vec({self.x},{self.y})"


def test_matmul_and_user_dunders():
    v1 = Vec(2, 3)
    v2 = Vec(4, 5)
    assert (v1 + v2) == Vec(6, 8)
    assert (10 + v1) == Vec(12, 13)
    assert (v2 - v1) == Vec(2, 2)
    assert (v1 * 3) == Vec(6, 9)
    assert (Vec(8, 10) / 2) == Vec(4.0, 5.0)
    assert (v1 @ v2) == 23
    assert v1 < v2
    assert len(v1) == 2
    assert v1[0] == 2 and v1[1] == 3
    v1[0] = 7
    assert v1[0] == 7
    assert 7 in v1 and not (99 in v1)
    assert v1(2) == (14, 6)
    assert str(v2) == "Vec(4,5)"
    assert repr(v2) == "Vec(4,5)"

    v3 = Vec(3, 4)
    v3 @= Vec(2, 5)
    assert v3 == Vec(6, 20)

    a = [[1, 2], [3, 4]]
    b = [[5, 6], [7, 8]]
    assert (a @ b) == [[19, 22], [43, 50]]


class BaseA:
    def who(self):
        return ["A"]


class MixinB(BaseA):
    def who(self):
        return ["B"] + super().who()


class MixinC(BaseA):
    def who(self):
        return ["C"] + super().who()


class DiamondD(MixinB, MixinC):
    def who(self):
        return ["D"] + super().who()


def test_multiple_inheritance_and_mro():
    d = DiamondD()
    assert isinstance(d, DiamondD)
    assert isinstance(d, MixinB)
    assert isinstance(d, MixinC)
    assert isinstance(d, BaseA)
    assert d.who() == ["D", "B", "C", "A"]


def test_generators_and_yield_from():
    def inner():
        yield 10
        yield 20

    def outer():
        yield 1
        yield from inner()
        yield 99

    g = outer()
    assert next(g) == 1
    assert next(g) == 10
    assert list(g) == [20, 99]
    assert next(g, "done") == "done"

    def echo():
        x = yield "ready"
        yield x * 2

    eg = echo()
    assert next(eg) == "ready"
    assert eg.send(21) == 42

    closed_flag = [False]

    def cleanup_gen():
        try:
            yield 7
            yield 8
        finally:
            closed_flag[0] = True

    assert list(cleanup_gen()) == [7, 8]
    assert closed_flag[0] is True

    cg = cleanup_gen()
    assert next(cg) == 7
    cg.close()
    assert next(cg, "closed") == "closed"


def test_stdlib_310_to_316():
    assert list(itertools.pairwise([1, 2, 3, 4])) == [(1, 2), (2, 3), (3, 4)]
    assert list(itertools.batched([1, 2, 3, 4, 5], 2)) == [(1, 2), (3, 4), (5,)]
    assert math.sumprod([2, 3, 4], [10, 20, 30]) == 200
    assert math.fma(2.5, 4.0, 1.5) == 11.5
    assert os.process_cpu_count() >= 1

    @functools.cache
    def sq(n):
        return n * n

    assert sq(9) == 81 and sq(9) == 81

    @warnings.deprecated("use new_fn")
    def old_fn(x):
        return x + 1

    with warnings.catch_warnings(record=True) as wrec:
        assert old_fn(5) == 6
        assert len(wrec) >= 1

    assert sys.version_info[0] == 3 and sys.version_info[1] >= 10
    assert sys.hexversion >= 0x030A00F0
    assert sys.implementation["name"] == "cpython"
    assert isinstance(sys._is_gil_enabled(), bool)
    assert sysconfig.get_python_version().startswith("3.")

    raw_bytes = b"SundaPy Zstandard roundtrip payload 1234567890"
    compressed = zstd.compress(raw_bytes)
    assert compression.decompress(compressed, "zstd") == raw_bytes
    assert zstd.decompress(compressed) == raw_bytes


def main():
    test_with_variadic_and_3arg_exit()
    print("[OK] 1. with *args / 3-arg __exit__")
    test_pep634_patterns()
    print("[OK] 2. PEP 634 starred/mapping/class patterns")
    test_pep654_except_star()
    print("[OK] 3. PEP 654 except* & ExceptionGroup")
    test_pep695_and_id_shadowing()
    print("[OK] 4. PEP 695 TypeAliasType & def id")
    test_pep750_template_strings()
    print("[OK] 5. PEP 750 t-strings & string.templatelib")
    test_pep649_annotations()
    print("[OK] 6. PEP 649 __annotations__ & annotationlib")
    test_matmul_and_user_dunders()
    print("[OK] 7. @ / @= matmul & user operator dunders")
    test_multiple_inheritance_and_mro()
    print("[OK] 8. Multiple inheritance & C3 MRO")
    test_generators_and_yield_from()
    print("[OK] 9. Generators, yield from, next/send/close")
    test_stdlib_310_to_316()
    print("[OK] 10. Stdlib 3.10-3.16")
    print("ALL PYTHON 3.10-3.16 FEATURES PASSED!")


main()
