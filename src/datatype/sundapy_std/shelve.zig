const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const pickle = @import("pickle.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        else => "",
    };
}

pub const Shelf = struct {
    filename: []const u8,
    dict: Dynamic,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, fn_str: []const u8) !Shelf {
        const d = Dynamic.initDict(alloc);
        var self = Shelf{
            .filename = try alloc.dupe(u8, fn_str),
            .dict = d,
            .alloc = alloc,
        };
        self.loadFromFile();
        return self;
    }

    fn loadFromFile(self: *Shelf) void {
        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const content = dir.readFileAlloc(io, self.filename, self.alloc, @enumFromInt(64 * 1024 * 1024)) catch return;
        defer self.alloc.free(content);
        if (pickle.loads(Dynamic{ .value = .{ .bytes_type = content } }) catch null) |loaded| {
            if (loaded.value == .dict_type) {
                self.dict.deinit();
                self.dict = loaded;
            }
        }
    }

    pub fn sync(self: *Shelf) void {
        if (pickle.dumps(self.dict, Dynamic.initInt(pickle.DEFAULT_PROTOCOL)) catch null) |b| {
            const bytes = toSlice(b);
            defer if (b.value == .bytes_type) self.alloc.free(bytes);
            var threaded = std.Io.Threaded.init(self.alloc, .{});
            defer threaded.deinit();
            const io = threaded.io();
            var dir = std.Io.Dir.cwd();
            dir.writeFile(io, .{ .sub_path = self.filename, .data = bytes }) catch {};
        }
    }

    pub fn close(self: *Shelf) void {
        self.sync();
    }
};

fn isInternalShelfKey(k: []const u8) bool {
    return std.mem.eql(u8, k, "__bind_methods__") or
        std.mem.eql(u8, k, "_ptr") or
        std.mem.eql(u8, k, "close") or
        std.mem.eql(u8, k, "sync") or
        std.mem.eql(u8, k, "get");
}

fn syncShelfDict(self_dict: Dynamic, sh: *Shelf) void {
    sh.dict.value.dict_type.map.clearRetainingCapacity();
    var it = self_dict.value.dict_type.map.iterator();
    while (it.next()) |entry| {
        const k = entry.value_ptr.key;
        if (k.value == .str_type and isInternalShelfKey(k.value.str_type)) continue;
        _ = sh.dict.dictSet(k, entry.value_ptr.value) catch {};
    }
    sh.sync();
}

pub fn open(filename_arg: anytype, flag_arg: anytype, protocol_arg: anytype, writeback_arg: anytype) anyerror!Dynamic {
    _ = flag_arg; _ = protocol_arg; _ = writeback_arg;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const alloc = std.heap.c_allocator;

    const sh = try alloc.create(Shelf);
    sh.* = try Shelf.init(alloc, fn_str);

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = dyn_close } });
    _ = try d.dictSet(Dynamic.initStr("sync"), Dynamic{ .value = .{ .func_type_slice = dyn_sync } });
    _ = try d.dictSet(Dynamic.initStr("get"), Dynamic{ .value = .{ .func_type_slice = dyn_get } });
    _ = try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(sh));
    var it = sh.dict.value.dict_type.map.iterator();
    while (it.next()) |entry| {
        _ = try d.dictSet(entry.value_ptr.key, entry.value_ptr.value);
    }
    return d;
}

fn dyn_close(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const sh: *Shelf = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                syncShelfDict(args[0], sh);
            }
        }
    }
    return Dynamic.initNone();
}

fn dyn_sync(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const sh: *Shelf = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                syncShelfDict(args[0], sh);
            }
        }
    }
    return Dynamic.initNone();
}

fn dyn_get(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 1 and args[0].value == .dict_type) {
        const def = if (args.len > 2) args[2] else Dynamic.initNone();
        if (args[1].value == .str_type and isInternalShelfKey(args[1].value.str_type)) return def;
        return (args[0].dictGet(args[1]) catch null) orelse def;
    }
    return Dynamic.initNone();
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const flag = if (args.len > 1) args[1] else Dynamic.initStr("c");
    const proto = if (args.len > 2) args[2] else Dynamic.initNone();
    const wb = if (args.len > 3) args[3] else Dynamic.initBool(false);
    return open(args[0], flag, proto, wb);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
