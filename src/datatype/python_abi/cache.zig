const std = @import("std");
const sym = @import("symbols.zig");

pub var multithreaded: bool = false;
pub var gil_released: bool = false;
pub var initialized: bool = false;

pub inline fn gilEnter() ?c_int {
    if (!gil_released) return null;
    return sym.fn_PyGILState_Ensure();
}

pub inline fn gilExit(gstate: ?c_int) void {
    if (gstate) |gs| sym.fn_PyGILState_Release(gs);
}

const is_linux = @import("builtin").target.os.tag == .linux;

const CacheMutex = struct {
    state: std.atomic.Value(u32) align(std.atomic.cache_line) = std.atomic.Value(u32).init(0),

    fn lock(self: *CacheMutex) void {
        if (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return;
        while (true) {
            var c = self.state.load(.monotonic);
            if (c == 0) {
                if (self.state.cmpxchgWeak(0, 2, .acquire, .monotonic) == null) return;
                continue;
            }
            if (c == 1) {
                if (self.state.cmpxchgWeak(1, 2, .monotonic, .monotonic) != null) continue;
                c = 2;
            }
            if (comptime is_linux) {
                _ = std.os.linux.futex_4arg(&self.state.raw, .{ .cmd = .WAIT, .private = true }, 2, null);
            } else {
                std.Thread.yield() catch {};
            }
        }
    }

    fn unlock(self: *CacheMutex) void {
        if (self.state.swap(0, .release) == 2) {
            if (comptime is_linux) {
                _ = std.os.linux.futex_3arg(&self.state.raw, .{ .cmd = .WAKE, .private = true }, 1);
            }
        }
    }
};

var cache_lock: CacheMutex = .{};

inline fn lockCache() void {
    if (!multithreaded) return;
    cache_lock.lock();
}

inline fn unlockCache() void {
    if (!multithreaded) return;
    cache_lock.unlock();
}

const TABLE_SIZE: usize = 512;
const TABLE_MASK: usize = TABLE_SIZE - 1;
const MAX_PROBE: usize = 8;
const MAX_KEY_LEN: usize = 127;

const AttrEntry = struct {
    hash: u64 = 0,
    len: u8 = 0,
    buf: [MAX_KEY_LEN + 1]u8 = undefined,
    py_key: ?*anyopaque = null,
};

var attr_table: [TABLE_SIZE]AttrEntry = @splat(.{});

const NON_CORO_CAP: usize = 128;
var non_coro_types: [NON_CORO_CAP]?*anyopaque = @splat(null);
var non_coro_len: usize = 0;

pub var py_eval_coro_fn: ?*anyopaque = null;
pub var k_name: ?*anyopaque = null;
pub var k_await: ?*anyopaque = null;
pub var k_is_coro: ?*anyopaque = null;

pub const AttrKey = struct {
    ptr: *anyopaque,
    owned: bool,
};

pub fn makePyStrUnlocked(s: []const u8) ?*anyopaque {
    if (sym.fn_PyUnicode_InternFromString) |intern_fn| {
        if (s.len <= MAX_KEY_LEN and std.mem.indexOfScalar(u8, s, 0) == null) {
            var tmp: [MAX_KEY_LEN + 1]u8 = undefined;
            @memcpy(tmp[0..s.len], s);
            tmp[s.len] = 0;
            if (intern_fn(&tmp)) |p| return p;
        }
    }
    return sym.fn_PyUnicode_FromStringAndSize(if (s.len > 0) s.ptr else "", @intCast(s.len));
}

pub fn getAttrKeyUnlocked(attr: []const u8) ?AttrKey {
    if (attr.len > MAX_KEY_LEN or std.mem.indexOfScalar(u8, attr, 0) != null) {
        const fresh = sym.fn_PyUnicode_FromStringAndSize(if (attr.len > 0) attr.ptr else "", @intCast(attr.len)) orelse return null;
        return .{ .ptr = fresh, .owned = true };
    }
    const h = std.hash.Wyhash.hash(0, attr);
    const len_u8: u8 = @intCast(attr.len);

    lockCache();
    defer unlockCache();

    var empty_idx: ?usize = null;
    var i: usize = 0;
    while (i < MAX_PROBE) : (i += 1) {
        const idx: usize = @intCast((h +% i) & TABLE_MASK);
        const entry = &attr_table[idx];
        if (entry.py_key == null) {
            if (empty_idx == null) empty_idx = idx;
            break;
        }
        if (entry.hash == h and entry.len == len_u8 and std.mem.eql(u8, entry.buf[0..attr.len], attr)) {
            return .{ .ptr = entry.py_key.?, .owned = false };
        }
    }

    const fresh = makePyStrUnlocked(attr) orelse return null;
    if (empty_idx) |slot| {
        attr_table[slot].hash = h;
        attr_table[slot].len = len_u8;
        if (attr.len > 0) @memcpy(attr_table[slot].buf[0..attr.len], attr);
        attr_table[slot].buf[attr.len] = 0;
        attr_table[slot].py_key = fresh;
        return .{ .ptr = fresh, .owned = false };
    }
    return .{ .ptr = fresh, .owned = true };
}

pub fn getKnownKeyUnlocked(slot: *?*anyopaque, literal: []const u8) ?*anyopaque {
    lockCache();
    defer unlockCache();
    if (slot.*) |k| return k;
    const k = makePyStrUnlocked(literal) orelse return null;
    slot.* = k;
    return k;
}

pub inline fn isFastNonCoroType(t: *anyopaque) bool {
    const bool_t: *anyopaque = sym.fn_PyBool_Type;
    return t == sym.py_long_type or
        t == sym.py_float_type or
        t == sym.py_unicode_type or
        t == bool_t or
        t == sym.py_module_type or
        t == sym.py_cfunction_type or
        t == sym.py_method_type;
}

fn isCachedNonCoroType(t: *anyopaque) bool {
    lockCache();
    defer unlockCache();
    for (non_coro_types[0..non_coro_len]) |item| {
        if (item == t) return true;
    }
    return false;
}

fn addNonCoroType(t: *anyopaque) void {
    lockCache();
    defer unlockCache();
    for (non_coro_types[0..non_coro_len]) |item| {
        if (item == t) return;
    }
    if (non_coro_len < NON_CORO_CAP) {
        sym.fn_Py_IncRef(t);
        non_coro_types[non_coro_len] = t;
        non_coro_len += 1;
    }
}

pub fn hasAttrNoErrUnlocked(obj: *anyopaque, key: *anyopaque) bool {
    if (sym.fn_PyObject_GetOptionalAttr) |opt_get| {
        var out: ?*anyopaque = null;
        const rc = opt_get(obj, key, &out);
        if (rc > 0) {
            if (out) |o| sym.fn_Py_DecRef(o);
            return true;
        }
        if (rc < 0) sym.fn_PyErr_Clear();
        return false;
    }
    const val = if (sym.fn_PyObject_GetAttr) |ga| ga(obj, key) else null;
    if (val) |v| {
        sym.fn_Py_DecRef(v);
        return true;
    }
    sym.fn_PyErr_Clear();
    return false;
}

fn getEvalCoroFnUnlocked() ?*anyopaque {
    lockCache();
    const cached = py_eval_coro_fn;
    unlockCache();
    if (cached != null) return cached;

    const b_key = makePyStrUnlocked("builtins") orelse return null;
    defer sym.fn_Py_DecRef(b_key);
    const b_mod = sym.fn_PyImport_Import(b_key) orelse {
        sym.fn_PyErr_Clear();
        return null;
    };
    defer sym.fn_Py_DecRef(b_mod);

    const fn_key = makePyStrUnlocked("_sundapy_eval_coro") orelse return null;
    defer sym.fn_Py_DecRef(fn_key);
    const eval_fn = if (sym.fn_PyObject_GetAttr) |ga|
        ga(b_mod, fn_key)
    else
        sym.fn_PyObject_GetAttrString(b_mod, "_sundapy_eval_coro");
    if (eval_fn == null) {
        sym.fn_PyErr_Clear();
        return null;
    }
    lockCache();
    defer unlockCache();
    if (py_eval_coro_fn) |prev| {
        sym.fn_Py_DecRef(eval_fn.?);
        return prev;
    }
    py_eval_coro_fn = eval_fn.?;
    return eval_fn.?;
}

fn callEvalCoroFnUnlocked(obj: *anyopaque) *anyopaque {
    const eval_fn = getEvalCoroFnUnlocked() orelse return obj;
    const res = if (sym.fn_PyObject_CallOneArg) |c1|
        c1(eval_fn, obj)
    else blk: {
        const args = sym.fn_PyTuple_New(1) orelse break :blk null;
        defer sym.fn_Py_DecRef(args);
        sym.fn_Py_IncRef(obj);
        _ = sym.fn_PyTuple_SetItem(args, 0, obj);
        break :blk sym.fn_PyObject_CallObject(eval_fn, args);
    };
    if (res == null) {
        sym.fn_PyErr_Print();
        return obj;
    }
    if (res.? == obj) {
        sym.fn_Py_DecRef(res.?);
        return obj;
    }
    sym.fn_Py_DecRef(obj);
    return res.?;
}

pub fn evalCoroIfNeededUnlocked(obj: *anyopaque, known_type: ?*anyopaque) *anyopaque {
    if (obj == sym.py_none or obj == sym.py_true or obj == sym.py_false or obj == sym.py_ellipsis) {
        return obj;
    }
    var fetched_type: ?*anyopaque = null;
    const t_opt = known_type orelse blk: {
        if (sym.fn_PyObject_Type) |tp_fn| {
            fetched_type = tp_fn(obj);
            break :blk fetched_type;
        }
        break :blk null;
    };
    defer if (fetched_type) |ft| sym.fn_Py_DecRef(ft);

    if (t_opt) |t| {
        if (isFastNonCoroType(t)) return obj;
        if (t == sym.py_coro_type or t == sym.py_async_gen_type) {
            return callEvalCoroFnUnlocked(obj);
        }
        if (isCachedNonCoroType(t)) return obj;

        const aw_k = getKnownKeyUnlocked(&k_await, "__await__");
        const co_k = getKnownKeyUnlocked(&k_is_coro, "_is_coroutine");
        const has_aw = if (aw_k) |k| hasAttrNoErrUnlocked(obj, k) else false;
        const has_co = if (!has_aw and co_k != null) hasAttrNoErrUnlocked(obj, co_k.?) else false;
        if (!has_aw and !has_co) {
            addNonCoroType(t);
            return obj;
        }
    }
    return callEvalCoroFnUnlocked(obj);
}

pub fn clearUnlocked() void {
    for (&attr_table) |*entry| {
        if (entry.py_key) |k| {
            sym.fn_Py_DecRef(k);
            entry.py_key = null;
        }
        entry.hash = 0;
        entry.len = 0;
    }
    for (non_coro_types[0..non_coro_len]) |*slot| {
        if (slot.*) |t| {
            sym.fn_Py_DecRef(t);
            slot.* = null;
        }
    }
    non_coro_len = 0;
    if (py_eval_coro_fn) |f| {
        sym.fn_Py_DecRef(f);
        py_eval_coro_fn = null;
    }
    inline for ([_]*?*anyopaque{ &k_name, &k_await, &k_is_coro }) |kslot| {
        if (kslot.*) |k| {
            sym.fn_Py_DecRef(k);
            kslot.* = null;
        }
    }
}
