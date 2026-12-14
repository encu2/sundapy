const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub const MboxState = struct {
    filename: []const u8,
    messages: std.ArrayList([]const u8),
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator, fn_str: []const u8) MboxState {
        var self = MboxState{
            .filename = alloc.dupe(u8, fn_str) catch "",
            .messages = std.ArrayList([]const u8).empty,
            .alloc = alloc,
        };
        self.load();
        return self;
    }

    fn load(self: *MboxState) void {
        if (self.filename.len == 0 or std.mem.indexOfScalar(u8, self.filename, 0) != null) return;
        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const content = dir.readFileAlloc(io, self.filename, self.alloc, @enumFromInt(64 * 1024 * 1024)) catch return;
        defer self.alloc.free(content);
        if (std.mem.trim(u8, content, " \t\r\n").len == 0) return;

        var cur_msg = std.ArrayList(u8).empty;
        defer cur_msg.deinit(self.alloc);

        var it = std.mem.splitScalar(u8, content, '\n');
        while (it.next()) |line| {
            if (std.mem.startsWith(u8, line, "From ")) {
                if (cur_msg.items.len > 0) {
                    const dup = self.alloc.dupe(u8, cur_msg.items) catch break;
                    self.messages.append(self.alloc, dup) catch break;
                    cur_msg.clearRetainingCapacity();
                }
            }
            cur_msg.appendSlice(self.alloc, line) catch break;
            cur_msg.append(self.alloc, '\n') catch break;
        }
        if (cur_msg.items.len > 0) {
            const dup = self.alloc.dupe(u8, cur_msg.items) catch return;
            self.messages.append(self.alloc, dup) catch {};
        }
    }

    pub fn sync(self: *MboxState) void {
        if (self.filename.len == 0 or std.mem.indexOfScalar(u8, self.filename, 0) != null) return;
        var out = std.ArrayList(u8).empty;
        defer out.deinit(self.alloc);

        for (self.messages.items) |msg| {
            out.appendSlice(self.alloc, msg) catch break;
            if (!std.mem.endsWith(u8, msg, "\n")) {
                out.append(self.alloc, '\n') catch break;
            }
        }

        var threaded = std.Io.Threaded.init(self.alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        dir.writeFile(io, .{ .sub_path = self.filename, .data = out.items }) catch {};
    }

    pub fn add(self: *MboxState, msg: []const u8) i64 {
        const key = @as(i64, @intCast(self.messages.items.len));
        const dup = self.alloc.dupe(u8, msg) catch return key;
        self.messages.append(self.alloc, dup) catch {
            self.alloc.free(dup);
            return key;
        };
        self.sync();
        return key;
    }

    pub fn remove(self: *MboxState, key: i64) void {
        const idx = std.math.cast(usize, key) orelse return;
        if (idx < self.messages.items.len) {
            const old = self.messages.orderedRemove(idx);
            self.alloc.free(old);
            self.sync();
        }
    }

    pub fn get(self: *MboxState, key: i64) ?[]const u8 {
        const idx = std.math.cast(usize, key) orelse return null;
        if (idx < self.messages.items.len) {
            return self.messages.items[idx];
        }
        return null;
    }
};

var last_mbox: std.atomic.Value(?*MboxState) = .init(null);

fn dyn_mbox_add(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_mbox.load(.acquire)) |mb| {
        if (args.len > 0) {
            const s = toSlice(args[0]);
            return Dynamic.initInt(mb.add(s));
        }
    }
    return Dynamic.initInt(0);
}

fn dyn_mbox_remove(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_mbox.load(.acquire)) |mb| {
        if (args.len > 0) mb.remove(args[0].toInt());
    }
    return Dynamic.initNone();
}

fn dyn_mbox_get(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_mbox.load(.acquire)) |mb| {
        if (args.len > 0) {
            if (mb.get(args[0].toInt())) |msg| return Dynamic.initStr(msg);
        }
    }
    return Dynamic.initNone();
}

fn dyn_mbox_keys(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var list = std.ArrayList(Dynamic).empty;
    if (last_mbox.load(.acquire)) |mb| {
        for (0..mb.messages.items.len) |idx| {
            try list.append(alloc, Dynamic.initInt(@intCast(idx)));
        }
    }
    return Dynamic.initList(list);
}

fn dyn_mbox_values(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var list = std.ArrayList(Dynamic).empty;
    if (last_mbox.load(.acquire)) |mb| {
        for (mb.messages.items) |msg| {
            try list.append(alloc, Dynamic.initStr(msg));
        }
    }
    return Dynamic.initList(list);
}

fn dyn_mbox_items(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var list = std.ArrayList(Dynamic).empty;
    if (last_mbox.load(.acquire)) |mb| {
        for (mb.messages.items, 0..) |msg, idx| {
            const pair = alloc.alloc(Dynamic, 2) catch break;
            pair[0] = Dynamic.initInt(@intCast(idx));
            pair[1] = Dynamic.initStr(msg);
            list.append(alloc, Dynamic{ .value = .{ .tuple_type = .{ .items = pair, .allocator = alloc } } }) catch {
                alloc.free(pair);
                break;
            };
        }
    }
    return Dynamic.initList(list);
}

fn dyn_mbox_lock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initNone();
}

fn dyn_mbox_unlock(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return Dynamic.initNone();
}

fn dyn_mbox_close(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (last_mbox.load(.acquire)) |mb| mb.sync();
    return Dynamic.initNone();
}

pub fn makeMbox(alloc: std.mem.Allocator, path: []const u8) Dynamic {
    const ptr = alloc.create(MboxState) catch return Dynamic.initNone();
    ptr.* = MboxState.init(alloc, path);
    last_mbox.store(ptr, .release);

    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("add"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_add } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("remove"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_remove } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("get"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_get } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("keys"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_keys } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("values"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_values } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("items"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_items } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("lock"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_lock } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("unlock"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_unlock } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = dyn_mbox_close } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(ptr)) catch {};
    return d;
}

pub fn mbox(path_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const path = toSlice(Dynamic.fromAny(path_arg));
    return makeMbox(alloc, path);
}

pub const Maildir = mbox;
pub const Mailbox = mbox;
pub const MH = mbox;
pub const Babyl = mbox;
pub const MMDF = mbox;

fn dyn_mbox_ctor(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const path = if (args.len > 0) toSlice(args[0]) else "";
    return makeMbox(alloc, path);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "mbox")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    if (std.mem.eql(u8, attr, "Maildir")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    if (std.mem.eql(u8, attr, "Mailbox")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    if (std.mem.eql(u8, attr, "MH")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    if (std.mem.eql(u8, attr, "Babyl")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    if (std.mem.eql(u8, attr, "MMDF")) return Dynamic{ .value = .{ .func_type_slice = dyn_mbox_ctor } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
