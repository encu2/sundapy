const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Format = struct {
    pub const VALUE: i64 = 1;
    pub const VALUE_WITH_FAKE_GLOBALS: i64 = 2;
    pub const FORWARDREF: i64 = 3;
    pub const STRING: i64 = 4;
};

pub const FormatValue: i64 = Format.VALUE;
pub const FormatValueWithFakeGlobals: i64 = Format.VALUE_WITH_FAKE_GLOBALS;
pub const FormatForwardRef: i64 = Format.FORWARDREF;
pub const FormatString: i64 = Format.STRING;

pub fn createFormatClass() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("VALUE"), Dynamic.initInt(Format.VALUE)) catch {};
    _ = d.dictSet(Dynamic.initStr("VALUE_WITH_FAKE_GLOBALS"), Dynamic.initInt(Format.VALUE_WITH_FAKE_GLOBALS)) catch {};
    _ = d.dictSet(Dynamic.initStr("FORWARDREF"), Dynamic.initInt(Format.FORWARDREF)) catch {};
    _ = d.dictSet(Dynamic.initStr("STRING"), Dynamic.initInt(Format.STRING)) catch {};
    _ = d.dictSet(Dynamic.initStr("SOURCE"), Dynamic.initInt(Format.STRING)) catch {};
    return d;
}

fn formatAnnotations(alloc: std.mem.Allocator, ann: Dynamic, fmt_code: i64) Dynamic {
    var res = Dynamic.initDict(alloc);
    if (ann.value != .dict_type) return res;
    ann.value.dict_type.lock();
    defer ann.value.dict_type.unlock();
    var it = ann.value.dict_type.map.iterator();
    while (it.next()) |entry| {
        const val = entry.value_ptr.value;
        const out_val = if (fmt_code == Format.STRING)
            (if (val.value == .str_type) val else val.builtin_str(alloc))
        else
            val;
        _ = res.dictSet(entry.value_ptr.key, out_val) catch {};
    }
    return res;
}

pub fn call_annotate_function(annotate_arg: anytype, format_arg: anytype, owner_arg: anytype) anyerror!Dynamic {
    _ = owner_arg;
    const alloc = std.heap.c_allocator;
    const ann_fn = Dynamic.fromAny(annotate_arg);
    const fmt = Dynamic.fromAny(format_arg);
    const fmt_code: i64 = if (fmt.value == .none_type) Format.VALUE else fmt.toInt();
    if (ann_fn.isNone()) return Dynamic.initDict(alloc);
    if (ann_fn.value == .dict_type) return formatAnnotations(alloc, ann_fn, fmt_code);
    const called = ann_fn.builtin_call(alloc, &[_]Dynamic{Dynamic.initInt(fmt_code)}, null) catch |err| switch (err) {
        error.NameError => if (fmt_code == Format.FORWARDREF) return Dynamic.initDict(alloc) else return err,
        else => return err,
    };
    return formatAnnotations(alloc, called, fmt_code);
}

pub fn get_annotations(obj: anytype, globals_arg: anytype, locals_arg: anytype, eval_str_arg: anytype) Dynamic {
    _ = globals_arg;
    _ = locals_arg;
    _ = eval_str_arg;
    return getAnnotationsWithFormat(Dynamic.fromAny(obj), Format.VALUE);
}

pub fn getAnnotationsWithFormat(d: Dynamic, fmt_code: i64) Dynamic {
    const alloc = std.heap.c_allocator;
    if (d.value == .dict_type) {
        if (d.dictGet(Dynamic.initStr("__annotations__")) catch null) |ann| {
            return formatAnnotations(alloc, ann, fmt_code);
        }
        if (d.dictGet(Dynamic.initStr("__annotate__")) catch null) |ann_fn| {
            if (!ann_fn.isNone()) return call_annotate_function(ann_fn, fmt_code, d) catch Dynamic.initDict(alloc);
        }
    } else if (d.value == .zig_obj_type or d.value == .py_obj_type) {
        const ann = d.builtin_getattr("__annotations__");
        if (ann.value == .dict_type) return formatAnnotations(alloc, ann, fmt_code);
    }
    return Dynamic.initDict(alloc);
}

fn dyn_get_annotations(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initDict(std.heap.c_allocator);
    var fmt_code: i64 = Format.VALUE;
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("format"))) |fv| fmt_code = fv.toInt();
    };
    if (args.len > 4 and !args[4].isNone()) fmt_code = args[4].toInt();
    return getAnnotationsWithFormat(args[0], fmt_code);
}

fn dyn_call_annotate(_: std.mem.Allocator, args: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2) return error.TypeError;
    var owner = if (args.len > 2) args[2] else Dynamic.initNone();
    if (kw) |k| if (k.value == .dict_type) {
        if (k.value.dict_type.get(Dynamic.initStr("owner"))) |ov| owner = ov;
    };
    return call_annotate_function(args[0], args[1], owner);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Format")) return createFormatClass();
    if (std.mem.eql(u8, attr, "get_annotations")) return Dynamic{ .value = .{ .func_type_slice = dyn_get_annotations } };
    if (std.mem.eql(u8, attr, "call_annotate_function")) return Dynamic{ .value = .{ .func_type_slice = dyn_call_annotate } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
