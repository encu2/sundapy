const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const CycleError = error.CycleError;

fn dynEql(a: Dynamic, b: Dynamic) bool {
    if (a.value == .i64_type and b.value == .i64_type) return a.value.i64_type == b.value.i64_type;
    if (a.value == .str_type and b.value == .str_type) return std.mem.eql(u8, a.value.str_type, b.value.str_type);
    if (a.value == .bool_type and b.value == .bool_type) return a.value.bool_type == b.value.bool_type;
    if (a.value == .float_type and b.value == .float_type) return a.value.float_type == b.value.float_type;
    return false;
}

pub const TopologicalSorter = struct {
    alloc: std.mem.Allocator,
    nodes: std.ArrayList(Dynamic),
    // pred_map[i] = list of predecessors of nodes[i]
    pred_map: std.ArrayList(std.ArrayList(Dynamic)),
    in_degree: std.ArrayList(usize),
    ready_nodes: std.ArrayList(Dynamic),
    done_flags: std.ArrayList(bool),
    prepared: bool,
    num_done: usize,

    pub fn init(alloc: std.mem.Allocator) TopologicalSorter {
        return .{
            .alloc = alloc,
            .nodes = std.ArrayList(Dynamic).empty,
            .pred_map = std.ArrayList(std.ArrayList(Dynamic)).empty,
            .in_degree = std.ArrayList(usize).empty,
            .ready_nodes = std.ArrayList(Dynamic).empty,
            .done_flags = std.ArrayList(bool).empty,
            .prepared = false,
            .num_done = 0,
        };
    }

    fn findNodeIndex(self: *TopologicalSorter, node: Dynamic) ?usize {
        for (self.nodes.items, 0..) |n, i| {
            if (dynEql(n, node)) return i;
        }
        return null;
    }

    fn ensureNode(self: *TopologicalSorter, node: Dynamic) !usize {
        if (self.findNodeIndex(node)) |idx| return idx;
        const idx = self.nodes.items.len;
        try self.nodes.append(self.alloc, node);
        try self.pred_map.append(self.alloc, std.ArrayList(Dynamic).empty);
        try self.in_degree.append(self.alloc, 0);
        try self.done_flags.append(self.alloc, false);
        return idx;
    }

    pub fn add(self: *TopologicalSorter, node: Dynamic, preds: []const Dynamic) !void {
        if (self.prepared) return error.ValueError;
        const n_idx = try self.ensureNode(node);
        for (preds) |p| {
            _ = try self.ensureNode(p);
            var already = false;
            for (self.pred_map.items[n_idx].items) |existing| {
                if (dynEql(existing, p)) { already = true; break; }
            }
            if (!already) {
                try self.pred_map.items[n_idx].append(self.alloc, p);
            }
        }
    }

    pub fn prepare(self: *TopologicalSorter) !void {
        if (self.prepared) return error.ValueError;
        // Calculate in-degree: number of predecessors for each node
        for (self.nodes.items, 0..) |_, i| {
            self.in_degree.items[i] = self.pred_map.items[i].items.len;
            if (self.in_degree.items[i] == 0) {
                try self.ready_nodes.append(self.alloc, self.nodes.items[i]);
            }
        }
        // Cycle check using Kahn's algorithm simulation
        var temp_indegree = try self.alloc.alloc(usize, self.nodes.items.len);
        defer self.alloc.free(temp_indegree);
        @memcpy(temp_indegree, self.in_degree.items);

        var temp_ready = std.ArrayList(usize).empty;
        defer temp_ready.deinit(self.alloc);
        for (temp_indegree, 0..) |deg, i| {
            if (deg == 0) try temp_ready.append(self.alloc, i);
        }

        var visited_count: usize = 0;
        while (temp_ready.items.len > 0) {
            const curr = temp_ready.orderedRemove(0);
            visited_count += 1;
            const curr_node = self.nodes.items[curr];
            for (self.nodes.items, 0..) |_, child_idx| {
                for (self.pred_map.items[child_idx].items) |p| {
                    if (dynEql(p, curr_node)) {
                        if (temp_indegree[child_idx] > 0) {
                            temp_indegree[child_idx] -= 1;
                            if (temp_indegree[child_idx] == 0) {
                                try temp_ready.append(self.alloc, child_idx);
                            }
                        }
                    }
                }
            }
        }
        if (visited_count < self.nodes.items.len) {
            return CycleError;
        }
        self.prepared = true;
    }

    pub fn is_active(self: *TopologicalSorter) bool {
        if (!self.prepared) return false;
        return self.num_done < self.nodes.items.len;
    }

    pub fn get_ready(self: *TopologicalSorter) Dynamic {
        var list = std.ArrayList(Dynamic).empty;
        while (self.ready_nodes.items.len > 0) {
            list.append(self.alloc, self.ready_nodes.orderedRemove(0)) catch break;
        }
        return Dynamic{ .value = .{ .tuple_type = .{ .items = list.toOwnedSlice(self.alloc) catch &.{}, .allocator = self.alloc } } };
    }

    pub fn done(self: *TopologicalSorter, done_nodes: []const Dynamic) !void {
        if (!self.prepared) return error.ValueError;
        for (done_nodes) |d_node| {
            const idx = self.findNodeIndex(d_node) orelse return error.ValueError;
            if (self.done_flags.items[idx]) continue;
            self.done_flags.items[idx] = true;
            self.num_done += 1;

            // For all nodes that had d_node as predecessor, decrement in_degree
            for (self.nodes.items, 0..) |_, child_idx| {
                if (self.done_flags.items[child_idx]) continue;
                for (self.pred_map.items[child_idx].items) |p| {
                    if (dynEql(p, d_node)) {
                        if (self.in_degree.items[child_idx] > 0) {
                            self.in_degree.items[child_idx] -= 1;
                            if (self.in_degree.items[child_idx] == 0) {
                                try self.ready_nodes.append(self.alloc, self.nodes.items[child_idx]);
                            }
                        }
                    }
                }
            }
        }
    }

    pub fn static_order(self: *TopologicalSorter) !Dynamic {
        try self.prepare();
        var res = std.ArrayList(Dynamic).empty;
        while (self.is_active()) {
            const ready_tuple = self.get_ready();
            const items = switch (ready_tuple.value) {
                .tuple_type => |t| t.items,
                else => &.{},
            };
            if (items.len == 0 and self.is_active()) return CycleError;
            for (items) |item| {
                try res.append(self.alloc, item);
            }
            try self.done(items);
        }
        return Dynamic{ .value = .{ .list_type = .{ .items = res } } };
    }
};

var last_sorter: ?*TopologicalSorter = null;

fn dyn_ts_add(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return error.ValueError;
    var start_idx: usize = 0;
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
                start_idx = 1;
            }
        }
    }
    if (args.len > start_idx) {
        const node = args[start_idx];
        const preds = if (args.len > start_idx + 1) args[start_idx + 1 ..] else &.{};
        try ts.add(node, preds);
    }
    return Dynamic.initNone();
}

fn dyn_ts_prepare(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return error.ValueError;
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    try ts.prepare();
    return Dynamic.initNone();
}

fn dyn_ts_is_active(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return Dynamic.initBool(false);
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return Dynamic.initBool(ts.is_active());
}

fn dyn_ts_get_ready(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return Dynamic.initTuple(std.heap.c_allocator, &.{});
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return ts.get_ready();
}

fn dyn_ts_done(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return error.ValueError;
    var start_idx: usize = 0;
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
                start_idx = 1;
            }
        }
    }
    const nodes = if (args.len > start_idx) args[start_idx..] else &.{};
    try ts.done(nodes);
    return Dynamic.initNone();
}

fn dyn_ts_static_order(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    var ts = last_sorter orelse return error.ValueError;
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                ts = @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return try ts.static_order();
}

pub fn createTopologicalSorter(graph_arg: ?Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    const ts = try alloc.create(TopologicalSorter);
    ts.* = TopologicalSorter.init(alloc);
    last_sorter = ts;

    if (graph_arg) |g| {
        if (g.value == .dict_type) {
            var it = g.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                const node = entry.value_ptr.key;
                const preds_val = entry.value_ptr.value;
                if (preds_val.value == .list_type) {
                    try ts.add(node, preds_val.value.list_type.items.items);
                } else if (preds_val.value == .tuple_type) {
                    try ts.add(node, preds_val.value.tuple_type.items);
                } else {
                    try ts.add(node, &[_]Dynamic{preds_val});
                }
            }
        }
    }

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("add"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_add } });
    _ = try d.dictSet(Dynamic.initStr("prepare"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_prepare } });
    _ = try d.dictSet(Dynamic.initStr("is_active"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_is_active } });
    _ = try d.dictSet(Dynamic.initStr("get_ready"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_get_ready } });
    _ = try d.dictSet(Dynamic.initStr("done"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_done } });
    _ = try d.dictSet(Dynamic.initStr("static_order"), Dynamic{ .value = .{ .func_type_slice = dyn_ts_static_order } });
    _ = try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(ts));
    return d;
}

pub fn TopologicalSorter_fn(graph_arg: anytype) Dynamic {
    const d_arg = Dynamic.fromAny(graph_arg);
    const g: ?Dynamic = if (d_arg.value == .none_type) null else d_arg;
    return createTopologicalSorter(g) catch Dynamic.initNone();
}

fn dyn_TopologicalSorter_class(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const g: ?Dynamic = if (args.len > 0 and args[0].value != .none_type) args[0] else null;
    return try createTopologicalSorter(g);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "TopologicalSorter")) return Dynamic{ .value = .{ .func_type_slice = dyn_TopologicalSorter_class } };
    if (std.mem.eql(u8, attr, "CycleError")) return Dynamic.initStr("CycleError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
