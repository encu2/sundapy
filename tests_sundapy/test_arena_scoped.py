import threading


def read_rss_bytes():
    with arena():
        with open("/proc/self/statm", "r") as f:
            line = f.read().strip()
        parts = line.split(" ")
        if len(parts) < 2:
            return 0
        return int(parts[1]) * 4096


def early_return_in_arena(flag):
    with arena():
        tmp = [i for i in range(50)]
        if flag:
            return len(tmp)
    return 0


def early_return_in_fixed(flag):
    with fixed_arena(2048):
        x = [1, 2, 3, 4]
        if flag:
            return len(x)
    return 0


def break_continue_in_arena():
    total = 0
    for i in range(10):
        with arena():
            buf = [i, i + 1, i + 2]
            if i == 2:
                continue
            if i == 6:
                break
            total += buf[0]
    return total


def exception_unwind_in_arena():
    try:
        with arena():
            _tmp = {"k": [1, 2, 3]}
            raise ValueError("boom")
    except ValueError:
        pass
    after = [10, 20, 30]
    return len(after)


def thread_worker(tid, results):
    local_ok = True
    for i in range(500):
        with arena() as a:
            xs = [j + tid for j in range(25)]
            if len(xs) != 25 or a.query_capacity() <= 0:
                local_ok = False
                break
        with fixed_arena(4096) as fa:
            ys = [j * 2 for j in range(10)]
            if len(ys) != 10 or fa.query_capacity() != 4096:
                local_ok = False
                break
            fa.reset()
            if fa.remaining() != 4096:
                local_ok = False
                break
    results[tid] = local_ok


def main():
    # 1. Warmup + 12,000-iteration soak test verifying 0-byte RSS growth after warmup
    _ = read_rss_bytes()
    rss_after_warmup = 0
    for i in range(12000):
        with arena():
            data = [i, i + 1, i + 2, i + 3, i + 4, i + 5, i + 6, i + 7]
            d = {"a": data, "b": f"iter_{i}"}
            assert len(d["a"]) == 8
        if i == 500:
            rss_after_warmup = read_rss_bytes()

    rss_end = read_rss_bytes()
    assert rss_after_warmup > 0, "failed to read /proc/self/statm"
    assert rss_end == rss_after_warmup, f"RSS grew after warmup: {rss_after_warmup} -> {rss_end}"
    print(f"SOAK_OK rss={rss_end}")

    # 2. Nested arenas and arena inside fixed_arena budget
    with arena() as outer:
        outer_list = [1, 2, 3]
        with arena() as inner:
            inner_list = [4, 5, 6]
            assert len(inner_list) == 3 and inner.query_capacity() > 0
        assert len(outer_list) == 3 and outer.query_capacity() > 0

    oom_nested = False
    try:
        with fixed_arena(1024):
            with arena():
                _huge = [0] * 500
    except MemoryError:
        oom_nested = True
    assert oom_nested, "nested arena inside fixed_arena should respect fixed budget"

    # 3. Early return / break / continue / exception unwind restore outer alloc
    assert early_return_in_arena(True) == 50
    assert early_return_in_fixed(True) == 4
    assert break_continue_in_arena() == 0 + 1 + 3 + 4 + 5
    assert exception_unwind_in_arena() == 3

    # 4. Handle API + multi-item with + variable named 'alloc'
    with arena() as a1, fixed_arena(2048) as fa1:
        alloc = 999
        assert alloc == 999
        assert fa1.query_capacity() == 2048
        items = [1, 2, 3, 4]
        assert len(items) == 4
        assert fa1.remaining() < 2048
        fa1.reset()
        assert fa1.remaining() == 2048
        _more = [5, 6, 7]
        assert a1.query_capacity() >= 0

    # Verify outer default allocator still works cleanly after all scopes exited
    post = [100, 200, 300]
    assert len(post) == 3

    # 5. Concurrent threads using TLS arenas & fixed_arena
    res = [False, False, False, False]
    threads = []
    for t in range(4):
        th = threading.Thread(target=thread_worker, args=(t, res))
        threads.append(th)
        th.start()
    for th in threads:
        th.join()
    assert res == [True, True, True, True], f"threading arena check failed: {res}"
    print("ALL ARENA SCOPED TESTS PASSED")


main()
