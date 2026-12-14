const std = @import("std");
const Dynamic = @import("../dynamic.zig").Dynamic;
const appendIterable = @import("builtins_iter.zig").appendIterable;

pub threadlocal var active_exception: Dynamic = .{ .value = .{ .none_type = {} } };

pub fn setActiveException(exc: Dynamic) void {
    active_exception = exc;
}

pub fn getActiveException() Dynamic {
    return active_exception;
}

pub fn clearActiveException() void {
    active_exception = Dynamic.initNone();
}

pub const ExceptSplitResult = struct {
    matched: Dynamic,
    rest: Dynamic,
};

pub fn isExceptionTypeMatch(exc_type: []const u8, target: []const u8) bool {
    if (std.mem.eql(u8, target, "BaseException") or std.mem.eql(u8, exc_type, target)) return true;
    if (std.mem.eql(u8, exc_type, "BaseExceptionGroup")) return std.mem.eql(u8, target, "BaseExceptionGroup") or std.mem.eql(u8, target, "BaseException");
    if (std.mem.eql(u8, exc_type, "ExceptionGroup")) {
        return std.mem.eql(u8, target, "ExceptionGroup") or std.mem.eql(u8, target, "BaseExceptionGroup") or std.mem.eql(u8, target, "Exception") or std.mem.eql(u8, target, "BaseException");
    }
    const is_base_only = std.mem.eql(u8, exc_type, "KeyboardInterrupt") or std.mem.eql(u8, exc_type, "SystemExit") or std.mem.eql(u8, exc_type, "GeneratorExit") or std.mem.eql(u8, exc_type, "BaseException");
    if (std.mem.eql(u8, target, "Exception")) return !is_base_only;
    if (std.mem.eql(u8, target, "MemoryError")) return std.mem.eql(u8, exc_type, "OutOfMemory");
    if (std.mem.eql(u8, target, "LookupError")) return std.mem.eql(u8, exc_type, "KeyError") or std.mem.eql(u8, exc_type, "IndexError");
    if (std.mem.eql(u8, target, "ArithmeticError")) return std.mem.eql(u8, exc_type, "ZeroDivisionError") or std.mem.eql(u8, exc_type, "OverflowError") or std.mem.eql(u8, exc_type, "FloatingPointError");
    if (std.mem.eql(u8, target, "OSError")) return std.mem.eql(u8, exc_type, "FileNotFoundError") or std.mem.eql(u8, exc_type, "PermissionError") or std.mem.eql(u8, exc_type, "TimeoutError");
    return false;
}

pub fn matchesCondition(exc: Dynamic, cond: Dynamic) bool {
    if (cond.isNone()) return false;
    if (cond.value == .tuple_type) {
        for (cond.value.tuple_type.items) |sub| {
            if (matchesCondition(exc, sub)) return true;
        }
        return false;
    }
    if (cond.value == .str_type) {
        const ename = getExceptionName(exc);
        if (isExceptionTypeMatch(ename, cond.value.str_type)) return true;
        return exc.builtin_isinstance(cond.value.str_type).toBool();
    }
    if (cond.isFunction() or cond.value == .dict_type) {
        if (cond.value == .dict_type and cond.value.dict_type.get(Dynamic.initStr("__call__")) == null) {
            if (cond.value.dict_type.get(Dynamic.initStr("__name__"))) |nm| {
                if (nm.value == .str_type) return matchesCondition(exc, nm);
            }
            return false;
        }
        const res = cond.builtin_call(@import("../arena.zig").alloc, &[_]Dynamic{exc}, null) catch return false;
        return res.toBool();
    }
    return false;
}

fn getExceptionName(exc: Dynamic) []const u8 {
    return switch (exc.value) {
        .dict_type => |d| blk: {
            if (d.get(Dynamic.initStr("_exc_type"))) |t| if (t.value == .str_type) break :blk t.value.str_type;
            if (d.get(Dynamic.initStr("__type_name__"))) |t| if (t.value == .str_type) break :blk t.value.str_type;
            break :blk "Exception";
        },
        .zig_obj_type => |zo| zo.vtable.class_name,
        else => "Exception",
    };
}

fn isGroup(exc: Dynamic) bool {
    return exc.value == .dict_type and exc.value.dict_type.get(Dynamic.initStr("_is_eg")) != null;
}

fn hasNonExceptionBase(excs: []const Dynamic) bool {
    for (excs) |e| {
        const nm = getExceptionName(e);
        if (!isExceptionTypeMatch(nm, "Exception")) return true;
    }
    return false;
}

pub fn tryMakeException(alloc: std.mem.Allocator, exc_name: []const u8, args: []const Dynamic) anyerror!Dynamic {
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_exc_type"), Dynamic.initStr(exc_name));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr(exc_name));
    try d.dictSet(Dynamic.initStr("args"), try Dynamic.tryInitTuple(alloc, args));
    const msg: Dynamic = if (args.len > 0) args[0].builtin_str(alloc) else Dynamic.initStr("");
    try d.dictSet(Dynamic.initStr("message"), msg);
    try d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("");
            const s = a[0].value.dict_type;
            if (s.get(Dynamic.initStr("args"))) |ar| {
                if (ar.value == .tuple_type and ar.value.tuple_type.items.len == 1) return ar.value.tuple_type.items[0].builtin_str(al);
                if (ar.value == .tuple_type and ar.value.tuple_type.items.len > 1) return ar.builtin_str(al);
            }
            return s.get(Dynamic.initStr("message")) orelse Dynamic.initStr("");
        }
    }.f } });
    try d.dictSet(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("Exception()");
            const s = a[0].value.dict_type;
            const nm = (s.get(Dynamic.initStr("_exc_type")) orelse Dynamic.initStr("Exception")).builtin_str(al).value.str_type;
            const ar = (s.get(Dynamic.initStr("args")) orelse try Dynamic.tryInitTuple(al, &.{})).builtin_str(al).value.str_type;
            return Dynamic.initStr(try std.fmt.allocPrint(al, "{s}{s}", .{ nm, ar }));
        }
    }.f } });
    return d;
}

pub fn makeException(alloc: std.mem.Allocator, exc_name: []const u8, args: []const Dynamic) Dynamic {
    return tryMakeException(alloc, exc_name, args) catch Dynamic.initNone();
}

fn egStr(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("ExceptionGroup()");
    const s = a[0].value.dict_type;
    const msg = (s.get(Dynamic.initStr("message")) orelse Dynamic.initStr("")).builtin_str(al).value.str_type;
    const ex = s.get(Dynamic.initStr("exceptions")) orelse try Dynamic.tryInitTuple(al, &.{});
    const cnt = ex.len();
    const plural: []const u8 = if (cnt == 1) "" else "s";
    return Dynamic.initStr(try std.fmt.allocPrint(al, "{s} ({d} sub-exception{s})", .{ msg, cnt, plural }));
}

fn egDerive(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const msg = s.get(Dynamic.initStr("message")) orelse Dynamic.initStr("");
    const base_name = if (s.get(Dynamic.initStr("_exc_type"))) |et| (if (et.value == .str_type) et.value.str_type else "ExceptionGroup") else "ExceptionGroup";
    return makeExceptionGroup(al, base_name, msg, a[1]);
}

fn egSplitDyn(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const res = splitByCond(al, a[0], a[1]);
    return Dynamic.tryInitTuple(al, &[_]Dynamic{ res.matched, res.rest });
}

fn egSubgroupDyn(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    return splitByCond(al, a[0], a[1]).matched;
}

fn buildDerived(al: std.mem.Allocator, orig: Dynamic, items: []const Dynamic) Dynamic {
    if (items.len == 0) return Dynamic.initNone();
    const msg = if (orig.value == .dict_type) (orig.value.dict_type.get(Dynamic.initStr("message")) orelse Dynamic.initStr("")) else Dynamic.initStr("");
    const orig_name = getExceptionName(orig);
    const derived = if (orig.value == .dict_type) blk: {
        if (orig.value.dict_type.get(Dynamic.initStr("derive"))) |dfn| {
            const list_arg = Dynamic.initTuple(al, items);
            break :blk dfn.builtin_call(al, &[_]Dynamic{ orig, list_arg }, null) catch null;
        }
        break :blk null;
    } else null;
    if (derived) |d| return d;
    return makeExceptionGroup(al, orig_name, msg, Dynamic.initTuple(al, items)) catch Dynamic.initNone();
}

pub fn splitByCond(al: std.mem.Allocator, exc: Dynamic, cond: Dynamic) ExceptSplitResult {
    if (exc.isNone()) return .{ .matched = Dynamic.initNone(), .rest = Dynamic.initNone() };
    if (matchesCondition(exc, cond)) return .{ .matched = exc, .rest = Dynamic.initNone() };
    if (!isGroup(exc)) return .{ .matched = Dynamic.initNone(), .rest = exc };

    const excs = exc.value.dict_type.get(Dynamic.initStr("exceptions")) orelse return .{ .matched = Dynamic.initNone(), .rest = exc };
    const slice = if (excs.value == .tuple_type) excs.value.tuple_type.items else return .{ .matched = Dynamic.initNone(), .rest = exc };

    var matched_items = std.ArrayList(Dynamic).empty;
    defer matched_items.deinit(al);
    var rest_items = std.ArrayList(Dynamic).empty;
    defer rest_items.deinit(al);

    for (slice) |child| {
        const sub = splitByCond(al, child, cond);
        if (!sub.matched.isNone()) matched_items.append(al, sub.matched) catch return .{ .matched = Dynamic.initNone(), .rest = exc };
        if (!sub.rest.isNone()) rest_items.append(al, sub.rest) catch return .{ .matched = Dynamic.initNone(), .rest = exc };
    }

    return .{
        .matched = buildDerived(al, exc, matched_items.items),
        .rest = buildDerived(al, exc, rest_items.items),
    };
}

pub fn splitExceptionForExceptStar(alloc: std.mem.Allocator, exc: Dynamic, err_name: []const u8, targets: []const []const u8) ExceptSplitResult {
    if (exc.isNone()) return .{ .matched = Dynamic.initNone(), .rest = Dynamic.initNone() };
    const target_dyns = alloc.alloc(Dynamic, targets.len) catch return .{ .matched = Dynamic.initNone(), .rest = exc };
    defer alloc.free(target_dyns);
    for (targets, 0..) |t, i| target_dyns[i] = Dynamic.initStr(t);
    const cond = Dynamic.initTupleSlice(null, target_dyns);

    if (isGroup(exc)) return splitByCond(alloc, exc, cond);

    const actual_exc = if (exc.value == .dict_type or exc.value == .zig_obj_type) exc else makeException(alloc, err_name, &.{});
    if (matchesCondition(actual_exc, cond)) {
        const wrapped = makeExceptionGroup(alloc, "ExceptionGroup", Dynamic.initStr(""), Dynamic.initTuple(alloc, &[_]Dynamic{actual_exc})) catch actual_exc;
        return .{ .matched = wrapped, .rest = Dynamic.initNone() };
    }
    return .{ .matched = Dynamic.initNone(), .rest = exc };
}

pub fn makeExceptionGroup(alloc: std.mem.Allocator, class_name: []const u8, message: Dynamic, exceptions: Dynamic) anyerror!Dynamic {
    if (message.value != .str_type) return error.TypeError;
    var items = std.ArrayList(Dynamic).empty;
    defer items.deinit(alloc);
    try appendIterable(alloc, &items, exceptions);
    if (items.items.len == 0) return error.ValueError;

    const has_base = hasNonExceptionBase(items.items);
    if (std.mem.eql(u8, class_name, "ExceptionGroup") and has_base) return error.TypeError;
    const actual_cls: []const u8 = if (has_base) "BaseExceptionGroup" else class_name;

    const tup = try Dynamic.tryInitTuple(alloc, items.items);
    var d = try Dynamic.tryInitDict(alloc);
    try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_is_eg"), Dynamic.initBool(true));
    try d.dictSet(Dynamic.initStr("_exc_type"), Dynamic.initStr(actual_cls));
    try d.dictSet(Dynamic.initStr("__type_name__"), Dynamic.initStr(actual_cls));
    try d.dictSet(Dynamic.initStr("message"), message);
    try d.dictSet(Dynamic.initStr("exceptions"), tup);
    try d.dictSet(Dynamic.initStr("args"), try Dynamic.tryInitTuple(alloc, &[_]Dynamic{ message, tup }));
    try d.dictSet(Dynamic.initStr("subgroup"), Dynamic{ .value = .{ .func_type_slice = egSubgroupDyn } });
    try d.dictSet(Dynamic.initStr("split"), Dynamic{ .value = .{ .func_type_slice = egSplitDyn } });
    try d.dictSet(Dynamic.initStr("derive"), Dynamic{ .value = .{ .func_type_slice = egDerive } });
    try d.dictSet(Dynamic.initStr("__str__"), Dynamic{ .value = .{ .func_type_slice = egStr } });
    try d.dictSet(Dynamic.initStr("__repr__"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (a.len == 0 or a[0].value != .dict_type) return Dynamic.initStr("ExceptionGroup()");
            const s = a[0].value.dict_type;
            const cls = getExceptionName(a[0]);
            const m = (s.get(Dynamic.initStr("message")) orelse Dynamic.initStr("")).builtin_str(al).value.str_type;
            return Dynamic.initStr(try std.fmt.allocPrint(al, "{s}('{s}', ...)", .{ cls, m }));
        }
    }.f } });
    return d;
}
