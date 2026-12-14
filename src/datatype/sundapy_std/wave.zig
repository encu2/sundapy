const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Error = error{
    WaveError,
    InvalidHeader,
    UnsupportedFormat,
    FileError,
};

pub const WaveParams = struct {
    nchannels: i64 = 1,
    sampwidth: i64 = 2,
    framerate: i64 = 44100,
    nframes: i64 = 0,
    comptype: []const u8 = "NONE",
    compname: []const u8 = "not compressed",

    pub fn toTuple(self: WaveParams, alloc: std.mem.Allocator) Dynamic {
        const items = alloc.alloc(Dynamic, 6) catch return Dynamic.initNone();
        items[0] = Dynamic.initInt(self.nchannels);
        items[1] = Dynamic.initInt(self.sampwidth);
        items[2] = Dynamic.initInt(self.framerate);
        items[3] = Dynamic.initInt(self.nframes);
        items[4] = Dynamic.initStr(self.comptype);
        items[5] = Dynamic.initStr(self.compname);
        return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
    }
};

pub const WaveReader = struct {
    params: WaveParams = .{},
    data: []const u8 = "",
    pos: usize = 0,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, bytes: []const u8) !WaveReader {
        var r = WaveReader{ .alloc = alloc };
        try r.parse(bytes);
        return r;
    }

    fn parse(self: *WaveReader, bytes: []const u8) !void {
        if (bytes.len < 12) return error.InvalidHeader;
        if (!std.mem.eql(u8, bytes[0..4], "RIFF")) return error.InvalidHeader;
        if (!std.mem.eql(u8, bytes[8..12], "WAVE")) return error.InvalidHeader;

        var idx: usize = 12;
        var found_fmt = false;
        var found_data = false;

        while (bytes.len - idx >= 8) {
            const chunk_id = bytes[idx .. idx + 4];
            const chunk_sz_u32 = std.mem.readInt(u32, bytes[idx + 4 .. idx + 8][0..4], .little);
            const chunk_sz = std.math.cast(usize, chunk_sz_u32) orelse break;
            idx += 8;
            if (chunk_sz > bytes.len - idx) break;

            if (std.mem.eql(u8, chunk_id, "fmt ")) {
                if (chunk_sz >= 16) {
                    const fmt_tag = std.mem.readInt(u16, bytes[idx .. idx + 2][0..2], .little);
                    if (fmt_tag != 1 and fmt_tag != 0xFFFE) return error.UnsupportedFormat;
                    const ch = std.mem.readInt(u16, bytes[idx + 2 .. idx + 4][0..2], .little);
                    const rate = std.mem.readInt(u32, bytes[idx + 4 .. idx + 8][0..4], .little);
                    const bits = std.mem.readInt(u16, bytes[idx + 14 .. idx + 16][0..2], .little);
                    if (ch == 0 or bits == 0) return error.UnsupportedFormat;

                    self.params.nchannels = @intCast(ch);
                    self.params.framerate = @intCast(rate);
                    self.params.sampwidth = @intCast((@as(u32, bits) + 7) / 8);
                    found_fmt = true;
                }
            } else if (std.mem.eql(u8, chunk_id, "data")) {
                self.data = bytes[idx .. idx + chunk_sz];
                const frame_size: usize = @intCast(@max(1, self.params.nchannels * self.params.sampwidth));
                self.params.nframes = @intCast(chunk_sz / frame_size);
                found_data = true;
            }
            idx += chunk_sz;
            if ((chunk_sz & 1) == 1 and idx < bytes.len) idx += 1;
        }
        if (!found_fmt or !found_data) return error.InvalidHeader;
    }

    pub fn readframes(self: *WaveReader, n: i64) []const u8 {
        const frame_size: usize = @intCast(@max(1, self.params.nchannels * self.params.sampwidth));
        const max_n = @as(i64, @intCast(self.params.nframes)) - @as(i64, @intCast(self.pos));
        const to_read = @max(0, @min(n, max_n));
        const byte_count = @as(usize, @intCast(to_read)) * frame_size;
        const start = self.pos * frame_size;
        if (start >= self.data.len) return "";
        const end = @min(start + byte_count, self.data.len);
        self.pos += @intCast(to_read);
        return self.data[start..end];
    }
};

pub const WaveWriter = struct {
    params: WaveParams = .{},
    frames: std.ArrayList(u8),
    filename: []const u8 = "",
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, fn_str: []const u8) WaveWriter {
        return .{
            .alloc = alloc,
            .filename = alloc.dupe(u8, fn_str) catch "",
            .frames = std.ArrayList(u8).empty,
        };
    }

    pub fn writeframes(self: *WaveWriter, data: []const u8) void {
        self.frames.appendSlice(self.alloc, data) catch {};
        const frame_size: usize = @intCast(@max(1, self.params.nchannels * self.params.sampwidth));
        self.params.nframes = @intCast(self.frames.items.len / frame_size);
    }

    pub fn close(self: *WaveWriter) void {
        if (self.filename.len == 0 or std.mem.indexOfScalar(u8, self.filename, 0) != null) return;
        const alloc = self.alloc;
        const data_sz = std.math.cast(u32, self.frames.items.len) orelse return;
        const riff_sz = std.math.add(u32, 36, data_sz) catch return;
        const rate = std.math.cast(u32, self.params.framerate) orelse return;
        const ch = std.math.cast(u16, self.params.nchannels) orelse return;
        const sw_u16 = std.math.cast(u16, self.params.sampwidth) orelse return;
        if (ch == 0 or sw_u16 == 0 or rate == 0) return;
        const bits = std.math.mul(u16, sw_u16, 8) catch return;
        const block_align = std.math.mul(u16, ch, sw_u16) catch return;
        const byte_rate = std.math.mul(u32, rate, block_align) catch return;

        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(alloc);

        buf.appendSlice(alloc, "RIFF") catch return;
        var u32_b: [4]u8 = undefined;
        std.mem.writeInt(u32, &u32_b, riff_sz, .little);
        buf.appendSlice(alloc, &u32_b) catch return;
        buf.appendSlice(alloc, "WAVEfmt ") catch return;
        std.mem.writeInt(u32, &u32_b, 16, .little);
        buf.appendSlice(alloc, &u32_b) catch return;

        var u16_b: [2]u8 = undefined;
        std.mem.writeInt(u16, &u16_b, 1, .little); // PCM
        buf.appendSlice(alloc, &u16_b) catch return;
        std.mem.writeInt(u16, &u16_b, ch, .little);
        buf.appendSlice(alloc, &u16_b) catch return;
        std.mem.writeInt(u32, &u32_b, rate, .little);
        buf.appendSlice(alloc, &u32_b) catch return;
        std.mem.writeInt(u32, &u32_b, byte_rate, .little);
        buf.appendSlice(alloc, &u32_b) catch return;
        std.mem.writeInt(u16, &u16_b, block_align, .little);
        buf.appendSlice(alloc, &u16_b) catch return;
        std.mem.writeInt(u16, &u16_b, bits, .little);
        buf.appendSlice(alloc, &u16_b) catch return;

        buf.appendSlice(alloc, "data") catch return;
        std.mem.writeInt(u32, &u32_b, data_sz, .little);
        buf.appendSlice(alloc, &u32_b) catch return;
        buf.appendSlice(alloc, self.frames.items) catch return;

        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        dir.writeFile(io, .{ .sub_path = self.filename, .data = buf.items }) catch {};
    }
};

var last_reader: ?*WaveReader = null;
var last_writer: ?*WaveWriter = null;

fn dyn_r_getnchannels(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return Dynamic.initInt(r.params.nchannels);
    return Dynamic.initInt(1);
}
fn dyn_r_getsampwidth(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return Dynamic.initInt(r.params.sampwidth);
    return Dynamic.initInt(2);
}
fn dyn_r_getframerate(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return Dynamic.initInt(r.params.framerate);
    return Dynamic.initInt(44100);
}
fn dyn_r_getnframes(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return Dynamic.initInt(r.params.nframes);
    return Dynamic.initInt(0);
}
fn dyn_r_getcomptype(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr("NONE");
}
fn dyn_r_getcompname(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initStr("not compressed");
}
fn dyn_r_getparams(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return r.params.toTuple(alloc);
    return (WaveParams{}).toTuple(alloc);
}
fn dyn_r_readframes(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const n = if (args.len > 0) args[0].toInt() else 1;
    if (last_reader) |r| {
        const slice = r.readframes(n);
        return Dynamic{ .value = .{ .bytes_type = slice } };
    }
    return Dynamic{ .value = .{ .bytes_type = "" } };
}
fn dyn_r_setpos(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| {
        const pos = if (args.len > 0) args[0].toInt() else 0;
        r.pos = @intCast(@max(0, @min(pos, r.params.nframes)));
    }
    return Dynamic.initNone();
}
fn dyn_r_tell(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_reader) |r| return Dynamic.initInt(@intCast(r.pos));
    return Dynamic.initInt(0);
}
fn dyn_r_close(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initNone();
}

fn dyn_w_setnchannels(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| if (args.len > 0) { w.params.nchannels = args[0].toInt(); };
    return Dynamic.initNone();
}
fn dyn_w_setsampwidth(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| if (args.len > 0) { w.params.sampwidth = args[0].toInt(); };
    return Dynamic.initNone();
}
fn dyn_w_setframerate(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| if (args.len > 0) { w.params.framerate = args[0].toInt(); };
    return Dynamic.initNone();
}
fn dyn_w_setnframes(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| if (args.len > 0) { w.params.nframes = args[0].toInt(); };
    return Dynamic.initNone();
}
fn dyn_w_setparams(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| {
        if (args.len > 0 and args[0].value == .tuple_type and args[0].value.tuple_type.items.len >= 4) {
            const it = args[0].value.tuple_type.items;
            w.params.nchannels = it[0].toInt();
            w.params.sampwidth = it[1].toInt();
            w.params.framerate = it[2].toInt();
            w.params.nframes = it[3].toInt();
        }
    }
    return Dynamic.initNone();
}
fn dyn_w_writeframes(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| {
        if (args.len > 0) {
            const bytes: []const u8 = switch (args[0].value) {
                .bytes_type => |b| b,
                .str_type => |s| s,
                else => "",
            };
            w.writeframes(bytes);
        }
    }
    return Dynamic.initNone();
}
fn dyn_w_close(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_writer) |w| w.close();
    return Dynamic.initNone();
}

pub fn make_wave_read(alloc: std.mem.Allocator, r_ptr: *WaveReader) Dynamic {
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("getnchannels"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getnchannels } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getsampwidth"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getsampwidth } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getframerate"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getframerate } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getnframes"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getnframes } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getcomptype"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getcomptype } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getcompname"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getcompname } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("getparams"), Dynamic{ .value = .{ .func_type_slice = dyn_r_getparams } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("readframes"), Dynamic{ .value = .{ .func_type_slice = dyn_r_readframes } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("setpos"), Dynamic{ .value = .{ .func_type_slice = dyn_r_setpos } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("tell"), Dynamic{ .value = .{ .func_type_slice = dyn_r_tell } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = dyn_r_close } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(r_ptr)) catch {};
    return d;
}

pub fn make_wave_write(alloc: std.mem.Allocator, w_ptr: *WaveWriter) Dynamic {
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("setnchannels"), Dynamic{ .value = .{ .func_type_slice = dyn_w_setnchannels } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("setsampwidth"), Dynamic{ .value = .{ .func_type_slice = dyn_w_setsampwidth } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("setframerate"), Dynamic{ .value = .{ .func_type_slice = dyn_w_setframerate } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("setnframes"), Dynamic{ .value = .{ .func_type_slice = dyn_w_setnframes } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("setparams"), Dynamic{ .value = .{ .func_type_slice = dyn_w_setparams } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("writeframes"), Dynamic{ .value = .{ .func_type_slice = dyn_w_writeframes } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = dyn_w_close } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(w_ptr)) catch {};
    return d;
}

pub fn open(file_arg: anytype, mode_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const file_d = Dynamic.fromAny(file_arg);
    const mode_d = Dynamic.fromAny(mode_arg);
    const mode_str: []const u8 = switch (mode_d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "rb",
    };
    const is_write = std.mem.indexOfScalar(u8, mode_str, 'w') != null;

    if (is_write) {
        const fn_str: []const u8 = switch (file_d.value) {
            .str_type => |s| s,
            .bytes_type => |b| b,
            else => "",
        };
        const w_ptr = alloc.create(WaveWriter) catch return Dynamic.initNone();
        w_ptr.* = WaveWriter.init(alloc, fn_str);
        last_writer = w_ptr;
        return make_wave_write(alloc, w_ptr);
    } else {
        var content: []const u8 = "";
        switch (file_d.value) {
            .str_type, .bytes_type => {
                const fn_str = switch (file_d.value) {
                    .str_type => |s| s,
                    .bytes_type => |b| b,
                    else => unreachable,
                };
                var threaded = std.Io.Threaded.init(alloc, .{});
                defer threaded.deinit();
                const io = threaded.io();
                var dir = std.Io.Dir.cwd();
                content = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(256 * 1024 * 1024)) catch "";
            },
            else => {},
        }
        const r_ptr = alloc.create(WaveReader) catch return Dynamic.initNone();
        r_ptr.* = WaveReader.init(alloc, content) catch WaveReader{ .alloc = alloc };
        last_reader = r_ptr;
        return make_wave_read(alloc, r_ptr);
    }
}

pub fn Wave_read_ctor(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const f = if (args.len > 0) args[0] else Dynamic.initStr("");
    return open(f, Dynamic.initStr("rb"));
}

pub fn Wave_write_ctor(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const f = if (args.len > 0) args[0] else Dynamic.initStr("");
    return open(f, Dynamic.initStr("wb"));
}

pub fn dyn_open(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    const mode = if (args.len > 1) args[1] else Dynamic.initStr("rb");
    return open(args[0], mode);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    if (std.mem.eql(u8, attr, "Wave_read")) return Dynamic{ .value = .{ .func_type_slice = Wave_read_ctor } };
    if (std.mem.eql(u8, attr, "Wave_write")) return Dynamic{ .value = .{ .func_type_slice = Wave_write_ctor } };
    if (std.mem.eql(u8, attr, "Error")) return Dynamic.initStr("WaveError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
