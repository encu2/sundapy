const std = @import("std");
const builtin = @import("builtin");
const arena = @import("arena.zig");
const rt = @import("rt_strict.zig");

// SundaPy Pure-Static Operator & Dunder Dispatch (zero `dynamic.zig` dependency)
pub fn _sundapyDunderStruct(comptime T: type, comptime decl: []const u8) ?type {
    const ti = @typeInfo(T);
    if (ti == .@"struct" and !ti.@"struct".is_tuple and @hasDecl(T, decl)) return T;
    if (ti == .pointer and ti.pointer.size == .one and @typeInfo(ti.pointer.child) == .@"struct" and @hasDecl(ti.pointer.child, decl)) return ti.pointer.child;
    return null;
}
inline fn dunderPayload(comptime R: type) type {
    return if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
}
pub fn _sundapyCallDunderRet(comptime T: type, comptime decl: []const u8) type {
    const S = _sundapyDunderStruct(T, decl).?;
    const r = @typeInfo(@TypeOf(@field(S, decl))).@"fn".return_type orelse void;
    return dunderPayload(r);
}

fn DunderArgsTuple(comptime FnT: type, comptime SelfT: type, comptime ArgsT: type) type {
    const pt = @typeInfo(FnT).@"fn".param_types;
    const af = @typeInfo(ArgsT).@"struct".field_types;
    var ts: [pt.len]type = undefined;
    ts[0] = SelfT;
    for (pt[1..], 0..) |opt_t, i| {
        ts[i + 1] = opt_t orelse (if (i < af.len) (switch (af[i]) {
            comptime_int => i64,
            comptime_float => f64,
            else => af[i],
        }) else @compileError("missing dunder arg"));
    }
    return @Tuple(&ts);
}

pub inline fn _sundapyCallDunder(comptime m: []const u8, obj: anytype, args: anytype) anyerror!_sundapyCallDunderRet(@TypeOf(obj), m) {
    const T = @TypeOf(obj);
    const is_ptr = comptime @typeInfo(T) == .pointer;
    const S = comptime _sundapyDunderStruct(T, m).?;
    const mfn = @field(S, m);
    const fi = @typeInfo(@TypeOf(mfn)).@"fn";
    var mut_v: S = if (comptime is_ptr) obj.* else obj;
    const p0 = fi.param_types[0];
    const self_v = if (comptime p0 == null or @typeInfo(p0.?) == .pointer)
        (if (comptime is_ptr and !@typeInfo(T).pointer.attrs.@"const") obj else &mut_v)
    else
        mut_v;
    var cargs: DunderArgsTuple(@TypeOf(mfn), @TypeOf(self_v), @TypeOf(args)) = undefined;
    cargs[0] = self_v;
    inline for (1..fi.param_types.len) |pi| {
        if (comptime fi.param_types[pi] == null) {
            cargs[pi] = args[pi - 1];
        } else if (comptime pi - 1 < args.len) {
            cargs[pi] = rt._sundapy_to_c_arg(fi.param_types[pi].?, args[pi - 1]);
        } else {
            @compileError("missing strict dunder arg");
        }
    }
    const r = @call(.auto, mfn, cargs);
    return if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
}

pub inline fn _sundapy_struct_str(_: std.mem.Allocator, v: anytype) []const u8 {
    return _sundapyCallDunder(comptime if (_sundapyDunderStruct(@TypeOf(v), "__str__") != null) "__str__" else "__repr__", v, .{}) catch "";
}
pub inline fn _sundapy_struct_len(v: anytype) i64 { return @as(i64, @intCast(_sundapyCallDunder("__len__", v, .{}) catch return 0)); }
pub inline fn _sundapy_struct_getitem(t: anytype, idx: anytype) anyerror!_sundapyCallDunderRet(@TypeOf(t), "__getitem__") { return _sundapyCallDunder("__getitem__", t, .{idx}); }
pub inline fn _sundapy_struct_setitem(tptr: anytype, idx: anytype, val: anytype) anyerror!void {
    const C = @typeInfo(@TypeOf(tptr)).pointer.child;
    _ = try _sundapyCallDunder("__setitem__", if (comptime @typeInfo(C) == .pointer) tptr.* else tptr, .{ idx, val });
}

const dunder_pairs = [_][3][]const u8{
    .{ "+", "__add__", "__radd__" }, .{ "-", "__sub__", "__rsub__" }, .{ "*", "__mul__", "__rmul__" },
    .{ "/", "__truediv__", "__rtruediv__" }, .{ "//", "__floordiv__", "__rfloordiv__" }, .{ "%", "__mod__", "__rmod__" },
    .{ "**", "__pow__", "__rpow__" }, .{ "&", "__and__", "__rand__" }, .{ "|", "__or__", "__ror__" },
    .{ "^", "__xor__", "__rxor__" }, .{ "<<", "__lshift__", "__rlshift__" }, .{ ">>", "__rshift__", "__rrshift__" },
    .{ "@", "__matmul__", "__rmatmul__" }, .{ "@=", "__imatmul__", "__rmatmul__" },
    .{ "<", "__lt__", "__gt__" }, .{ "<=", "__le__", "__ge__" }, .{ ">", "__gt__", "__lt__" },
};

fn eqOp(comptime a: []const u8, comptime b: []const u8) bool {
    if (a.len != b.len) return false;
    if (a.len == 1) return a[0] == b[0];
    if (a.len == 2) return a[0] == b[0] and a[1] == b[1];
    return std.mem.eql(u8, a, b);
}

pub fn fwdDunder(comptime op: []const u8) []const u8 {
    @setEvalBranchQuota(4000);
    inline for (dunder_pairs) |p| if (eqOp(op, p[0])) return p[1];
    return "__ge__";
}

pub fn revDunder(comptime op: []const u8) []const u8 {
    @setEvalBranchQuota(4000);
    inline for (dunder_pairs) |p| if (eqOp(op, p[0])) return p[2];
    return "__le__";
}

pub fn unaryDunder(comptime op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "-")) return "__neg__";
    if (std.mem.eql(u8, op, "+")) return "__pos__";
    if (std.mem.eql(u8, op, "~")) return "__invert__";
    return "__bool__";
}

pub fn PowRet(comptime TA: type, comptime TB: type) type {
    if (TA == comptime_float or @typeInfo(TA) == .float or TB == comptime_float or @typeInfo(TB) == .float) return f64;
    if (TA == comptime_int) return if (TB != comptime_int and @typeInfo(TB) == .int and @typeInfo(TB).int.bits >= 64) TB else i64;
    if (@typeInfo(TA) == .int and @typeInfo(TA).int.bits >= 64) return TA;
    return i64;
}

pub fn CommonInt(comptime TA: type, comptime TB: type) type {
    if (TA == comptime_int and TB == comptime_int) return i64;
    if (TA == comptime_int) return TB;
    if (TB == comptime_int) return TA;
    if (TA == TB) return TA;
    const ia = @typeInfo(TA).int;
    const ib = @typeInfo(TB).int;
    if (ia.signedness == ib.signedness) return if (ia.bits >= ib.bits) TA else TB;
    const need: u16 = @max(if (ia.signedness == .signed) ia.bits else ib.bits, (if (ia.signedness == .unsigned) ia.bits else ib.bits) + 1);
    return if (need <= 64) i64 else if (need <= 128) i128 else if (need <= 256) i256 else if (need <= 512) i512 else if (need <= 1024) i1024 else @Int(.signed, need);
}

inline fn cmpOp(comptime op: []const u8, a: anytype, b: anytype) bool {
    if (comptime eqOp(op, "==")) return a == b;
    if (comptime eqOp(op, "<")) return a < b;
    if (comptime eqOp(op, "<=")) return a <= b;
    return if (comptime eqOp(op, ">")) a > b else a >= b;
}

pub inline fn _sundapy_cmp_int(comptime op: []const u8, a: anytype, b: anytype) bool {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime TA == comptime_int and TB == comptime_int) return cmpOp(op, a, b);
    if (comptime TA == comptime_int) {
        if (comptime a < std.math.minInt(TB)) return comptime (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<="));
        if (comptime a > std.math.maxInt(TB)) return comptime (std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">="));
        return cmpOp(op, @as(TB, a), b);
    }
    if (comptime TB == comptime_int) {
        if (comptime b < std.math.minInt(TA)) return comptime (std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">="));
        if (comptime b > std.math.maxInt(TA)) return comptime (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<="));
        return cmpOp(op, a, @as(TA, b));
    }
    const C = CommonInt(TA, TB);
    return cmpOp(op, @as(C, a), @as(C, b));
}

fn StrictBinopRet(comptime op: []const u8, comptime TA: type, comptime TB: type) type {
    if (_sundapyDunderStruct(TA, fwdDunder(op)) != null) return anyerror!_sundapyCallDunderRet(TA, fwdDunder(op));
    if (std.mem.eql(u8, op, "@=") and _sundapyDunderStruct(TA, "__matmul__") != null) return anyerror!_sundapyCallDunderRet(TA, "__matmul__");
    if (_sundapyDunderStruct(TB, revDunder(op)) != null) return anyerror!_sundapyCallDunderRet(TB, revDunder(op));
    if (std.mem.eql(u8, op, "+") and rt._sundapy_is_str(TA) and rt._sundapy_is_str(TB)) return anyerror![]const u8;
    if (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">=")) return anyerror!bool;
    if (std.mem.eql(u8, op, "/")) return anyerror!(if ((TA == f32 or TB == f32) and TA != f64 and TB != f64) f32 else f64);
    if (std.mem.eql(u8, op, "**")) return anyerror!PowRet(TA, TB);
    if (std.mem.eql(u8, op, "<<") or std.mem.eql(u8, op, ">>")) return anyerror!(if (TA == comptime_int) i64 else TA);
    if (TA == comptime_float or @typeInfo(TA) == .float or TB == comptime_float or @typeInfo(TB) == .float) return anyerror!(if ((TA == f32 or TB == f32) and TA != f64 and TB != f64) f32 else f64);
    if ((TA == comptime_int or @typeInfo(TA) == .int) and (TB == comptime_int or @typeInfo(TB) == .int)) return anyerror!CommonInt(TA, TB);
    return anyerror!(if (TA == comptime_int) TB else TA);
}

pub inline fn _sundapy_strict_binop(comptime op: []const u8, a: anytype, b: anytype) StrictBinopRet(op, @TypeOf(a), @TypeOf(b)) {
    const TA = @TypeOf(a);
    const TB = @TypeOf(b);
    if (comptime _sundapyDunderStruct(TA, fwdDunder(op)) != null) return _sundapyCallDunder(fwdDunder(op), a, .{b});
    if (comptime std.mem.eql(u8, op, "@=") and _sundapyDunderStruct(TA, "__matmul__") != null) return _sundapyCallDunder("__matmul__", a, .{b});
    if (comptime _sundapyDunderStruct(TB, revDunder(op)) != null) return _sundapyCallDunder(revDunder(op), b, .{a});
    if (comptime std.mem.eql(u8, op, "+") and rt._sundapy_is_str(TA) and rt._sundapy_is_str(TB)) return std.mem.concat(arena.alloc, u8, &.{ a, b });
    if (comptime std.mem.eql(u8, op, "/")) return rt._sundapy_div(a, b);
    if (comptime std.mem.eql(u8, op, "**")) return rt._sundapy_pow(a, b);
    if (comptime std.mem.eql(u8, op, "<<")) return rt._sundapy_shl(a, b);
    if (comptime std.mem.eql(u8, op, ">>")) return rt._sundapy_shr(a, b);
    const fa = comptime (TA == comptime_float or @typeInfo(TA) == .float);
    const fb = comptime (TB == comptime_float or @typeInfo(TB) == .float);
    const is_f32 = comptime ((TA == f32 or TB == f32) and TA != f64 and TB != f64);
    const both_int = comptime (!fa and !fb and (TA == comptime_int or @typeInfo(TA) == .int) and (TB == comptime_int or @typeInfo(TB) == .int));
    if (comptime both_int and (std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">="))) return _sundapy_cmp_int(op, a, b);
    const IntT = comptime if (both_int) CommonInt(TA, TB) else void;
    const va = if (comptime !fa and fb) (if (comptime is_f32) rt._sundapy_int_to_float(f32, a) else rt._sundapy_to_f64(a)) else if (comptime IntT != void and TA != IntT and TA != comptime_int) @as(IntT, a) else a;
    const vb = if (comptime fa and !fb) (if (comptime is_f32) rt._sundapy_int_to_float(f32, b) else rt._sundapy_to_f64(b)) else if (comptime IntT != void and TB != IntT and TB != comptime_int) @as(IntT, b) else b;
    if (comptime std.mem.eql(u8, op, "+")) return va + vb;
    if (comptime std.mem.eql(u8, op, "-")) return va - vb;
    if (comptime std.mem.eql(u8, op, "*")) return va * vb;
    if (comptime std.mem.eql(u8, op, "//")) return @divFloor(va, vb);
    if (comptime std.mem.eql(u8, op, "%")) return @mod(va, vb);
    if (comptime std.mem.eql(u8, op, "&")) return va & vb;
    if (comptime std.mem.eql(u8, op, "|")) return va | vb;
    if (comptime std.mem.eql(u8, op, "^")) return va ^ vb;
    if (comptime std.mem.eql(u8, op, "<")) return va < vb;
    if (comptime std.mem.eql(u8, op, "<=")) return va <= vb;
    if (comptime std.mem.eql(u8, op, ">")) return va > vb;
    if (comptime std.mem.eql(u8, op, ">=")) return va >= vb;
    @compileError("unsupported strict binop");
}

fn StrictUnaryRet(comptime op: []const u8, comptime TA: type) type {
    if (std.mem.eql(u8, op, "not") and (_sundapyDunderStruct(TA, "__bool__") != null or _sundapyDunderStruct(TA, "__len__") != null)) return anyerror!bool;
    if (_sundapyDunderStruct(TA, unaryDunder(op)) != null) return anyerror!_sundapyCallDunderRet(TA, unaryDunder(op));
    return anyerror!(if (std.mem.eql(u8, op, "not")) bool else if (TA == comptime_int) i64 else if (TA == comptime_float) f64 else TA);
}

pub inline fn _sundapy_strict_unary(comptime op: []const u8, a: anytype) StrictUnaryRet(op, @TypeOf(a)) {
    const TA = @TypeOf(a);
    if (comptime std.mem.eql(u8, op, "not")) {
        if (comptime _sundapyDunderStruct(TA, "__bool__") != null) return !(try _sundapyCallDunder("__bool__", a, .{}));
        if (comptime _sundapyDunderStruct(TA, "__len__") != null) return (try _sundapyCallDunder("__len__", a, .{})) == 0;
    } else if (comptime _sundapyDunderStruct(TA, unaryDunder(op)) != null) {
        return _sundapyCallDunder(unaryDunder(op), a, .{});
    }
    if (comptime std.mem.eql(u8, op, "-")) return -a;
    if (comptime std.mem.eql(u8, op, "+")) return a;
    if (comptime std.mem.eql(u8, op, "~")) return ~a;
    return !a;
}

fn StrictMatmulRet(comptime TA: type, comptime TB: type) type {
    if (_sundapyDunderStruct(TA, "__matmul__") != null) return anyerror!_sundapyCallDunderRet(TA, "__matmul__");
    if (_sundapyDunderStruct(TB, "__rmatmul__") != null) return anyerror!_sundapyCallDunderRet(TB, "__rmatmul__");
    return anyerror!void;
}

pub inline fn _sundapy_strict_matmul(a: anytype, b: anytype) StrictMatmulRet(@TypeOf(a), @TypeOf(b)) {
    if (comptime _sundapyDunderStruct(@TypeOf(a), "__matmul__") != null) return _sundapyCallDunder("__matmul__", a, .{b});
    if (comptime _sundapyDunderStruct(@TypeOf(b), "__rmatmul__") != null) return _sundapyCallDunder("__rmatmul__", b, .{a});
    @compileError("unsupported matmul operand type");
}

threadlocal var sp_buf: [65536]u8 = undefined;
threadlocal var sp_pos: usize = 0;
var sp_tty_state: std.atomic.Value(u8) = .init(0);

fn spIsTty() bool {
    const st = sp_tty_state.load(.monotonic);
    if (st != 0) return st == 2;
    const is_t: bool = if (comptime builtin.os.tag == .linux) blk: {
        var ws: [64]u8 = undefined;
        break :blk @as(isize, @bitCast(std.os.linux.ioctl(1, 0x5401, @intFromPtr(&ws)))) >= 0;
    } else if (comptime builtin.os.tag != .windows and builtin.link_libc) std.c.isatty(1) != 0 else false;
    sp_tty_state.store(if (is_t) 2 else 1, .monotonic);
    return is_t;
}

fn writeStdoutRaw(data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        if (comptime builtin.os.tag == .linux) {
            const rc = std.os.linux.write(1, data.ptr + off, data.len - off);
            const err = std.os.linux.errno(rc);
            if (err == .INTR) continue;
            if (err != .SUCCESS or rc == 0) break;
            off += rc;
        } else if (comptime builtin.os.tag == .windows) {
            const w = std.os.windows;
            var iosb: w.IO_STATUS_BLOCK = undefined;
            const chunk: w.ULONG = @intCast(@min(data.len - off, std.math.maxInt(w.ULONG)));
            if (w.ntdll.NtWriteFile(w.peb().ProcessParameters.hStdOutput, null, null, null, &iosb, data.ptr + off, chunk, null, null) != .SUCCESS or iosb.Information == 0) break;
            off += iosb.Information;
        } else if (comptime builtin.link_libc) {
            const rc = std.c.write(1, data.ptr + off, data.len - off);
            if (rc < 0) { if (std.posix.errno(rc) == .INTR) continue; break; }
            if (rc == 0) break;
            off += @intCast(rc);
        } else { std.debug.print("{s}", .{data[off..]}); break; }
    }
}

pub fn _sundapy_strict_flush() void {
    if (sp_pos == 0) return;
    const data = sp_buf[0..sp_pos];
    sp_pos = 0;
    writeStdoutRaw(data);
}

fn spWrite(bytes: []const u8) void {
    if (bytes.len == 0) return;
    if (sp_pos + bytes.len > sp_buf.len) {
        _sundapy_strict_flush();
        if (bytes.len >= sp_buf.len) { writeStdoutRaw(bytes); return; }
    }
    @memcpy(sp_buf[sp_pos .. sp_pos + bytes.len], bytes);
    sp_pos += bytes.len;
}

fn spFmt(comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [512]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |s| spWrite(s) else |_| {
        const s = std.fmt.allocPrint(arena.default_alloc, fmt, args) catch return;
        defer arena.default_alloc.free(s);
        spWrite(s);
    }
}

fn spArg(val: anytype) void {
    const T = @TypeOf(val);
    if (comptime rt._sundapy_is_str(T)) spWrite(val)
    else if (comptime T == bool) spWrite(if (val) "True" else "False")
    else if (comptime T == void) spWrite("None")
    else if (comptime @typeInfo(T) == .optional) { if (val) |u| spArg(u) else spWrite("None"); }
    else if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "tryBuiltinStr")) {
        if (val.tryBuiltinStr(arena.alloc)) |sd| spWrite(sd.value.str_type) else |_| spFmt("{any}", .{val});
    } else if (comptime _sundapyDunderStruct(T, "__str__") != null or _sundapyDunderStruct(T, "__repr__") != null) spWrite(_sundapy_struct_str(arena.alloc, val))
    else if (comptime T == comptime_int or @typeInfo(T) == .int or T == comptime_float or @typeInfo(T) == .float) spFmt("{d}", .{val})
    else spFmt("{any}", .{val});
}

pub fn _sundapy_strict_print_ex(args: anytype, sep: []const u8, end: []const u8, do_flush: bool) void {
    const f = @typeInfo(@TypeOf(args)).@"struct".field_names;
    inline for (f, 0..) |fnm, i| {
        if (i > 0) spWrite(sep);
        spArg(@field(args, fnm));
    }
    spWrite(end);
    if (do_flush or sp_pos >= 49152 or (spIsTty() and std.mem.indexOfScalar(u8, sp_buf[0..sp_pos], '\n') != null)) _sundapy_strict_flush();
}

pub fn _sundapy_strict_print(args: anytype) void { _sundapy_strict_print_ex(args, " ", "\n", false); }

pub inline fn _sundapy_strict_float(v: anytype) f64 {
    const T = @TypeOf(v);
    if (comptime rt._sundapy_is_str(T)) return std.fmt.parseFloat(f64, std.mem.trim(u8, v, " \t\r\n")) catch 0.0;
    const ti = @typeInfo(T);
    return switch (ti) {
        .int, .comptime_int => rt._sundapy_int_to_float(f64, v),
        .float, .comptime_float => @as(f64, @floatCast(v)),
        .bool => if (v) 1.0 else 0.0,
        else => if (comptime (ti == .@"struct" or ti == .@"union") and @hasDecl(T, "builtin_float")) v.builtin_float().value.float_type else @as(f64, 0.0),
    };
}
pub inline fn _sundapy_strict_int(v: anytype) i64 {
    const T = @TypeOf(v);
    if (comptime rt._sundapy_is_str(T)) return std.fmt.parseInt(i64, std.mem.trim(u8, v, " \t\r\n"), 10) catch 0;
    const ti = @typeInfo(T);
    return switch (ti) {
        .int, .comptime_int => @as(i64, @intCast(v)),
        .float, .comptime_float => @as(i64, @intFromFloat(v)),
        .bool => @as(i64, @intFromBool(v)),
        else => if (comptime (ti == .@"struct" or ti == .@"union") and @hasDecl(T, "builtin_int")) v.builtin_int().value.i64_type else @as(i64, 0),
    };
}
pub inline fn _sundapy_strict_bool(v: anytype) bool {
    const T = @TypeOf(v);
    if (comptime rt._sundapy_is_str(T)) return v.len != 0;
    if (comptime _sundapyDunderStruct(T, "__bool__") != null) return _sundapyCallDunder("__bool__", v, .{}) catch false;
    if (comptime _sundapyDunderStruct(T, "__len__") != null) return (_sundapyCallDunder("__len__", v, .{}) catch 0) != 0;
    const ti = @typeInfo(T);
    return switch (ti) {
        .bool => v,
        .int, .comptime_int => v != 0,
        .float, .comptime_float => v != 0.0,
        .optional => v != null,
        .null => false,
        .array => v.len != 0,
        .pointer => if (comptime ti.pointer.size == .slice) v.len != 0 else true,
        else => if (comptime (ti == .@"struct" or ti == .@"union") and @hasDecl(T, "builtin_bool")) v.builtin_bool().value.bool_type else false,
    };
}
inline fn floatToWideInt(comptime TargetT: type, v: anytype) TargetT {
    const info = @typeInfo(TargetT).int;
    if (comptime info.bits <= 128) return @as(TargetT, @intFromFloat(v));
    const bits: u64 = @bitCast(@as(f64, @floatCast(v)));
    const sign = (bits >> 63) != 0;
    const raw_exp: i32 = @intCast((bits >> 52) & 0x7ff);
    const exp: i32 = raw_exp - 1023;
    if (raw_exp == 0x7ff or exp < 0) return 0;
    if (comptime info.signedness == .unsigned) {
        if (sign) return 0;
        if (exp >= info.bits) return std.math.maxInt(TargetT);
    } else if (exp >= info.bits - 1) return if (sign) std.math.minInt(TargetT) else std.math.maxInt(TargetT);
    const U = @Int(.unsigned, info.bits);
    const mant: u64 = (bits & 0x000f_ffff_ffff_ffff) | (@as(u64, 1) << 52);
    const mag: U = if (exp < 52) @as(U, mant >> @as(u6, @intCast(52 - exp))) else @as(U, mant) << @as(std.math.Log2Int(U), @intCast(exp - 52));
    if (comptime info.signedness == .unsigned) return mag;
    return if (sign) -@as(TargetT, @intCast(mag)) else @as(TargetT, @intCast(mag));
}
pub inline fn _sundapy_cast(comptime TargetT: type, v: anytype) TargetT {
    const T = @TypeOf(v);
    const ti = @typeInfo(T);
    if (comptime @typeInfo(TargetT) == .float) {
        if (comptime rt._sundapy_is_str(T)) return std.fmt.parseFloat(TargetT, std.mem.trim(u8, v, " \t\r\n")) catch 0.0;
        return switch (ti) {
            .int, .comptime_int => rt._sundapy_int_to_float(TargetT, v),
            .float, .comptime_float => @as(TargetT, @floatCast(v)),
            .bool => if (v) @as(TargetT, 1.0) else @as(TargetT, 0.0),
            else => @as(TargetT, 0.0),
        };
    }
    if (comptime rt._sundapy_is_str(T)) return std.fmt.parseInt(TargetT, std.mem.trim(u8, v, " \t\r\n"), 10) catch 0;
    return switch (ti) {
        .int, .comptime_int => @as(TargetT, @intCast(v)),
        .float, .comptime_float => floatToWideInt(TargetT, v),
        .bool => @as(TargetT, @intFromBool(v)),
        else => @as(TargetT, 0),
    };
}
