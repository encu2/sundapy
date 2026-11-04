const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const REGTYPE: u8 = '0';
pub const AREGTYPE: u8 = 0;
pub const LNKTYPE: u8 = '1';
pub const SYMTYPE: u8 = '2';
pub const CHRTYPE: u8 = '3';
pub const BLKTYPE: u8 = '4';
pub const DIRTYPE: u8 = '5';
pub const FIFOTYPE: u8 = '6';
pub const CONTTYPE: u8 = '7';

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub const TarInfo = struct {
    name: []const u8,
    size: usize,
    mtime: i64,
    mode: u32,
    typeflag: u8,
    offset: usize,

    pub fn isfile(self: TarInfo) bool { return self.typeflag == REGTYPE or self.typeflag == AREGTYPE; }
    pub fn isdir(self: TarInfo) bool { return self.typeflag == DIRTYPE; }
    pub fn issym(self: TarInfo) bool { return self.typeflag == SYMTYPE; }

    pub fn toDynamic(self: TarInfo, alloc: std.mem.Allocator) Dynamic {
        var d = Dynamic.initDict(alloc);
        const isf = self.isfile();
        const isd = self.isdir();
        const iss = self.issym();
        _ = d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
        _ = d.dictSet(Dynamic.initStr("name"), Dynamic.initStr(alloc.dupe(u8, self.name) catch self.name)) catch {};
        _ = d.dictSet(Dynamic.initStr("size"), Dynamic.initInt(@intCast(self.size))) catch {};
        _ = d.dictSet(Dynamic.initStr("mtime"), Dynamic.initInt(self.mtime)) catch {};
        _ = d.dictSet(Dynamic.initStr("mode"), Dynamic.initInt(self.mode)) catch {};
        _ = d.dictSet(Dynamic.initStr("type"), Dynamic.initInt(self.typeflag)) catch {};
        _ = d.dictSet(Dynamic.initStr("_isfile"), Dynamic.initBool(isf)) catch {};
        _ = d.dictSet(Dynamic.initStr("_isdir"), Dynamic.initBool(isd)) catch {};
        _ = d.dictSet(Dynamic.initStr("_issym"), Dynamic.initBool(iss)) catch {};
        _ = d.dictSet(Dynamic.initStr("isfile"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0 and a[0].value == .dict_type) ((a[0].dictGet(Dynamic.initStr("_isfile")) catch null) orelse Dynamic.initBool(false)) else Dynamic.initBool(false); } }.f } }) catch {};
        _ = d.dictSet(Dynamic.initStr("isdir"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0 and a[0].value == .dict_type) ((a[0].dictGet(Dynamic.initStr("_isdir")) catch null) orelse Dynamic.initBool(false)) else Dynamic.initBool(false); } }.f } }) catch {};
        _ = d.dictSet(Dynamic.initStr("issym"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return if (a.len > 0 and a[0].value == .dict_type) ((a[0].dictGet(Dynamic.initStr("_issym")) catch null) orelse Dynamic.initBool(false)) else Dynamic.initBool(false); } }.f } }) catch {};
        return d;
    }
};

fn parseOctal(buf: []const u8) usize {
    var val: usize = 0;
    for (buf) |c| {
        if (c >= '0' and c <= '7') {
            val = (val << 3) | (c - '0');
        } else if (c == 0 or c == ' ') {
            if (val > 0) break;
        }
    }
    return val;
}

pub const TarFile = struct {
    data: []const u8,
    alloc: std.mem.Allocator,
    members: std.ArrayList(TarInfo),

    pub fn init(alloc: std.mem.Allocator, data: []const u8) TarFile {
        var tf = TarFile{
            .data = data,
            .alloc = alloc,
            .members = std.ArrayList(TarInfo).empty,
        };
        tf.parseHeaders();
        return tf;
    }

    fn parseHeaders(self: *TarFile) void {
        var offset: usize = 0;
        while (offset + 512 <= self.data.len) {
            const block = self.data[offset .. offset + 512];
            var all_zero = true;
            for (block[0..100]) |c| {
                if (c != 0) { all_zero = false; break; }
            }
            if (all_zero) break;

            const name_end = std.mem.indexOfScalar(u8, block[0..100], 0) orelse 100;
            const name = block[0..name_end];
            const mode = parseOctal(block[100..108]);
            const size = parseOctal(block[124..136]);
            const mtime = parseOctal(block[136..148]);
            const typeflag = block[156];

            const member = TarInfo{
                .name = self.alloc.dupe(u8, name) catch name,
                .size = size,
                .mtime = @intCast(mtime),
                .mode = @intCast(mode),
                .typeflag = typeflag,
                .offset = offset + 512,
            };
            self.members.append(self.alloc, member) catch break;

            const blocks = (size + 511) / 512;
            offset += (1 + blocks) * 512;
        }
    }

    pub fn getnames(self: *const TarFile) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (self.members.items) |m| {
            list.append(self.alloc, Dynamic.initStr(m.name)) catch {};
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    }

    pub fn getmembers(self: *const TarFile) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        for (self.members.items) |m| {
            list.append(self.alloc, m.toDynamic(self.alloc)) catch {};
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
    }

    pub fn extractfile(self: *const TarFile, name_arg: anytype) Dynamic {
        const arg_d = Dynamic.fromAny(name_arg);
        const target = if (arg_d.value == .dict_type) toSlice((arg_d.dictGet(Dynamic.initStr("name")) catch null) orelse Dynamic.initStr("")) else toSlice(arg_d);
        for (self.members.items) |m| {
            if (std.mem.eql(u8, m.name, target)) {
                if (m.offset + m.size <= self.data.len) {
                    const slice = self.data[m.offset .. m.offset + m.size];
                    var d = Dynamic.initDict(self.alloc);
                    _ = d.dictSet(Dynamic.initStr("buf"), Dynamic{ .value = .{ .bytes_type = slice } }) catch {};
                    _ = d.dictSet(Dynamic.initStr("pos"), Dynamic.initInt(0)) catch {};
                    return d;
                }
            }
        }
        return Dynamic.initNone();
    }
};

pub fn is_tarfile(name_arg: anytype) bool {
    const p = toSlice(Dynamic.fromAny(name_arg));
    const alloc = std.heap.c_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    const content = dir.readFileAlloc(io, p, alloc, @enumFromInt(16 * 1024 * 1024)) catch return false;
    defer alloc.free(content);
    if (content.len < 512) return false;
    const magic = content[257..263];
    return std.mem.startsWith(u8, magic, "ustar");
}

pub fn open(name_arg: anytype, mode_arg: anytype) anyerror!Dynamic {
    _ = mode_arg;
    const p = toSlice(Dynamic.fromAny(name_arg));
    const alloc = std.heap.c_allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    const content = dir.readFileAlloc(io, p, alloc, @enumFromInt(256 * 1024 * 1024)) catch return error.OSError;

    const tf = try alloc.create(TarFile);
    tf.* = TarFile.init(alloc, content);

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("getnames"), Dynamic{ .value = .{ .func_type_slice = dyn_getnames } });
    _ = try d.dictSet(Dynamic.initStr("getmembers"), Dynamic{ .value = .{ .func_type_slice = dyn_getmembers } });
    _ = try d.dictSet(Dynamic.initStr("extractfile"), Dynamic{ .value = .{ .func_type_slice = dyn_extractfile } });
    _ = try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } });
    _ = try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(tf));
    return d;
}


fn dyn_getnames(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const tf: *TarFile = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                return tf.getnames();
            }
        }
    }
    return Dynamic.initNone();
}

fn dyn_getmembers(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const tf: *TarFile = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                return tf.getmembers();
            }
        }
    }
    return Dynamic.initNone();
}

fn dyn_extractfile(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 1 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
            if (ptr_dyn.value == .py_obj_type) {
                const tf: *TarFile = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                return tf.extractfile(args[1]);
            }
        }
    }
    return Dynamic.initNone();
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const m = if (args.len > 1) args[1] else Dynamic.initStr("r");
    return open(args[0], m);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    if (std.mem.eql(u8, attr, "is_tarfile")) return @import("datatype/dynamic.zig").toDynamicFunc(is_tarfile);
    if (std.mem.eql(u8, attr, "REGTYPE")) return Dynamic.initInt(REGTYPE);
    if (std.mem.eql(u8, attr, "DIRTYPE")) return Dynamic.initInt(DIRTYPE);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
