const std = @import("std");
const builtin = @import("builtin");
const Dynamic = @import("../dynamic.zig").Dynamic;
const arena = @import("../arena.zig");
const zig_obj = @import("zig_obj.zig");
const buffer_mod = @import("buffer.zig");

const is_linux = builtin.os.tag == .linux;
const linux = std.os.linux;

const FILE_BUF_SIZE: usize = 16384;

pub const FileHandle = struct {
    pub const __sundapy_class_name__: []const u8 = "TextIOWrapper";
    pub const __sundapy_prop_encoding = true;
    pub fn encoding(self: *const FileHandle) []const u8 {
        return if (self.is_binary) "" else "utf-8";
    }

    fd: i32 = -1,
    is_binary: bool = false,
    is_writable: bool = false,
    closed: bool = false,
    wpos: u32 = 0,
    rpos: u32 = 0,
    rlen: u32 = 0,
    wbuf: ?[]u8 = null,
    rbuf: ?[]u8 = null,

    fn freeBuffers(self: *FileHandle) void {
        if (self.wbuf) |wb| {
            arena.default_alloc.free(wb);
            self.wbuf = null;
        }
        if (self.rbuf) |rb| {
            arena.default_alloc.free(rb);
            self.rbuf = null;
        }
        self.wpos = 0;
        self.rpos = 0;
        self.rlen = 0;
    }

    fn writeAllFd(fd: i32, data: []const u8) anyerror!void {
        if (comptime !is_linux) return error.OSError;
        var off: usize = 0;
        while (off < data.len) {
            const rc = linux.write(fd, data[off..].ptr, data.len - off);
            const s: isize = @bitCast(rc);
            if (s < 0) {
                if (-s == 4) continue;
                return error.OSError;
            }
            if (s == 0) return error.OSError;
            off += @intCast(s);
        }
    }

    fn flushInternal(self: *FileHandle) anyerror!void {
        if (self.fd < 0 or self.wpos == 0) return;
        const wb = self.wbuf orelse return;
        try writeAllFd(self.fd, wb[0..self.wpos]);
        self.wpos = 0;
    }

    pub fn flush(self: *FileHandle) anyerror!Dynamic {
        if (self.closed) return error.ValueError;
        try self.flushInternal();
        return Dynamic.initNone();
    }

    pub fn close(self: *FileHandle) anyerror!Dynamic {
        if (self.closed) {
            self.freeBuffers();
            return Dynamic.initNone();
        }
        self.flushInternal() catch {};
        if (self.fd >= 0 and comptime is_linux) {
            _ = linux.close(self.fd);
        }
        self.fd = -1;
        self.closed = true;
        self.freeBuffers();
        return Dynamic.initNone();
    }

    pub fn deinit(self: *FileHandle) void {
        _ = self.close() catch {};
    }

    pub fn __enter__(self: *FileHandle) anyerror!Dynamic {
        if (self.closed) return error.ValueError;
        return zig_obj.initZigObjPtr(FileHandle, self);
    }

    pub fn __exit__(self: *FileHandle, _: []const Dynamic) anyerror!Dynamic {
        _ = try self.close();
        return Dynamic.initBool(false);
    }

    pub fn write(self: *FileHandle, data: Dynamic) anyerror!Dynamic {
        if (self.closed or !self.is_writable or self.fd < 0) return error.ValueError;
        const raw: []const u8 = if (self.is_binary)
            (buffer_mod.extractRawBytes(data) orelse return error.TypeError)
        else switch (data.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => return error.TypeError,
        };
        if (raw.len >= FILE_BUF_SIZE) {
            try self.flushInternal();
            try writeAllFd(self.fd, raw);
        } else {
            const wb = self.wbuf orelse blk: {
                const buf = try arena.default_alloc.alloc(u8, FILE_BUF_SIZE);
                self.wbuf = buf;
                break :blk buf;
            };
            if (self.wpos + raw.len > wb.len) try self.flushInternal();
            @memcpy(wb[self.wpos .. self.wpos + raw.len], raw);
            self.wpos += @intCast(raw.len);
        }
        return Dynamic.initInt(@intCast(raw.len));
    }

    pub fn writelines(self: *FileHandle, lines: Dynamic) anyerror!Dynamic {
        const n = lines.len();
        var i: usize = 0;
        while (i < n) : (i += 1) {
            _ = try self.write(lines.getItem(i));
        }
        return Dynamic.initNone();
    }

    fn refill(self: *FileHandle) anyerror!usize {
        if (comptime !is_linux) return 0;
        const rb = self.rbuf orelse blk: {
            const buf = try arena.default_alloc.alloc(u8, FILE_BUF_SIZE);
            self.rbuf = buf;
            break :blk buf;
        };
        while (true) {
            const rc = linux.read(self.fd, rb.ptr, rb.len);
            const s: isize = @bitCast(rc);
            if (s < 0) {
                if (-s == 4) continue;
                return error.OSError;
            }
            self.rpos = 0;
            self.rlen = @intCast(s);
            return self.rlen;
        }
    }

    pub fn read(self: *FileHandle, size_arg: Dynamic) anyerror!Dynamic {
        if (self.closed or self.fd < 0) return error.ValueError;
        const alloc = arena.alloc;
        const limit: ?usize = if (size_arg.isNone()) null else blk: {
            const iv = size_arg.toInt();
            break :blk if (iv < 0) null else @intCast(iv);
        };
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(alloc);
        if (limit == null and self.rpos == self.rlen and self.rbuf == null and comptime is_linux) {
            var tmp: [4096]u8 = undefined;
            tmp[0] = 0;
            while (true) {
                const rc = linux.read(self.fd, &tmp, tmp.len);
                const s: isize = @bitCast(rc);
                if (s < 0) {
                    if (-s == 4) continue;
                    return error.OSError;
                }
                if (s == 0) break;
                const n: usize = @intCast(s);
                if (out.items.len == 0 and n < tmp.len) {
                    const rc2 = linux.read(self.fd, tmp[n..].ptr, tmp.len - n);
                    const s2: isize = @bitCast(rc2);
                    if (s2 == 0) {
                        const slice = try alloc.dupe(u8, tmp[0..n]);
                        return if (self.is_binary) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice);
                    }
                    if (s2 > 0) {
                        try out.appendSlice(alloc, tmp[0 .. n + @as(usize, @intCast(s2))]);
                        continue;
                    }
                }
                try out.appendSlice(alloc, tmp[0..n]);
            }
            const slice = try out.toOwnedSlice(alloc);
            return if (self.is_binary) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice);
        }
        while (true) {
            if (limit) |lim| if (out.items.len >= lim) break;
            if (self.rpos < self.rlen) {
                const rb = self.rbuf.?;
                const avail = self.rlen - self.rpos;
                const take = if (limit) |lim| @min(avail, lim - out.items.len) else avail;
                try out.appendSlice(alloc, rb[self.rpos .. self.rpos + take]);
                self.rpos += @intCast(take);
                continue;
            }
            const got = try self.refill();
            if (got == 0) break;
        }
        const slice = try out.toOwnedSlice(alloc);
        return if (self.is_binary) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice);
    }

    pub fn readline(self: *FileHandle) anyerror!Dynamic {
        if (self.closed or self.fd < 0) return error.ValueError;
        const alloc = arena.alloc;
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(alloc);
        while (true) {
            if (self.rpos < self.rlen) {
                const rem = self.rbuf.?[self.rpos..self.rlen];
                if (std.mem.indexOfScalar(u8, rem, '\n')) |nl| {
                    try out.appendSlice(alloc, rem[0 .. nl + 1]);
                    self.rpos += @intCast(nl + 1);
                    break;
                }
                try out.appendSlice(alloc, rem);
                self.rpos = self.rlen;
                continue;
            }
            const got = try self.refill();
            if (got == 0) break;
        }
        const slice = try out.toOwnedSlice(alloc);
        return if (self.is_binary) Dynamic{ .value = .{ .bytes_type = slice } } else Dynamic.initStr(slice);
    }

    pub fn __iter__(self: *FileHandle) anyerror!Dynamic {
        if (self.closed) return error.ValueError;
        return zig_obj.initZigObjPtr(FileHandle, self);
    }

    pub fn __next__(self: *FileHandle) anyerror!Dynamic {
        const line = try self.readline();
        const l_len = if (line.value == .bytes_type) line.value.bytes_type.len else line.value.str_type.len;
        if (l_len == 0) return error.StopIteration;
        return line;
    }

    pub fn readlines(self: *FileHandle) anyerror!Dynamic {
        const alloc = arena.alloc;
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(alloc);
        while (true) {
            const line = try self.readline();
            const l_len = if (line.value == .bytes_type) line.value.bytes_type.len else line.value.str_type.len;
            if (l_len == 0) break;
            try list.append(alloc, line);
        }
        return Dynamic.initListWith(alloc, list);
    }
};

pub fn tryBuiltinOpen(alloc: std.mem.Allocator, args: []const Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const path = switch (args[0].value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .dict_type => |d| blk: {
            if (d.get(Dynamic.initStr("_path"))) |p| if (p.value == .str_type) break :blk p.value.str_type;
            return error.TypeError;
        },
        else => return error.TypeError,
    };
    const mode = if (args.len > 1 and args[1].value == .str_type) args[1].value.str_type else "r";
    const is_bin = std.mem.indexOfScalar(u8, mode, 'b') != null;
    const has_w = std.mem.indexOfScalar(u8, mode, 'w') != null;
    const has_a = std.mem.indexOfScalar(u8, mode, 'a') != null;
    const has_x = std.mem.indexOfScalar(u8, mode, 'x') != null;
    const has_plus = std.mem.indexOfScalar(u8, mode, '+') != null;

    var flags: linux.O = .{ .CLOEXEC = true };
    if (has_w) {
        flags.ACCMODE = if (has_plus) .RDWR else .WRONLY;
        flags.CREAT = true;
        flags.TRUNC = true;
    } else if (has_a) {
        flags.ACCMODE = if (has_plus) .RDWR else .WRONLY;
        flags.CREAT = true;
        flags.APPEND = true;
    } else if (has_x) {
        flags.ACCMODE = if (has_plus) .RDWR else .WRONLY;
        flags.CREAT = true;
        flags.EXCL = true;
    } else {
        flags.ACCMODE = if (has_plus) .RDWR else .RDONLY;
    }

    if (comptime !is_linux) return error.OSError;
    var stack_path: [512]u8 = undefined;
    var heap_path: ?[]u8 = null;
    defer if (heap_path) |hp| alloc.free(hp);
    const path_ptr: [*:0]const u8 = if (path.len < stack_path.len) blk: {
        @memcpy(stack_path[0..path.len], path);
        stack_path[path.len] = 0;
        break :blk @ptrCast(&stack_path);
    } else blk: {
        const pz = try alloc.alloc(u8, path.len + 1);
        heap_path = pz;
        @memcpy(pz[0..path.len], path);
        pz[path.len] = 0;
        break :blk @ptrCast(pz.ptr);
    };
    const rc = linux.open(path_ptr, flags, 0o666);
    const fd_i: isize = @bitCast(rc);
    if (fd_i < 0) return error.FileNotFoundError;

    const fh = try alloc.create(FileHandle);
    fh.* = .{
        .fd = @intCast(fd_i),
        .is_binary = is_bin,
        .is_writable = has_w or has_a or has_x or has_plus,
        .closed = false,
    };
    return zig_obj.initZigObjPtr(FileHandle, fh);
}

pub fn builtin_open(alloc: std.mem.Allocator, args: []const Dynamic) Dynamic {
    return tryBuiltinOpen(alloc, args) catch Dynamic.initNone();
}
