const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Error = "Error";

fn shallowClone(alloc: std.mem.Allocator, d: Dynamic) !Dynamic {
    switch (d.value) {
        .list_type => |l| {
            var out = std.ArrayList(Dynamic).empty;
            try out.appendSlice(alloc, l.items.items);
            return Dynamic.initList(out);
        },
        .dict_type => |dt| {
            if (dt.get(Dynamic.initStr("__copy__"))) |cfn| {
                if (cfn.value == .func_type_slice) {
                    const cargs = [_]Dynamic{d};
                    return cfn.value.func_type_slice(alloc, &cargs, null);
                }
            }
            dt.lock(); defer dt.unlock();
            const out = Dynamic.initDict(alloc);
            var it = dt.map.iterator();
            while (it.next()) |e| try out.value.dict_type.put(e.value_ptr.key, e.value_ptr.value);
            return out;
        },
        .set_type => |s| {
            var out = Dynamic.initSet(alloc);
            try out.value.set_type.items.appendSlice(alloc, s.items.items);
            return out;
        },
        .bytearray_type => |ba| {
            var list = std.ArrayList(u8).empty;
            try list.appendSlice(alloc, ba.list.items);
            return Dynamic{ .value = .{ .bytearray_type = .{ .list = list } } };
        },
        else => return d,
    }
}

fn deepClone(alloc: std.mem.Allocator, d: Dynamic, memo: *std.AutoHashMap(usize, Dynamic)) anyerror!Dynamic {
    switch (d.value) {
        .list_type => |l| {
            const ptr_id = if (l.items.items.len > 0) @intFromPtr(l.items.items.ptr) else 0;
            if (ptr_id != 0) if (memo.get(ptr_id)) |existing| return existing;
            var out = std.ArrayList(Dynamic).empty;
            try out.ensureTotalCapacity(alloc, l.items.items.len);
            for (l.items.items) |elem| try out.append(alloc, try deepClone(alloc, elem, memo));
            const res = Dynamic.initList(out);
            if (ptr_id != 0) try memo.put(ptr_id, res);
            return res;
        },
        .tuple_type => |t| {
            if (t.items.len == 0) return d;
            const slice = try alloc.alloc(Dynamic, t.items.len);
            for (t.items, 0..) |elem, i| slice[i] = try deepClone(alloc, elem, memo);
            return Dynamic.initTupleSlice(alloc, slice);
        },
        .dict_type => |dt| {
            if (dt.get(Dynamic.initStr("__deepcopy__"))) |dcfn| {
                if (dcfn.value == .func_type_slice) {
                    const cargs = [_]Dynamic{d};
                    return dcfn.value.func_type_slice(alloc, &cargs, null);
                }
            }
            const ptr_id = @intFromPtr(dt.map);
            if (memo.get(ptr_id)) |existing| return existing;
            const out = Dynamic.initDict(alloc);
            try memo.put(ptr_id, out);

            var entries = std.ArrayList(struct { k: Dynamic, v: Dynamic }).empty;
            defer entries.deinit(alloc);
            {
                dt.lock(); defer dt.unlock();
                var it = dt.map.iterator();
                while (it.next()) |e| try entries.append(alloc, .{ .k = e.value_ptr.key, .v = e.value_ptr.value });
            }
            for (entries.items) |e| {
                const nk = try deepClone(alloc, e.k, memo);
                const nv = try deepClone(alloc, e.v, memo);
                try out.value.dict_type.put(nk, nv);
            }
            return out;
        },
        .set_type => |s| {
            var out = Dynamic.initSet(alloc);
            for (s.items.items) |elem| try out.value.set_type.add(alloc, try deepClone(alloc, elem, memo));
            return out;
        },
        .frozenset_type => |fs| {
            const slice = try alloc.alloc(Dynamic, fs.items.len);
            for (fs.items, 0..) |elem, i| slice[i] = try deepClone(alloc, elem, memo);
            return Dynamic{ .value = .{ .frozenset_type = .{ .items = slice, .allocator = alloc } } };
        },
        .bytearray_type => |ba| {
            var list = std.ArrayList(u8).empty;
            try list.appendSlice(alloc, ba.list.items);
            return Dynamic{ .value = .{ .bytearray_type = .{ .list = list } } };
        },
        .bytes_type => |b| {
            const duped = try alloc.dupe(u8, b);
            return Dynamic{ .value = .{ .bytes_type = duped } };
        },
        else => return d,
    }
}

fn fn_copy(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return shallowClone(alloc, args[0]);
}

fn fn_deepcopy(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    var memo = std.AutoHashMap(usize, Dynamic).init(alloc);
    defer memo.deinit();
    return deepClone(alloc, args[0], &memo);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Error")) return Dynamic.initStr(Error);
    if (std.mem.eql(u8, attr, "copy")) return .{ .value = .{ .func_type_slice = fn_copy } };
    if (std.mem.eql(u8, attr, "deepcopy")) return .{ .value = .{ .func_type_slice = fn_deepcopy } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
