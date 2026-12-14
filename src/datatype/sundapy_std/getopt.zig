const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn getopt(args_dyn: anytype, shortopts_dyn: anytype, longopts_dyn: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const shortopts = toSlice(Dynamic.fromAny(shortopts_dyn));
    _ = longopts_dyn;

    var in_args = std.ArrayList([]const u8).empty;
    defer in_args.deinit(alloc);

    const d_args = Dynamic.fromAny(args_dyn);
    switch (d_args.value) {
        .list_type => |l| {
            for (l.items.items) |it| {
                in_args.append(alloc, toSlice(it)) catch {};
            }
        },
        .tuple_type => |t| {
            for (t.items) |it| {
                in_args.append(alloc, toSlice(it)) catch {};
            }
        },
        else => {},
    }

    var opts_list = std.ArrayList(Dynamic).empty;
    var rem_args = std.ArrayList(Dynamic).empty;

    var i: usize = 0;
    while (i < in_args.items.len) {
        const arg = in_args.items[i];
        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            while (i < in_args.items.len) : (i += 1) {
                rem_args.append(alloc, Dynamic.initStr(in_args.items[i])) catch {};
            }
            break;
        }

        if (arg.len > 1 and arg[0] == '-' and arg[1] != '-') {
            // Short option(s)
            var c_idx: usize = 1;
            var stopped = false;
            while (c_idx < arg.len) {
                const ch = arg[c_idx];
                const opt_slice = arg[c_idx .. c_idx + 1];
                const flag = std.fmt.allocPrint(alloc, "-{s}", .{opt_slice}) catch "-";
                
                // Check if shortopts has ch followed by ':'
                var req_arg = false;
                if (std.mem.indexOfScalar(u8, shortopts, ch)) |pos| {
                    if (pos + 1 < shortopts.len and shortopts[pos + 1] == ':') {
                        req_arg = true;
                    }
                }

                if (req_arg) {
                    var val: []const u8 = "";
                    if (c_idx + 1 < arg.len) {
                        val = arg[c_idx + 1 ..];
                    } else if (i + 1 < in_args.items.len) {
                        i += 1;
                        val = in_args.items[i];
                    }
                    opts_list.append(alloc, Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(flag), Dynamic.initStr(val) })) catch {};
                    stopped = true;
                    break;
                } else {
                    opts_list.append(alloc, Dynamic.initTuple(alloc, &[_]Dynamic{ Dynamic.initStr(flag), Dynamic.initStr("") })) catch {};
                    c_idx += 1;
                }
            }
            i += 1;
        } else {
            // First non-option arg in standard getopt stops parsing
            while (i < in_args.items.len) : (i += 1) {
                rem_args.append(alloc, Dynamic.initStr(in_args.items[i])) catch {};
            }
            break;
        }
    }

    return Dynamic.initTuple(alloc, &[_]Dynamic{
        Dynamic.initList(opts_list),
        Dynamic.initList(rem_args),
    });
}

pub const gnu_getopt = getopt;

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "getopt")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return getopt(a[0], a[1], if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "gnu_getopt")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return gnu_getopt(a[0], a[1], if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
