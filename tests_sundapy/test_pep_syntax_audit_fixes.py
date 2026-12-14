# Test suite verifying syntax and transpiler audit fixes

def dummy_bare():
    return

def test_lambda_multiarg():
    f = lambda a, b, c: a * b + c
    assert f(2, 3, 4) == 10

def test_raw_fstrings():
    v = 42
    s1 = rf"value={v}\n"
    s2 = fr"value={v}\t"
    s3 = rf"""multi {v}"""
    assert len(s1) == 10
    assert "42" in s1
    assert "42" in s2
    assert "42" in s3

def test_comprehension_or():
    res = [x for x in [1, 2] or [3] if True or False]
    assert res == [1, 2]

def test_nested_comp_unpacking():
    res1 = [a + b for (a, b) in [(1, 2), (3, 4)]]
    assert res1 == [3, 7]

def test_soft_keywords():
    match = 123
    case = 456
    assert match + case == 579
    x = 2
    matched = False
    match x:
        case 1:
            matched = False
        case 2:
            matched = True
        case _:
            matched = False
    assert matched

def test_contextual_const():
    const = "allowed identifier"
    assert const == "allowed identifier"

def test_slice_assignment():
    lst = [1, 2, 3, 4, 5]
    lst[:] = [9, 8, 7]
    assert lst == [9, 8, 7]
    try:
        lst[:] = [1, 2]
        lst[0] = 5
    except Exception:
        pass
    assert lst == [5, 2]

def test_bare_return():
    assert dummy_bare() is None

def test_unparenthesized_tuple_for():
    collected = []
    for x in 10, 20, 30:
        collected.append(x)
    assert collected == [10, 20, 30]

def test_dict_unpacking():
    d1 = {"a": 1, "b": 2}
    d2 = {"c": 3, "d": 4}
    merged = {**d1, **d2, "e": 5}
    assert merged["a"] == 1
    assert merged["d"] == 4
    assert merged["e"] == 5

def test_walrus_scope():
    if (walrus_val := 99):
        pass
    assert walrus_val == 99

def test_starred_unpacking():
    l1 = [1, 2]
    l2 = [3, 4]
    unpacked_list = [*l1, 99, *l2]
    assert unpacked_list == [1, 2, 99, 3, 4]

def test_fstring_colon_slice():
    text = "abcdefghij"
    s = f"{text[:5]}"
    assert s == "abcde"

def test_raise_from():
    try:
        try:
            raise ValueError("inner")
        except ValueError as err:
            raise RuntimeError("outer") from err
    except RuntimeError:
        pass

class Holder:
    def __init__(self):
        self.x: int = 10
        self.pair: tuple = 20, 30

def test_attr_annotation_and_tuple():
    h = Holder()
    assert h.x == 10
    assert h.pair == (20, 30)

g_a = 1
g_b = 2

def set_globals():
    global g_a, g_b
    g_a = 10
    g_b = 20

def test_global_multi():
    set_globals()
    assert g_a == 10
    assert g_b == 20

def test_walrus_advanced():
    res = (a := 10) if True else (b := 20)
    assert a == 10
    assert res == 10
    arr = [100, 200]
    item = arr[(idx := 1)]
    assert idx == 1
    assert item == 200

def main():
    test_lambda_multiarg()
    print("1 lambda passed")
    test_raw_fstrings()
    print("2 raw fstrings passed")
    test_comprehension_or()
    print("3 comp or passed")
    test_nested_comp_unpacking()
    print("4 comp unpacking passed")
    test_soft_keywords()
    print("5 soft keywords passed")
    test_contextual_const()
    print("6 const passed")
    test_slice_assignment()
    print("7 slice assign passed")
    test_bare_return()
    print("8 bare return passed")
    test_unparenthesized_tuple_for()
    print("9 tuple for passed")
    test_dict_unpacking()
    print("10 dict unpacking passed")
    test_walrus_scope()
    print("11 walrus passed")
    test_starred_unpacking()
    print("12 starred unpacking passed")
    test_fstring_colon_slice()
    print("13 fstring colon slice passed")
    test_raise_from()
    print("14 raise from passed")
    test_attr_annotation_and_tuple()
    print("15 attr annotation and tuple passed")
    test_global_multi()
    print("16 global multi passed")
    test_walrus_advanced()
    print("17 walrus advanced passed")
    print("ALL AUDIT FIXES VERIFIED SUCCESSFULLY!")

main()
