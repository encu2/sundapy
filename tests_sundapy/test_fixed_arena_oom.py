def test_oom_cases():
    # 1. List comprehension OOM inside tiny fixed_arena
    caught_comp = False
    try:
        with fixed_arena(64):
            _xs = [i for i in range(100)]
    except MemoryError:
        caught_comp = True
    assert caught_comp, "list comprehension OOM not caught as MemoryError"

    # 2. [0] * N OOM inside fixed_arena
    caught_mul = False
    try:
        with fixed_arena(64):
            _arr = [0] * 100
    except MemoryError:
        caught_mul = True
    assert caught_mul, "[0] * N OOM not caught as MemoryError"

    # 3. f-string OOM inside fixed_arena
    caught_fstr = False
    x = "abcdef0123456789abcdef0123456789"
    try:
        with fixed_arena(32):
            _s = f"{x}_{x}_{x}_{x}"
    except MemoryError:
        caught_fstr = True
    assert caught_fstr, "f-string OOM not caught as MemoryError"

    # 4. Builtin list(range(...)) / dict / set / tuple OOM inside fixed_arena
    caught_builtin = False
    try:
        with fixed_arena(64):
            _bl = list(range(100))
    except MemoryError:
        caught_builtin = True
    assert caught_builtin, "list(range(100)) OOM not caught as MemoryError"

    # 5. Set union operator | OOM inside fixed_arena
    s1 = {1, 2, 3, 4, 5, 6, 7, 8}
    s2 = {9, 10, 11, 12, 13, 14, 15, 16}
    caught_setop = False
    try:
        with fixed_arena(32):
            _u = s1 | s2
    except MemoryError:
        caught_setop = True
    assert caught_setop, "set | OOM not caught as MemoryError"

    # 6. Caught via Exception base class
    caught_exc = False
    try:
        with fixed_arena(32):
            _t = tuple(range(50))
    except Exception:
        caught_exc = True
    assert caught_exc, "MemoryError should match except Exception"

    # 7. Outer allocator works normally after multiple caught MemoryErrors
    outer = [10, 20, 30, 40]
    assert len(outer) == 4

    # 8. Runtime size N (both stack path and >65536 page_allocator fallback)
    n_small = 1024
    with fixed_arena(n_small) as fa_small:
        assert fa_small.query_capacity() == 1024
        ok_xs = [1, 2, 3]
        assert len(ok_xs) == 3

    n_large = 131072
    with fixed_arena(n_large) as fa_large:
        assert fa_large.query_capacity() == 131072
        big_xs = [0] * 1000
        assert len(big_xs) == 1000

    # 9. Negative runtime size raises ValueError
    n_neg = -10
    caught_val = False
    try:
        with fixed_arena(n_neg):
            pass
    except ValueError:
        caught_val = True
    assert caught_val, "negative fixed_arena size should raise ValueError"

    # 10. Allocation inside fixed_arena(4096) succeeds with zero heap calls
    with fixed_arena(4096) as fa:
        xs = [1, 2, 3, 4, 5]
        s = f"ok_{xs[0]}_{xs[4]}"
        assert s == "ok_1_5"
        assert fa.remaining() < 4096

    # 11. Literals: list / dict / set / tuple OOM -> MemoryError
    c_list = False
    try:
        with fixed_arena(32):
            _ll = [1, 2, 3, 4, 5, 6, 7, 8]
    except MemoryError:
        c_list = True
    assert c_list, "list literal OOM not caught as MemoryError"

    c_dict = False
    try:
        with fixed_arena(32):
            _dl = {"a": 1, "b": 2, "c": 3}
    except MemoryError:
        c_dict = True
    assert c_dict, "dict literal OOM not caught as MemoryError"

    c_set = False
    try:
        with fixed_arena(32):
            _sl = {1, 2, 3, 4, 5, 6, 7, 8}
    except MemoryError:
        c_set = True
    assert c_set, "set literal OOM not caught as MemoryError"

    c_tup = False
    try:
        with fixed_arena(32):
            _tl = (1, 2, 3, 4, 5, 6, 7, 8)
    except MemoryError:
        c_tup = True
    assert c_tup, "tuple literal OOM not caught as MemoryError"

    # 12. Dict/set comprehensions OOM -> MemoryError
    c_scomp = False
    try:
        with fixed_arena(64):
            _sc = {i for i in range(50)}
    except MemoryError:
        c_scomp = True
    assert c_scomp, "set comp OOM not caught as MemoryError"

    c_dcomp = False
    try:
        with fixed_arena(64):
            _dc = {i: i for i in range(50)}
    except MemoryError:
        c_dcomp = True
    assert c_dcomp, "dict comp OOM not caught as MemoryError"

    # 13. str(dict), repr(dict), f"{dict}", str + str, str * N, list + list
    sample_dict = {"alpha": 1, "beta": 2, "gamma": 3, "delta": 4}
    c_str = False
    try:
        with fixed_arena(16):
            _sd = str(sample_dict)
    except MemoryError:
        c_str = True
    assert c_str, "str(dict) OOM not caught as MemoryError"

    c_repr = False
    try:
        with fixed_arena(16):
            _rd = repr(sample_dict)
    except MemoryError:
        c_repr = True
    assert c_repr, "repr(dict) OOM not caught as MemoryError"

    c_fdict = False
    try:
        with fixed_arena(16):
            _fd = f"d={sample_dict}"
    except MemoryError:
        c_fdict = True
    assert c_fdict, "f-string(dict) OOM not caught as MemoryError"

    c_str_add = False
    sa = "0123456789abcdef0123456789abcdef"
    try:
        with fixed_arena(32):
            _sadd = sa + sa
    except MemoryError:
        c_str_add = True
    assert c_str_add, "str + str OOM not caught as MemoryError"

    c_str_mul = False
    try:
        with fixed_arena(32):
            _smul = "abcd" * 50
    except MemoryError:
        c_str_mul = True
    assert c_str_mul, "str * N OOM not caught as MemoryError"

    c_list_add = False
    la = [1, 2, 3, 4, 5, 6]
    try:
        with fixed_arena(32):
            _ladd = la + la
    except MemoryError:
        c_list_add = True
    assert c_list_add, "list + list OOM not caught as MemoryError"

    # 14. divmod, matmul (@), bitwise (&, ^)
    c_divmod = False
    try:
        with fixed_arena(16):
            _dm = divmod(10, 3)
    except MemoryError:
        c_divmod = True
    assert c_divmod, "divmod OOM not caught as MemoryError"

    m1 = [[1, 2], [3, 4]]
    m2 = [[5, 6], [7, 8]]
    c_matmul = False
    try:
        with fixed_arena(32):
            _mm = m1 @ m2
    except MemoryError:
        c_matmul = True
    assert c_matmul, "matmul OOM not caught as MemoryError"

    c_bitand = False
    try:
        with fixed_arena(32):
            _ba = s1 & s1
    except MemoryError:
        c_bitand = True
    assert c_bitand, "set & OOM not caught as MemoryError"

    c_bitxor = False
    try:
        with fixed_arena(32):
            _bx = s1 ^ s2
    except MemoryError:
        c_bitxor = True
    assert c_bitxor, "set ^ OOM not caught as MemoryError"

    # 15. Mutating outer list inside fixed_arena uses owning allocator safely
    outer_mut = [1, 2, 3]
    with fixed_arena(64):
        outer_mut.append(4)
        outer_mut.append(5)
        outer_mut.append(6)
        outer_mut.append(7)
        outer_mut.append(8)
    assert len(outer_mut) == 8 and outer_mut[7] == 8

    print("ALL FIXED ARENA OOM TESTS PASSED")


test_oom_cases()
