const std = @import("std");
const Dynamic = @import("dynamic.zig").Dynamic;

extern "c" fn fopen(filename: [*c]const u8, modes: [*c]const u8) ?*anyopaque;
extern "c" fn fclose(stream: ?*anyopaque) c_int;
extern "c" fn fread(ptr: [*c]u8, size: usize, n: usize, stream: ?*anyopaque) usize;
extern "c" fn fwrite(ptr: [*c]const u8, size: usize, n: usize, stream: ?*anyopaque) usize;
extern "c" fn fseek(stream: ?*anyopaque, offset: c_long, whence: c_int) c_int;

pub fn dictGetAbiAttribute(self: Dynamic, attr: []const u8) Dynamic {
    if (self.value.dict_type.get(Dynamic.initStr(attr))) |val| {
        if (val.value == .func_type_slice and self.value.dict_type.get(Dynamic.initStr("__bind_methods__")) != null) {
            var d = self;
            d.value.dict_type.last_attr = attr;
            return d;
        }
        return val;
    }
    if (self.value.dict_type.get(Dynamic.initStr("__getattr__"))) |ga_fn| {
        if (ga_fn.value == .func_type_slice) {
            const args = [_]Dynamic{ self, Dynamic.initStr(attr) };
            if (ga_fn.value.func_type_slice(std.heap.c_allocator, &args, null) catch null) |res| {
                if (res.value != .none_type) return res;
            }
        }
    }
    var d = self;
    d.value.dict_type.last_attr = attr;
    const dict_methods = [_][]const u8{
        "values", "update", "items", "keys", "get", "pop", "clear", "copy",
        "setdefault", "popitem", "read", "write", "close", "getvalue",
        "seek", "tell", "tolist", "put", "qsize", "empty", "full",
        "__aenter__", "__aexit__", "__enter__", "__exit__",
    };
    for (dict_methods) |m| {
        if (std.mem.eql(u8, attr, m)) return d;
    }
    return Dynamic.initNone();
}

fn callBoundSlice(self: Dynamic, fn_ptr: *const fn (std.mem.Allocator, []const Dynamic, ?Dynamic) anyerror!Dynamic, alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    var clean_self = self;
    clean_self.value.dict_type.last_attr = "";
    if (args.len < 16) {
        var stack_args: [16]Dynamic = undefined;
        stack_args[0] = clean_self;
        if (args.len > 0) @memcpy(stack_args[1 .. 1 + args.len], args);
        return fn_ptr(alloc, stack_args[0 .. 1 + args.len], kwargs);
    }
    const heap_args = try alloc.alloc(Dynamic, args.len + 1);
    defer alloc.free(heap_args);
    heap_args[0] = clean_self;
    @memcpy(heap_args[1..], args);
    return fn_ptr(alloc, heap_args, kwargs);
}

pub fn dictBuiltinCall(self: Dynamic, alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    const attr = self.value.dict_type.last_attr;
    const bind = self.value.dict_type.get(Dynamic.initStr("__bind_methods__")) != null;
    if (bind and attr.len > 0) {
        if (self.value.dict_type.get(Dynamic.initStr(attr))) |m_fn| {
            if (m_fn.value == .func_type_slice) {
                return callBoundSlice(self, m_fn.value.func_type_slice, alloc, args, kwargs);
            }
        }
    }
    if (self.value.dict_type.get(Dynamic.initStr("__call__"))) |call_fn| {
        if (attr.len == 0 or std.mem.eql(u8, attr, "__call__")) {
            if (bind and call_fn.value == .func_type_slice) {
                return callBoundSlice(self, call_fn.value.func_type_slice, alloc, args, kwargs);
            }
            return call_fn.builtin_call(alloc, args, kwargs);
        }
    }
    if (std.mem.eql(u8, attr, "values")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        var list = std.ArrayList(Dynamic).empty;
        var it = self.value.dict_type.map.iterator();
        while (it.next()) |entry| try list.append(alloc, entry.value_ptr.value);
        return Dynamic.initList(list);
    } else if (std.mem.eql(u8, attr, "keys")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        var list = std.ArrayList(Dynamic).empty;
        var it = self.value.dict_type.map.iterator();
        while (it.next()) |entry| try list.append(alloc, entry.value_ptr.key);
        return Dynamic.initList(list);
    } else if (std.mem.eql(u8, attr, "items")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        var list = std.ArrayList(Dynamic).empty;
        var it = self.value.dict_type.map.iterator();
        while (it.next()) |entry| {
            const pair = [_]Dynamic{ entry.value_ptr.key, entry.value_ptr.value };
            const tuple = try @import("sequence/list.zig").Tuple.init(alloc, &pair);
            try list.append(alloc, Dynamic{ .value = .{ .tuple_type = tuple } });
        }
        return Dynamic.initList(list);
    } else if (std.mem.eql(u8, attr, "get")) {
        if (self.value.dict_type.get(Dynamic.initStr("_queue_items"))) |items_dyn| {
            if (items_dyn.value == .list_type) {
                var l = items_dyn.value.list_type;
                if (l.items.items.len > 0) {
                    const item = l.items.orderedRemove(0);
                    try self.value.dict_type.put(Dynamic.initStr("_queue_items"), Dynamic{ .value = .{ .list_type = l } });
                    return item;
                }
                return Dynamic.initNone();
            }
        }
        if (args.len > 0) {
            if (self.value.dict_type.get(args[0])) |val| return val;
        }
        if (args.len > 1) return args[1];
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "put")) {
        if (args.len > 0) {
            if (self.value.dict_type.get(Dynamic.initStr("_queue_items"))) |items_dyn| {
                if (items_dyn.value == .list_type) {
                    var l = items_dyn.value.list_type;
                    try l.items.append(alloc, args[0]);
                    try self.value.dict_type.put(Dynamic.initStr("_queue_items"), Dynamic{ .value = .{ .list_type = l } });
                    return Dynamic.initNone();
                }
            }
        }
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "qsize")) {
        if (self.value.dict_type.get(Dynamic.initStr("_queue_items"))) |items_dyn| {
            if (items_dyn.value == .list_type) {
                return Dynamic.initInt(@intCast(items_dyn.value.list_type.items.items.len));
            }
        }
        return Dynamic.initInt(0);
    } else if (std.mem.eql(u8, attr, "empty")) {
        if (self.value.dict_type.get(Dynamic.initStr("_queue_items"))) |items_dyn| {
            if (items_dyn.value == .list_type) {
                return Dynamic.initBool(items_dyn.value.list_type.items.items.len == 0);
            }
        }
        return Dynamic.initBool(true);
    } else if (std.mem.eql(u8, attr, "full")) {
        if (self.value.dict_type.get(Dynamic.initStr("_queue_items"))) |items_dyn| {
            if (items_dyn.value == .list_type) {
                const maxsize_dyn = self.value.dict_type.get(Dynamic.initStr("_queue_maxsize"));
                if (maxsize_dyn) |m| {
                    if (m.value == .i64_type and m.value.i64_type > 0) {
                        return Dynamic.initBool(items_dyn.value.list_type.items.items.len >= @as(usize, @intCast(m.value.i64_type)));
                    }
                }
            }
        }
        return Dynamic.initBool(false);
    } else if (std.mem.eql(u8, attr, "pop")) {
        if (args.len > 0) {
            const k = args[0];
            if (self.value.dict_type.get(k)) |val| {
                _ = self.value.dict_type.remove(k);
                return val;
            }
        }
        if (args.len > 1) return args[1];
        return error.KeyError;
    } else if (std.mem.eql(u8, attr, "update")) {
        if (args.len > 0) {
            const arg = args[0];
            if (arg.value == .list_type) {
                for (arg.value.list_type.items.items) |item| {
                    if (item.value == .list_type and item.value.list_type.items.items.len >= 2) {
                        try self.value.dict_type.put(item.value.list_type.items.items[0], item.value.list_type.items.items[1]);
                    } else if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                        try self.value.dict_type.put(item.value.tuple_type.items[0], item.value.tuple_type.items[1]);
                    }
                }
            } else if (arg.value == .dict_type) {
                arg.value.dict_type.lock();
                defer arg.value.dict_type.unlock();
                var it = arg.value.dict_type.map.iterator();
                while (it.next()) |entry| try self.value.dict_type.put(entry.value_ptr.key, entry.value_ptr.value);
            }
        }
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "clear")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        self.value.dict_type.map.clearRetainingCapacity();
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "copy")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        const new_dict = Dynamic.initDict(alloc);
        var it = self.value.dict_type.map.iterator();
        while (it.next()) |entry| try new_dict.value.dict_type.put(entry.value_ptr.key, entry.value_ptr.value);
        return new_dict;
    } else if (std.mem.eql(u8, attr, "setdefault")) {
        if (args.len > 0) {
            const k = args[0];
            if (self.value.dict_type.get(k)) |val| return val;
            const default_val = if (args.len > 1) args[1] else Dynamic.initNone();
            try self.value.dict_type.put(k, default_val);
            return default_val;
        }
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "popitem")) {
        self.value.dict_type.lock();
        defer self.value.dict_type.unlock();
        var it = self.value.dict_type.map.iterator();
        if (it.next()) |entry| {
            const k = entry.value_ptr.key;
            const v = entry.value_ptr.value;
            const map_key = entry.key_ptr.*;
            const pair = [_]Dynamic{ k, v };
            const tuple = try @import("sequence/list.zig").Tuple.init(alloc, &pair);
            _ = self.value.dict_type.map.remove(map_key);
            return Dynamic{ .value = .{ .tuple_type = tuple } };
        }
        return error.KeyError;
    } else if (std.mem.eql(u8, attr, "__aenter__") or std.mem.eql(u8, attr, "__enter__")) {
        return self;
    } else if (std.mem.eql(u8, attr, "__aexit__") or std.mem.eql(u8, attr, "__exit__")) {
        return Dynamic.initNone();
    } else if (std.mem.eql(u8, attr, "read")) {
        if (self.value.dict_type.get(Dynamic.initStr("path"))) |path_dyn| {
            if (path_dyn.value == .str_type) {
                const path = path_dyn.value.str_type;
                var path_buf: [1024]u8 = undefined;
                if (path.len >= 1023) return Dynamic.initStr("");
                @memcpy(path_buf[0..path.len], path);
                path_buf[path.len] = 0;
                const f_handle = fopen(@ptrCast(&path_buf), "rb") orelse return Dynamic.initStr("");
                defer _ = fclose(f_handle);
                var current_offset: usize = 0;
                if (self.value.dict_type.get(Dynamic.initStr("offset"))) |off_dyn| {
                    if (off_dyn.value == .i64_type) current_offset = @intCast(@max(0, off_dyn.value.i64_type));
                }
                _ = fseek(f_handle, @intCast(current_offset), 0);
                var read_limit: usize = 5120000;
                if (args.len > 0 and args[0].value == .i64_type) read_limit = @intCast(@max(0, args[0].value.i64_type));
                const buf = try alloc.alloc(u8, read_limit);
                const mode_dyn = self.value.dict_type.get(Dynamic.initStr("mode"));
                const is_binary = if (mode_dyn) |m| (m.value == .str_type and std.mem.indexOfScalar(u8, m.value.str_type, 'b') != null) else false;
                const bytes_read = fread(buf.ptr, 1, read_limit, f_handle);
                if (bytes_read == 0) return if (is_binary) Dynamic{ .value = .{ .bytes_type = "" } } else Dynamic.initStr("");
                try self.value.dict_type.put(Dynamic.initStr("offset"), Dynamic.initInt(@intCast(current_offset + bytes_read)));
                return if (is_binary) Dynamic{ .value = .{ .bytes_type = buf[0..bytes_read] } } else Dynamic.initStr(buf[0..bytes_read]);
            }
        } else if (self.value.dict_type.get(Dynamic.initStr("buf"))) |buf_dyn| {
            var pos: usize = 0;
            if (self.value.dict_type.get(Dynamic.initStr("pos"))) |pos_dyn| {
                if (pos_dyn.value == .i64_type) pos = @intCast(@max(0, pos_dyn.value.i64_type));
            }
            const slice: []const u8 = switch (buf_dyn.value) { .str_type => |s| s, .bytes_type => |b| b, else => "" };
            var limit: usize = slice.len;
            if (args.len > 0 and args[0].value == .i64_type and args[0].value.i64_type >= 0) limit = @intCast(args[0].value.i64_type);
            const start = @min(pos, slice.len);
            const end = @min(start + limit, slice.len);
            try self.value.dict_type.put(Dynamic.initStr("pos"), Dynamic.initInt(@intCast(end)));
            const chunk = slice[start..end];
            return if (buf_dyn.value == .bytes_type) Dynamic{ .value = .{ .bytes_type = chunk } } else Dynamic.initStr(chunk);
        }
        return Dynamic.initStr("");
    } else if (std.mem.eql(u8, attr, "getvalue")) {
        return self.value.dict_type.get(Dynamic.initStr("buf")) orelse Dynamic.initStr("");
    } else if (std.mem.eql(u8, attr, "seek")) {
        if (args.len > 0 and args[0].value == .i64_type) {
            try self.value.dict_type.put(Dynamic.initStr("pos"), args[0]);
            return args[0];
        }
        return Dynamic.initInt(0);
    } else if (std.mem.eql(u8, attr, "tell")) {
        return self.value.dict_type.get(Dynamic.initStr("pos")) orelse Dynamic.initInt(0);
    } else if (std.mem.eql(u8, attr, "tolist")) {
        return self.value.dict_type.get(Dynamic.initStr("items")) orelse Dynamic.initList(.empty);
    } else if (std.mem.eql(u8, attr, "write")) {
        if (self.value.dict_type.get(Dynamic.initStr("path"))) |path_dyn| {
            if (path_dyn.value == .str_type) {
                const path = path_dyn.value.str_type;
                var path_buf: [1024]u8 = undefined;
                if (path.len >= 1023) return Dynamic.initInt(0);
                @memcpy(path_buf[0..path.len], path);
                path_buf[path.len] = 0;
                const mode_dyn = self.value.dict_type.get(Dynamic.initStr("mode"));
                const is_append = if (mode_dyn) |m| (m.value == .str_type and std.mem.indexOfScalar(u8, m.value.str_type, 'a') != null) else false;
                const mode_str: [*:0]const u8 = if (is_append) "ab" else "wb";
                const f_handle = fopen(@ptrCast(&path_buf), mode_str) orelse return Dynamic.initInt(0);
                defer _ = fclose(f_handle);
                if (args.len > 0) {
                    const data_slice: ?[]const u8 = switch (args[0].value) { .str_type => |s| s, .bytes_type => |b| b, else => null };
                    if (data_slice) |ds| {
                        const written = fwrite(ds.ptr, 1, ds.len, f_handle);
                        return Dynamic.initInt(@intCast(written));
                    }
                }
            }
        } else if (self.value.dict_type.get(Dynamic.initStr("buf"))) |buf_dyn| {
            if (args.len > 0) {
                const to_add: []const u8 = switch (args[0].value) { .str_type => |s| s, .bytes_type => |b| b, else => "" };
                const is_b = (buf_dyn.value == .bytes_type);
                const old_s: []const u8 = switch (buf_dyn.value) { .str_type => |s| s, .bytes_type => |b| b, else => "" };
                const nb = try alloc.alloc(u8, old_s.len + to_add.len);
                @memcpy(nb[0..old_s.len], old_s);
                @memcpy(nb[old_s.len..], to_add);
                try self.value.dict_type.put(Dynamic.initStr("buf"), if (is_b) Dynamic{ .value = .{ .bytes_type = nb } } else Dynamic.initStr(nb));
                try self.value.dict_type.put(Dynamic.initStr("pos"), Dynamic.initInt(@intCast(nb.len)));
                return Dynamic.initInt(@intCast(to_add.len));
            }
        }
        return Dynamic.initInt(0);
    } else if (std.mem.eql(u8, attr, "close")) {
        return Dynamic.initNone();
    }
    return Dynamic.initNone();
}
