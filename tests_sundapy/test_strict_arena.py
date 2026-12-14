#strict

def strict_early_return(flag: bool) -> i64:
    with fixed_arena(512) as fa:
        buf: list[i64] = [7] * 8
        if flag:
            return fa.query_capacity() + buf[0]
    return 0


def main() -> void:
    # 1. Dynamic arena in pure #strict mode
    with arena() as a:
        x: i64 = 42
        y: i64 = x * 2
        assert y == 84
        assert a.query_capacity() >= 0
        a.reset()

    # 2. Comptime fixed_arena in pure #strict mode + OOM caught as MemoryError
    caught_strict_oom: bool = false
    n_big: i64 = 100
    try:
        with fixed_arena(64) as fa:
            assert fa.query_capacity() == 64
            _arr: list[i64] = [0] * n_big
            assert _arr[0] == 0
    except MemoryError:
        caught_strict_oom = true
    assert caught_strict_oom

    # 3. Runtime fixed_arena + f-string OOM in pure #strict mode
    n_ok: i64 = 1024
    with fixed_arena(n_ok) as fa2:
        assert fa2.query_capacity() == 1024
        arr: list[i64] = [3] * 10
        assert arr[0] == 3 and arr[9] == 3
        msg: str = f"val={arr[0]}"
        assert len(msg) == 5
        assert fa2.remaining() < 1024
        fa2.reset()
        assert fa2.remaining() == 1024

    # 4. Negative runtime size raises ValueError in #strict mode
    n_neg: i64 = -1
    caught_val: bool = false
    try:
        with fixed_arena(n_neg):
            pass
    except ValueError:
        caught_val = true
    assert caught_val

    # 5. Multi-item with & early return
    with arena(), fixed_arena(256) as fa3:
        assert fa3.remaining() == 256
    assert strict_early_return(true) == 519

    # 6. Loop soak & break/continue/exception unwind in pure #strict mode
    soak_sum: i64 = 0
    for i in range(10000):
        with arena() as sa:
            msg_i: str = f"k={i}"
            soak_sum += len(msg_i)
            assert sa.query_capacity() >= 0
    assert soak_sum > 0

    bc_total: i64 = 0
    for j in range(10):
        with fixed_arena(256):
            tmp_s: str = f"j={j}"
            if j == 2:
                continue
            if j == 5:
                break
            bc_total += len(tmp_s)
    assert bc_total == 12

    unwound: bool = false
    try:
        with fixed_arena(256):
            _u: list[i64] = [1] * 4
            assert _u[0] == 1
            raise ValueError
    except ValueError:
        unwound = true
    assert unwound

    post_s: str = f"after={bc_total}"
    assert post_s == "after=12"

    print("ALL STRICT ARENA TESTS PASSED")


main()
