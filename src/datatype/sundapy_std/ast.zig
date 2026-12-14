const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn make_node(node_name: []const u8, fields: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.dictSet(Dynamic.initStr("_type"), Dynamic.initStr(alloc.dupe(u8, node_name) catch node_name)) catch {};
    inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |field_name| {
        const val = @field(fields, field_name);
        _ = d.dictSet(Dynamic.initStr(alloc.dupe(u8, field_name) catch field_name), Dynamic.fromAny(val)) catch {};
    }
    return d;
}

pub fn parse(source_arg: anytype, filename_arg: anytype, mode_arg: anytype) anyerror!Dynamic {
    _ = filename_arg; _ = mode_arg;
    const src = toSlice(Dynamic.fromAny(source_arg));
    const alloc = std.heap.c_allocator;

    var body_list = std.ArrayList(Dynamic).empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;

        var stmt = Dynamic.initDict(alloc);
        _ = stmt.dictSet(Dynamic.initStr("_type"), Dynamic.initStr("Expr")) catch {};
        var val = Dynamic.initDict(alloc);
        _ = val.dictSet(Dynamic.initStr("_type"), Dynamic.initStr("Constant")) catch {};
        _ = val.dictSet(Dynamic.initStr("value"), Dynamic.initStr(alloc.dupe(u8, trimmed) catch trimmed)) catch {};
        _ = stmt.dictSet(Dynamic.initStr("value"), val) catch {};
        body_list.append(alloc, stmt) catch {};
    }

    var root = Dynamic.initDict(alloc);
    _ = root.dictSet(Dynamic.initStr("_type"), Dynamic.initStr("Module")) catch {};
    _ = root.dictSet(Dynamic.initStr("body"), Dynamic.initList(body_list)) catch {};
    return root;
}

pub fn dump(node_arg: anytype) Dynamic {
    return dumpDepth(node_arg, 0);
}

fn dumpDepth(node_arg: anytype, depth: usize) Dynamic {
    if (depth > 256) return Dynamic.initStr("...");
    const d = Dynamic.fromAny(node_arg);
    const alloc = std.heap.c_allocator;

    if (d.value == .dict_type) {
        var str = std.ArrayList(u8).empty;

        const type_val = (d.dictGet(Dynamic.initStr("_type")) catch null) orelse Dynamic.initStr("AST");
        const type_name = toSlice(type_val);
        str.appendSlice(alloc, if (type_name.len > 0) type_name else "AST") catch return Dynamic.initStr("AST()");
        str.append(alloc, '(') catch return Dynamic.initStr("AST()");

        const Snap = struct { key: Dynamic, value: Dynamic };
        var snap = std.ArrayList(Snap).empty;
        defer snap.deinit(alloc);
        d.value.dict_type.lock();
        var map_it = d.value.dict_type.map.iterator();
        while (map_it.next()) |entry| {
            snap.append(alloc, .{ .key = entry.value_ptr.key, .value = entry.value_ptr.value }) catch break;
        }
        d.value.dict_type.unlock();

        var first = true;
        for (snap.items) |entry| {
            const k = toSlice(entry.key);
            if (std.mem.eql(u8, k, "_type")) continue;
            if (!first) str.appendSlice(alloc, ", ") catch break;
            str.appendSlice(alloc, k) catch break;
            str.append(alloc, '=') catch break;
            const child_dump = dumpDepth(entry.value, depth + 1);
            str.appendSlice(alloc, toSlice(child_dump)) catch break;
            first = false;
        }
        str.append(alloc, ')') catch {};
        return Dynamic.initStr(str.toOwnedSlice(alloc) catch "AST()");
    } else if (d.value == .list_type) {
        var str = std.ArrayList(u8).empty;
        str.append(alloc, '[') catch return Dynamic.initStr("[]");
        for (d.value.list_type.items.items, 0..) |item, idx| {
            if (idx > 0) str.appendSlice(alloc, ", ") catch break;
            const item_dump = dumpDepth(item, depth + 1);
            str.appendSlice(alloc, toSlice(item_dump)) catch break;
        }
        str.append(alloc, ']') catch {};
        return Dynamic.initStr(str.toOwnedSlice(alloc) catch "[]");
    }
    return d.builtin_repr(alloc);
}


pub fn walk(node_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(node_arg);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    collect_nodes(d, &list, alloc, 0);
    return Dynamic.initList(list);
}

fn collect_nodes(d: Dynamic, list: *std.ArrayList(Dynamic), alloc: std.mem.Allocator, depth: usize) void {
    if (depth > 256) return;
    if (d.value == .dict_type) {
        list.append(alloc, d) catch {};
        var snap = std.ArrayList(struct { key: Dynamic, value: Dynamic }).empty;
        defer snap.deinit(alloc);
        d.value.dict_type.lock();
        var map_it = d.value.dict_type.map.iterator();
        while (map_it.next()) |entry| {
            snap.append(alloc, .{ .key = entry.value_ptr.key, .value = entry.value_ptr.value }) catch break;
        }
        d.value.dict_type.unlock();

        for (snap.items) |entry| {
            if (std.mem.eql(u8, toSlice(entry.key), "_type")) continue;
            collect_nodes(entry.value, list, alloc, depth + 1);
        }
    } else if (d.value == .list_type) {
        for (d.value.list_type.items.items) |item| {
            collect_nodes(item, list, alloc, depth + 1);
        }
    }
}

pub fn iter_child_nodes(node_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(node_arg);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;

    if (d.value == .dict_type) {
        d.value.dict_type.lock();
        defer d.value.dict_type.unlock();
        var map_it = d.value.dict_type.map.iterator();
        while (map_it.next()) |entry| {
            if (std.mem.eql(u8, toSlice(entry.value_ptr.key), "_type")) continue;
            if (entry.value_ptr.value.value == .dict_type) {
                list.append(alloc, entry.value_ptr.value) catch {};
            } else if (entry.value_ptr.value.value == .list_type) {
                for (entry.value_ptr.value.value.list_type.items.items) |item| {
                    if (item.value == .dict_type) {
                        list.append(alloc, item) catch {};
                    }
                }
            }
        }
    }
    return Dynamic.initList(list);
}

pub fn literal_eval(expr_arg: anytype) anyerror!Dynamic {
    const d = Dynamic.fromAny(expr_arg);
    const s = std.mem.trim(u8, toSlice(d), " \t\r\n");
    if (s.len == 0) return Dynamic.initNone();

    if (std.mem.eql(u8, s, "None")) return Dynamic.initNone();
    if (std.mem.eql(u8, s, "True")) return Dynamic.initBool(true);
    if (std.mem.eql(u8, s, "False")) return Dynamic.initBool(false);

    if (std.fmt.parseInt(i64, s, 0) catch null) |i| return Dynamic.initInt(i);
    if (std.fmt.parseFloat(f64, s) catch null) |f| return Dynamic.initFloat(f);

    if (s.len >= 2 and ((s[0] == '"' and s[s.len - 1] == '"') or (s[0] == '\'' and s[s.len - 1] == '\''))) {
        return Dynamic.initStr(s[1 .. s.len - 1]);
    }
    return @import("json.zig").loads(d);
}

fn dyn_parse(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    const fn_arg = if (args.len > 1) args[1] else Dynamic.initStr("<unknown>");
    const m_arg = if (args.len > 2) args[2] else Dynamic.initStr("exec");
    return parse(args[0], fn_arg, m_arg);
}

fn dyn_dump(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    return dump(args[0]);
}

fn dyn_walk(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    return walk(args[0]);
}

fn dyn_iter_child_nodes(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    return iter_child_nodes(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "parse")) return Dynamic{ .value = .{ .func_type_slice = dyn_parse } };
    if (std.mem.eql(u8, attr, "dump")) return Dynamic{ .value = .{ .func_type_slice = dyn_dump } };
    if (std.mem.eql(u8, attr, "walk")) return Dynamic{ .value = .{ .func_type_slice = dyn_walk } };
    if (std.mem.eql(u8, attr, "iter_child_nodes")) return Dynamic{ .value = .{ .func_type_slice = dyn_iter_child_nodes } };
    if (std.mem.eql(u8, attr, "literal_eval")) return @import("datatype/dynamic.zig").toDynamicFunc(literal_eval);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
