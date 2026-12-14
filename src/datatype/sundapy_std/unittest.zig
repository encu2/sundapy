const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const FnSlice = *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic;
inline fn dget(d: Dynamic, k: []const u8) ?Dynamic { return if (d.value == .dict_type) d.value.dict_type.get(Dynamic.initStr(k)) else null; }
inline fn dset(d: Dynamic, k: []const u8, v: Dynamic) void { d.dictSet(Dynamic.initStr(k), v) catch {}; }
inline fn dsetFn(d: Dynamic, k: []const u8, f: FnSlice) void { d.dictSet(Dynamic.initStr(k), Dynamic{ .value = .{ .func_type_slice = f } }) catch {}; }
inline fn mkFn(f: FnSlice) Dynamic { return Dynamic{ .value = .{ .func_type_slice = f } }; }
inline fn kwGet(kw: ?Dynamic, k: []const u8) ?Dynamic { return if (kw) |d| dget(d, k) else null; }

fn isIdentical(a: Dynamic, b: Dynamic) bool {
    if (@intFromEnum(a.value) != @intFromEnum(b.value)) return false;
    return switch (a.value) {
        .none_type, .ellipsis_type => true,
        .bool_type => |v| v == b.value.bool_type,
        .dict_type => |d| d.map == b.value.dict_type.map,
        .list_type => |l| l.items.items.ptr == b.value.list_type.items.items.ptr and l.items.items.len == b.value.list_type.items.items.len,
        .tuple_type => |t| t.items.ptr == b.value.tuple_type.items.ptr and t.items.len == b.value.tuple_type.items.len,
        .py_obj_type => |p| p == b.value.py_obj_type,
        else => a.eq(b).toBool(),
    };
}

fn excMatches(expected: Dynamic, err_name: []const u8) bool {
    if (expected.isNone()) return true;
    if (expected.value == .tuple_type or expected.value == .list_type) {
        var i: usize = 0;
        while (i < expected.len()) : (i += 1) if (excMatches(expected.getItem(i), err_name)) return true;
        return false;
    }
    if (expected.value == .str_type) {
        const s = expected.value.str_type;
        return std.mem.eql(u8, s, "Exception") or std.mem.eql(u8, s, "BaseException") or std.mem.eql(u8, s, err_name);
    }
    if (expected.value == .dict_type) if (expected.value.dict_type.get(Dynamic.initStr("__name__"))) |nm| return excMatches(nm, err_name);
    return true;
}

fn almostEq(a: Dynamic, b: Dynamic, places_d: Dynamic, delta_d: Dynamic) bool {
    const diff = @abs(a.toFloat() - b.toFloat());
    if (std.math.isNan(diff)) return false;
    if (!delta_d.isNone()) return diff <= delta_d.toFloat();
    const places = if (places_d.isNone()) @as(i64, 7) else places_d.toInt();
    if (places < -300 or places > 300) return false;
    return @round(diff * std.math.pow(f64, 10.0, @floatFromInt(places))) == 0.0;
}

fn tc_assertEqual(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[1].eq(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertNotEqual(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or a[1].eq(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertTrue(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 2 or !a[1].toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertFalse(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 2 or a[1].toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertIs(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !isIdentical(a[1], a[2])) error.AssertionError else Dynamic.initNone(); }
fn tc_assertIsNot(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or isIdentical(a[1], a[2])) error.AssertionError else Dynamic.initNone(); }
fn tc_assertIsNone(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 2 or !a[1].isNone()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertIsNotNone(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 2 or a[1].isNone()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertIn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[2].contains(a[1]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertNotIn(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or a[2].contains(a[1]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertGreater(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[1].gt(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertGreaterEqual(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[1].ge(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertLess(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[1].lt(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_assertLessEqual(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len < 3 or !a[1].le(a[2]).toBool()) error.AssertionError else Dynamic.initNone(); }
fn tc_fail(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return error.AssertionError; }
fn tc_count(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(1); }
fn tc_noop(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); }

fn tc_assertAlmostEqual(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    const pl = if (a.len > 3) a[3] else (kwGet(kw, "places") orelse Dynamic.initNone());
    const dl = if (a.len > 5) a[5] else (kwGet(kw, "delta") orelse Dynamic.initNone());
    return if (!almostEq(a[1], a[2], pl, dl)) error.AssertionError else Dynamic.initNone();
}
fn tc_assertNotAlmostEqual(_: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 3) return error.TypeError;
    const pl = if (a.len > 3) a[3] else (kwGet(kw, "places") orelse Dynamic.initNone());
    const dl = if (a.len > 5) a[5] else (kwGet(kw, "delta") orelse Dynamic.initNone());
    return if (almostEq(a[1], a[2], pl, dl)) error.AssertionError else Dynamic.initNone();
}

fn ar_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return if (a.len > 0) a[0] else Dynamic.initNone();
}
fn ar_exit(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len > 1 and a[0].value == .dict_type and !a[1].isNone() and a[1].value == .str_type) {
        if (excMatches(a[0].value.dict_type.get(Dynamic.initStr("expected")) orelse Dynamic.initNone(), a[1].value.str_type)) return Dynamic.initBool(true);
    }
    return Dynamic.initBool(false);
}

fn tc_assertRaises(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    if (a.len >= 3 and !a[2].isNone()) {
        if (a[2].builtin_call(alloc, if (a.len > 3) a[3..] else &.{}, kw)) |_| return error.AssertionError else |err| {
            return if (excMatches(a[1], @errorName(err))) Dynamic.initNone() else err;
        }
    }
    const cm = Dynamic.initDict(alloc);
    dset(cm, "__bind_methods__", Dynamic.initBool(true));
    dset(cm, "expected", a[1]);
    dsetFn(cm, "__enter__", ar_enter);
    dsetFn(cm, "__exit__", ar_exit);
    return cm;
}

fn appendOutcome(res: Dynamic, key: []const u8, test_obj: Dynamic, msg: []const u8) void {
    const c_alloc = std.heap.c_allocator;
    if (res.value != .dict_type) return;
    const lst_d = res.value.dict_type.get(Dynamic.initStr(key)) orelse return;
    if (lst_d.value != .list_type) return;
    var lst = lst_d.value.list_type;
    lst.items.append(c_alloc, Dynamic.initTuple(c_alloc, &[_]Dynamic{ test_obj, Dynamic.initStr(msg) })) catch {};
    dset(res, key, Dynamic{ .value = .{ .list_type = lst } });
}

fn runSingleTest(alloc: std.mem.Allocator, test_obj: Dynamic, result: Dynamic) !Dynamic {
    const res = if (result.isNone()) try fn_TestResult(alloc, &.{}, null) else result;
    if (test_obj.value == .dict_type and (test_obj.value.dict_type.get(Dynamic.initStr("_unittest_skip")) orelse Dynamic.initBool(false)).toBool()) {
        const why = test_obj.value.dict_type.get(Dynamic.initStr("_unittest_skip_why")) orelse Dynamic.initStr("");
        appendOutcome(res, "skipped", test_obj, if (why.value == .str_type) why.value.str_type else "");
        return res;
    }
    dset(res, "testsRun", Dynamic.initInt((res.value.dict_type.get(Dynamic.initStr("testsRun")) orelse Dynamic.initInt(0)).toInt() + 1));

    var setup_fn = Dynamic.initNone();
    var tear_fn = Dynamic.initNone();
    var target_fn = test_obj;
    if (test_obj.value == .dict_type) {
        setup_fn = test_obj.value.dict_type.get(Dynamic.initStr("_setUp")) orelse Dynamic.initNone();
        tear_fn = test_obj.value.dict_type.get(Dynamic.initStr("_tearDown")) orelse Dynamic.initNone();
        if (test_obj.value.dict_type.get(Dynamic.initStr("_testFunc"))) |tf| target_fn = tf
        else if (test_obj.value.dict_type.get(Dynamic.initStr("_testMethodName"))) |mn| if (mn.value == .str_type) { target_fn = test_obj.builtin_getattr(mn.value.str_type); };
    }
    if (!setup_fn.isNone()) _ = setup_fn.builtin_call(alloc, &.{}, null) catch |err| { appendOutcome(res, "errors", test_obj, @errorName(err)); return res; };
    const exp_fail = if (test_obj.value == .dict_type) (test_obj.value.dict_type.get(Dynamic.initStr("_unittest_expecting_failure")) orelse Dynamic.initBool(false)).toBool() else false;
    if (!target_fn.isNone()) {
        if (target_fn.builtin_call(alloc, &.{}, null)) |_| {
            if (exp_fail) appendOutcome(res, "failures", test_obj, "UnexpectedSuccess");
        } else |err| {
            if (err == error.SkipTest) appendOutcome(res, "skipped", test_obj, "skipped")
            else if (!exp_fail) appendOutcome(res, if (err == error.AssertionError) "failures" else "errors", test_obj, @errorName(err));
        }
    }
    if (!tear_fn.isNone()) _ = tear_fn.builtin_call(alloc, &.{}, null) catch |err| appendOutcome(res, "errors", test_obj, @errorName(err));
    return res;
}

fn tc_run(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return runSingleTest(alloc, a[0], if (a.len > 1) a[1] else Dynamic.initNone());
}

fn fn_TestCase(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "_testMethodName", if (args.len > 0) args[0] else (kwGet(kw, "methodName") orelse Dynamic.initStr("runTest")));
    for ([_]struct { []const u8, FnSlice }{
        .{ "assertEqual", tc_assertEqual }, .{ "assertNotEqual", tc_assertNotEqual }, .{ "assertTrue", tc_assertTrue },
        .{ "assertFalse", tc_assertFalse }, .{ "assertIs", tc_assertIs }, .{ "assertIsNot", tc_assertIsNot },
        .{ "assertIsNone", tc_assertIsNone }, .{ "assertIsNotNone", tc_assertIsNotNone }, .{ "assertIn", tc_assertIn },
        .{ "assertNotIn", tc_assertNotIn }, .{ "assertAlmostEqual", tc_assertAlmostEqual }, .{ "assertNotAlmostEqual", tc_assertNotAlmostEqual },
        .{ "assertGreater", tc_assertGreater }, .{ "assertGreaterEqual", tc_assertGreaterEqual }, .{ "assertLess", tc_assertLess },
        .{ "assertLessEqual", tc_assertLessEqual }, .{ "assertRaises", tc_assertRaises }, .{ "fail", tc_fail },
        .{ "setUp", tc_noop }, .{ "tearDown", tc_noop }, .{ "countTestCases", tc_count }, .{ "run", tc_run },
    }) |p| dsetFn(d, p[0], p[1]);
    return d;
}

fn fn_FunctionTestCase(alloc: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const d = try fn_TestCase(alloc, &.{}, null);
    dset(d, "_testFunc", args[0]);
    dset(d, "_setUp", if (args.len > 1) args[1] else (kwGet(kw, "setUp") orelse Dynamic.initNone()));
    dset(d, "_tearDown", if (args.len > 2) args[2] else (kwGet(kw, "tearDown") orelse Dynamic.initNone()));
    return d;
}

fn tr_wasSuccessful(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initBool(false);
    const errs = a[0].value.dict_type.get(Dynamic.initStr("errors")) orelse Dynamic.initNone();
    const fails = a[0].value.dict_type.get(Dynamic.initStr("failures")) orelse Dynamic.initNone();
    return Dynamic.initBool(errs.len() == 0 and fails.len() == 0);
}
fn tr_startTest(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initNone();
    const cur = (a[0].value.dict_type.get(Dynamic.initStr("testsRun")) orelse Dynamic.initInt(0)).toInt();
    dset(a[0], "testsRun", Dynamic.initInt(cur + 1));
    return Dynamic.initNone();
}

fn fn_TestResult(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    for ([_][]const u8{ "errors", "failures", "skipped" }) |k| dset(d, k, Dynamic.initList(std.ArrayList(Dynamic).empty));
    dset(d, "testsRun", Dynamic.initInt(0));
    dsetFn(d, "wasSuccessful", tr_wasSuccessful);
    dsetFn(d, "startTest", tr_startTest);
    dsetFn(d, "stopTest", tc_noop);
    return d;
}

fn ts_addTest(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const td = a[0].value.dict_type.get(Dynamic.initStr("_tests")) orelse return Dynamic.initNone();
    if (td.value != .list_type) return Dynamic.initNone();
    var lst = td.value.list_type;
    try lst.items.append(std.heap.c_allocator, a[1]);
    dset(a[0], "_tests", Dynamic{ .value = .{ .list_type = lst } });
    return Dynamic.initNone();
}
fn ts_addTests(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    var i: usize = 0;
    while (i < a[1].len()) : (i += 1) _ = try ts_addTest(alloc, &[_]Dynamic{ a[0], a[1].getItem(i) }, null);
    return Dynamic.initNone();
}
fn ts_count(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var total: i64 = 0;
    if (a.len > 0 and a[0].value == .dict_type) if (a[0].value.dict_type.get(Dynamic.initStr("_tests"))) |td| if (td.value == .list_type) {
        for (td.value.list_type.items.items) |it| {
            if (it.value == .dict_type and it.value.dict_type.get(Dynamic.initStr("countTestCases")) != null) total += (try it.builtin_getattr("countTestCases").builtin_call(alloc, &.{}, null)).toInt()
            else total += 1;
        }
    };
    return Dynamic.initInt(total);
}
fn ts_run(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const res = if (a.len > 1 and !a[1].isNone()) a[1] else try fn_TestResult(alloc, &.{}, null);
    if (a.len > 0) if (dget(a[0], "_tests")) |td| if (td.value == .list_type) {
        for (td.value.list_type.items.items) |it| {
            if (dget(it, "run") != null) _ = try it.builtin_getattr("run").builtin_call(alloc, &[_]Dynamic{res}, null)
            else _ = try runSingleTest(alloc, it, res);
        }
    };
    return res;
}

fn fn_TestSuite(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "_tests", Dynamic.initList(std.ArrayList(Dynamic).empty));
    for ([_]struct { []const u8, FnSlice }{ .{ "addTest", ts_addTest }, .{ "addTests", ts_addTests }, .{ "countTestCases", ts_count }, .{ "run", ts_run } }) |p| dsetFn(d, p[0], p[1]);
    if (args.len > 0 and !args[0].isNone()) _ = try ts_addTests(alloc, &[_]Dynamic{ d, args[0] }, null);
    return d;
}

fn ttr_run(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const res = try fn_TestResult(alloc, &.{}, null);
    if (a[1].value == .dict_type and a[1].value.dict_type.get(Dynamic.initStr("run")) != null) _ = try a[1].builtin_getattr("run").builtin_call(alloc, &[_]Dynamic{res}, null)
    else _ = try runSingleTest(alloc, a[1], res);
    if (dget(a[0], "stream")) |st| if (!st.isNone()) {
        const ok = (try tr_wasSuccessful(alloc, &[_]Dynamic{res}, null)).toBool();
        const s = try std.fmt.allocPrint(alloc, "Ran {d} tests - {s}\n", .{ (dget(res, "testsRun") orelse Dynamic.initInt(0)).toInt(), if (ok) "OK" else "FAILED" });
        _ = st.builtin_getattr("write").builtin_call(alloc, &[_]Dynamic{Dynamic.initStr(s)}, null) catch {};
    };
    return res;
}

fn fn_TextTestRunner(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const d = Dynamic.initDict(std.heap.c_allocator);
    dset(d, "__bind_methods__", Dynamic.initBool(true));
    dset(d, "stream", if (args.len > 0) args[0] else (kwGet(kw, "stream") orelse Dynamic.initNone()));
    dsetFn(d, "run", ttr_run);
    return d;
}

fn makeSkipDecorator(do_skip: bool, reason: Dynamic) Dynamic {
    const dec = Dynamic.initDict(std.heap.c_allocator);
    dset(dec, "__bind_methods__", Dynamic.initBool(true));
    dset(dec, "_skip", Dynamic.initBool(do_skip));
    dset(dec, "_why", reason);
    dsetFn(dec, "__call__", struct {
        fn call(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len < 2) return Dynamic.initNone();
            if (!(dget(a[0], "_skip") orelse Dynamic.initBool(false)).toBool()) return a[1];
            const w = Dynamic.initDict(std.heap.c_allocator);
            dset(w, "__bind_methods__", Dynamic.initBool(true));
            dset(w, "_unittest_skip", Dynamic.initBool(true));
            dset(w, "_unittest_skip_why", dget(a[0], "_why") orelse Dynamic.initStr(""));
            dsetFn(w, "__call__", struct { fn sc(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return error.SkipTest; } }.sc);
            return w;
        }
    }.call);
    return dec;
}

fn fn_skip(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeSkipDecorator(true, if (a.len > 0) a[0] else Dynamic.initStr("")); }
fn fn_skipIf(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeSkipDecorator(if (a.len > 0) a[0].toBool() else false, if (a.len > 1) a[1] else Dynamic.initStr("")); }
fn fn_skipUnless(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return makeSkipDecorator(if (a.len > 0) !a[0].toBool() else true, if (a.len > 1) a[1] else Dynamic.initStr("")); }

fn fn_expectedFailure(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return Dynamic.initNone();
    const w = Dynamic.initDict(std.heap.c_allocator);
    dset(w, "__bind_methods__", Dynamic.initBool(true));
    dset(w, "_testFunc", a[0]);
    dset(w, "_unittest_expecting_failure", Dynamic.initBool(true));
    dsetFn(w, "__call__", struct {
        fn ef(alloc: std.mem.Allocator, ca: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
            if (ca.len == 0) return error.TypeError;
            const tf = dget(ca[0], "_testFunc") orelse return error.TypeError;
            if (tf.builtin_call(alloc, if (ca.len > 1) ca[1..] else &.{}, kw)) |_| return error.AssertionError
            else |err| return if (err == error.AssertionError) Dynamic.initNone() else err;
        }
    }.ef);
    return w;
}

fn mock_call(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    const self = a[0];
    const cnt = (dget(self, "call_count") orelse Dynamic.initInt(0)).toInt() + 1;
    dset(self, "call_count", Dynamic.initInt(cnt));
    dset(self, "called", Dynamic.initBool(true));
    const c_alloc = std.heap.c_allocator;
    const kw_dict = Dynamic.initDict(c_alloc);
    if (kw) |k| if (k.value == .dict_type) {
        k.value.dict_type.lock();
        defer k.value.dict_type.unlock();
        var it = k.value.dict_type.map.iterator();
        while (it.next()) |e| kw_dict.dictSet(e.value_ptr.key, e.value_ptr.value) catch {};
    };
    const ca_tup = Dynamic.initTuple(c_alloc, &[_]Dynamic{ Dynamic.initTuple(c_alloc, if (a.len > 1) a[1..] else &.{}), kw_dict });
    dset(self, "call_args", ca_tup);
    if (dget(self, "call_args_list")) |cal_d| if (cal_d.value == .list_type) {
        var cal = cal_d.value.list_type;
        try cal.items.append(c_alloc, ca_tup);
        dset(self, "call_args_list", Dynamic{ .value = .{ .list_type = cal } });
    };

    const se = dget(self, "side_effect") orelse Dynamic.initNone();
    if (!se.isNone()) {
        if (se.isFunction() or dget(se, "__call__") != null) return se.builtin_call(alloc, if (a.len > 1) a[1..] else &.{}, kw);
        if (se.value == .list_type or se.value == .tuple_type) {
            const idx_i = (dget(self, "_se_idx") orelse Dynamic.initInt(0)).toInt();
            const u_idx = std.math.cast(usize, @max(0, idx_i)) orelse return error.StopIteration;
            if (u_idx >= se.len()) return error.StopIteration;
            dset(self, "_se_idx", Dynamic.initInt(idx_i + 1));
            return se.getItem(u_idx);
        }
    }
    return dget(self, "return_value") orelse Dynamic.initNone();
}

fn mock_reset(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    dset(a[0], "call_count", Dynamic.initInt(0));
    dset(a[0], "called", Dynamic.initBool(false));
    dset(a[0], "call_args", Dynamic.initNone());
    dset(a[0], "call_args_list", Dynamic.initList(std.ArrayList(Dynamic).empty));
    dset(a[0], "_se_idx", Dynamic.initInt(0));
    return Dynamic.initNone();
}
fn mock_assert_called(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return if (!(dget(a[0], "called") orelse Dynamic.initBool(false)).toBool()) error.AssertionError else Dynamic.initNone();
}
fn mock_assert_called_once(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    return if ((dget(a[0], "call_count") orelse Dynamic.initInt(0)).toInt() != 1) error.AssertionError else Dynamic.initNone();
}
fn mock_assert_called_with(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const ca = dget(a[0], "call_args") orelse Dynamic.initNone();
    if (ca.isNone()) return error.AssertionError;
    const exp_pos = Dynamic.initTuple(alloc, if (a.len > 1) a[1..] else &.{});
    const exp_kw = kw orelse Dynamic.initDict(alloc);
    return if (!ca.getItem(0).eq(exp_pos).toBool() or !ca.getItem(1).eq(exp_kw).toBool()) error.AssertionError else Dynamic.initNone();
}

fn fn_Mock(_: std.mem.Allocator, _: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const m = Dynamic.initDict(std.heap.c_allocator);
    dset(m, "__bind_methods__", Dynamic.initBool(true));
    _ = try mock_reset(std.heap.c_allocator, &[_]Dynamic{m}, null);
    dset(m, "return_value", kwGet(kw, "return_value") orelse Dynamic.initNone());
    dset(m, "side_effect", kwGet(kw, "side_effect") orelse Dynamic.initNone());
    for ([_]struct { []const u8, FnSlice }{
        .{ "__call__", mock_call }, .{ "reset_mock", mock_reset }, .{ "assert_called", mock_assert_called },
        .{ "assert_called_once", mock_assert_called_once }, .{ "assert_called_with", mock_assert_called_with },
    }) |p| dsetFn(m, p[0], p[1]);
    return m;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    for ([_]struct { []const u8, FnSlice }{
        .{ "TestCase", fn_TestCase }, .{ "FunctionTestCase", fn_FunctionTestCase }, .{ "TestResult", fn_TestResult },
        .{ "TestSuite", fn_TestSuite }, .{ "TextTestRunner", fn_TextTestRunner }, .{ "skip", fn_skip },
        .{ "skipIf", fn_skipIf }, .{ "skipUnless", fn_skipUnless }, .{ "expectedFailure", fn_expectedFailure }, .{ "main", tc_noop },
    }) |p| if (std.mem.eql(u8, attr, p[0])) return mkFn(p[1]);
    if (std.mem.eql(u8, attr, "mock")) {
        const d = Dynamic.initDict(std.heap.c_allocator);
        dsetFn(d, "Mock", fn_Mock);
        dsetFn(d, "MagicMock", fn_Mock);
        return d;
    }
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
