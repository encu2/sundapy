const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

inline fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub var cur_filename: []const u8 = "";
pub var cur_lineno: i64 = 0;
pub var cur_filelineno: i64 = 0;

pub fn filename() Dynamic { return Dynamic.initStr(cur_filename); }
pub fn fileno() i64 { return 0; }
pub fn lineno() i64 { return cur_lineno; }
pub fn filelineno() i64 { return cur_filelineno; }
pub fn isfirstline() bool { return cur_filelineno == 1; }
pub fn isstdin() bool { return cur_filename.len == 0 or std.mem.eql(u8, cur_filename, "-"); }
pub fn nextfile() void {}
pub fn close() void {}

fn fi_readline(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0 or a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const files = s.get(Dynamic.initStr("_files")) orelse return Dynamic.initStr("");
    var f_idx: usize = std.math.cast(usize, @max(0, (s.get(Dynamic.initStr("_f_idx")) orelse Dynamic.initInt(0)).toInt())) orelse return Dynamic.initStr("");
    var byte_pos: usize = std.math.cast(usize, @max(0, (s.get(Dynamic.initStr("_pos")) orelse Dynamic.initInt(0)).toInt())) orelse 0;

    while (f_idx < files.len()) {
        const fname = toSlice(files.getItem(f_idx));
        var content = toSlice(s.get(Dynamic.initStr("_cur_content")) orelse Dynamic.initStr(""));
        if (content.len == 0 and fname.len > 0 and std.mem.indexOfScalar(u8, fname, 0) == null) {
            var threaded = std.Io.Threaded.init(alloc, .{});
            defer threaded.deinit();
            const io = threaded.io();
            var cwd = std.Io.Dir.cwd();
            const data = cwd.readFileAlloc(io, fname, alloc, @enumFromInt(16 * 1024 * 1024)) catch "";
            s.put(Dynamic.initStr("_cur_content"), Dynamic.initStr(data)) catch {};
            content = data;
        }

        if (byte_pos < content.len) {
            const rem = content[byte_pos..];
            if (std.mem.indexOfScalar(u8, rem, '\n')) |nl| {
                const line = rem[0 .. nl + 1];
                s.put(Dynamic.initStr("_pos"), Dynamic.initInt(@intCast(byte_pos + nl + 1))) catch {};
                return Dynamic.initStr(try alloc.dupe(u8, line));
            } else {
                s.put(Dynamic.initStr("_pos"), Dynamic.initInt(@intCast(content.len))) catch {};
                return Dynamic.initStr(try alloc.dupe(u8, rem));
            }
        }
        f_idx += 1;
        byte_pos = 0;
        s.put(Dynamic.initStr("_f_idx"), Dynamic.initInt(@intCast(f_idx))) catch {};
        s.put(Dynamic.initStr("_pos"), Dynamic.initInt(0)) catch {};
        s.put(Dynamic.initStr("_cur_content"), Dynamic.initStr("")) catch {};
    }
    return Dynamic.initStr("");
}

fn fi_close(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len > 0 and a[0].value == .dict_type) {
        a[0].value.dict_type.put(Dynamic.initStr("closed"), Dynamic.initBool(true)) catch {};
    }
    return Dynamic.initNone();
}

fn fi_enter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    return a[0];
}

fn fi_exit(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = fi_close(alloc, a, null) catch {};
    return Dynamic.initBool(false);
}

fn fi_iter(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 1) return error.TypeError;
    return a[0];
}

fn fi_next(alloc: std.mem.Allocator, a: []const Dynamic, kw: ?Dynamic) anyerror!Dynamic {
    const line = try fi_readline(alloc, a, kw);
    if (toSlice(line).len == 0) return error.StopIteration;
    return line;
}

pub fn FileInput(files_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const fd = Dynamic.fromAny(files_arg);
    var flist = std.ArrayList(Dynamic).empty;
    if (fd.value == .list_type) {
        for (fd.value.list_type.items.items) |it| flist.append(alloc, it) catch {};
    } else if (fd.value == .str_type) {
        flist.append(alloc, fd) catch {};
    }

    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("_files"), Dynamic.initList(flist));
    d.setSubscript(Dynamic.initStr("_f_idx"), Dynamic.initInt(0));
    d.setSubscript(Dynamic.initStr("_pos"), Dynamic.initInt(0));
    d.setSubscript(Dynamic.initStr("_cur_content"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("closed"), Dynamic.initBool(false));
    d.setSubscript(Dynamic.initStr("readline"), Dynamic{ .value = .{ .func_type_slice = fi_readline } });
    d.setSubscript(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = fi_close } });
    d.setSubscript(Dynamic.initStr("__enter__"), Dynamic{ .value = .{ .func_type_slice = fi_enter } });
    d.setSubscript(Dynamic.initStr("__exit__"), Dynamic{ .value = .{ .func_type_slice = fi_exit } });
    d.setSubscript(Dynamic.initStr("__iter__"), Dynamic{ .value = .{ .func_type_slice = fi_iter } });
    d.setSubscript(Dynamic.initStr("__next__"), Dynamic{ .value = .{ .func_type_slice = fi_next } });
    return d;
}

pub fn input(files: anytype) Dynamic {
    return FileInput(files);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "filename")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return filename(); } }.f } };
    if (std.mem.eql(u8, attr, "lineno")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(lineno()); } }.f } };
    if (std.mem.eql(u8, attr, "filelineno")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initInt(filelineno()); } }.f } };
    if (std.mem.eql(u8, attr, "isfirstline")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(isfirstline()); } }.f } };
    if (std.mem.eql(u8, attr, "isstdin")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initBool(isstdin()); } }.f } };
    if (std.mem.eql(u8, attr, "input")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return input(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "close")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { close(); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "FileInput")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return FileInput(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
