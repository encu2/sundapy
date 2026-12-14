const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

const default_keywords = [_][]const u8{
    "False", "None", "True", "and", "as", "assert", "async", "await",
    "break", "class", "continue", "def", "del", "elif", "else", "except",
    "finally", "for", "from", "global", "if", "import", "in", "is",
    "lambda", "nonlocal", "not", "or", "pass", "raise", "return",
    "try", "while", "with", "yield",
};

pub const CompleterState = struct {
    namespace: ?Dynamic = null,
    matches: std.ArrayList([]const u8),
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, ns: ?Dynamic) CompleterState {
        return .{
            .namespace = ns,
            .matches = std.ArrayList([]const u8).empty,
            .alloc = alloc,
        };
    }

    pub fn complete(self: *CompleterState, text: []const u8, state: i64) ?[]const u8 {
        if (state == 0) {
            self.matches.clearRetainingCapacity();
            for (default_keywords) |kw| {
                if (std.mem.startsWith(u8, kw, text)) {
                    self.matches.append(self.alloc, kw) catch {};
                }
            }
            if (self.namespace) |ns| {
                if (ns.value == .dict_type) {
                    ns.value.dict_type.lock();
                    defer ns.value.dict_type.unlock();
                    var it = ns.value.dict_type.map.iterator();
                    while (it.next()) |entry| {
                        const k_dyn = entry.value_ptr.key;
                        if (k_dyn.value == .str_type) {
                            const name = k_dyn.value.str_type;
                            if (std.mem.startsWith(u8, name, text)) {
                                self.matches.append(self.alloc, name) catch {};
                            }
                        }
                    }
                }
            }
        }
        const ustate = std.math.cast(usize, state) orelse return null;
        if (ustate < self.matches.items.len) {
            return self.matches.items[ustate];
        }
        return null;
    }
};

var global_completer: std.atomic.Value(?*CompleterState) = .init(null);

fn dyn_complete(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return Dynamic.initNone();
    var text_arg = args[0];
    var state_arg: Dynamic = if (args.len > 1) args[1] else Dynamic.initInt(0);

    // If called as method with self as first arg: self.complete(text, state)
    var comp: *CompleterState = undefined;
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type and ptr_dyn.value.py_obj_type != null) {
                comp = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                text_arg = if (args.len > 1) args[1] else Dynamic.initStr("");
                state_arg = if (args.len > 2) args[2] else Dynamic.initInt(0);
            } else if (global_completer.load(.acquire)) |gc| {
                comp = gc;
            } else return Dynamic.initNone();
        } else if (global_completer.load(.acquire)) |gc| {
            comp = gc;
        } else return Dynamic.initNone();
    } else if (global_completer.load(.acquire)) |gc| {
        comp = gc;
    } else {
        return Dynamic.initNone();
    }

    const text: []const u8 = switch (text_arg.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
    const st = state_arg.toInt();
    if (comp.complete(text, st)) |m| {
        return Dynamic.initStr(m);
    }
    return Dynamic.initNone();
}

pub fn makeCompleter(alloc: std.mem.Allocator, ns: ?Dynamic) Dynamic {
    const ptr = alloc.create(CompleterState) catch return Dynamic.initNone();
    ptr.* = CompleterState.init(alloc, ns);
    global_completer.store(ptr, .release);

    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("complete"), Dynamic{ .value = .{ .func_type_slice = dyn_complete } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(ptr)) catch {};
    return d;
}

pub fn Completer(namespace: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const d = Dynamic.fromAny(namespace);
    return makeCompleter(alloc, if (d.value == .none_type) null else d);
}

fn dyn_Completer_ctor(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const ns = if (args.len > 0) args[0] else Dynamic.initNone();
    return makeCompleter(alloc, if (ns.value == .none_type) null else ns);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Completer")) return Dynamic{ .value = .{ .func_type_slice = dyn_Completer_ctor } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
