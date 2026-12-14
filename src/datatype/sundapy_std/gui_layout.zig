const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

// ============================================================================
// Flexbox & CSS Grid 2-Pass Layout Engine over Zero-GC Flat Frame Arena
// Pass 1: Bottom-up intrinsic sizing | Pass 2: Top-down exact Rect placement
// ============================================================================

pub const MAX_NODES: usize = 2048;
pub const MAX_CHILDREN_EDGES: usize = 4096;

pub const LayoutKind = enum(u8) {
    leaf = 0,
    flex_row = 1,
    flex_col = 2,
    grid = 3,
};

pub const JustifyContent = enum(u8) {
    start = 0,
    center = 1,
    end = 2,
    space_between = 3,
    space_around = 4,
};

pub const AlignItems = enum(u8) {
    start = 0,
    center = 1,
    end = 2,
    stretch = 3,
};

pub const LayoutRect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
};

pub const LayoutStyle = struct {
    kind: LayoutKind = .leaf,
    width: f32 = 0, // 0 = auto
    height: f32 = 0, // 0 = auto
    min_w: f32 = 0,
    min_h: f32 = 0,
    max_w: f32 = 1e9,
    max_h: f32 = 1e9,
    padding: f32 = 0,
    gap: f32 = 0,
    row_gap: f32 = 0,
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,
    justify: JustifyContent = .start,
    align_items: AlignItems = .start,
    grid_cols: u16 = 2,
};

pub const LayoutNode = struct {
    style: LayoutStyle = .{},
    first_child: u16 = 0,
    child_count: u16 = 0,
    intrinsic_w: f32 = 0,
    intrinsic_h: f32 = 0,
    rect: LayoutRect = .{},
};

pub const LayoutArena = struct {
    nodes: [MAX_NODES]LayoutNode = undefined,
    node_count: u16 = 0,
    children: [MAX_CHILDREN_EDGES]u16 = undefined,
    edge_count: u16 = 0,

    pub fn reset(self: *LayoutArena) void {
        self.node_count = 0;
        self.edge_count = 0;
    }

    pub fn addNode(self: *LayoutArena, style: LayoutStyle) !u16 {
        if (self.node_count >= MAX_NODES) return error.LayoutArenaFull;
        const id = self.node_count;
        self.node_count += 1;
        self.nodes[id] = .{ .style = style };
        return id;
    }

    /// Attach a contiguous slice of child node IDs to `parent_id`.
    pub fn setChildren(self: *LayoutArena, parent_id: u16, child_ids: []const u16) !void {
        if (parent_id >= self.node_count) return error.InvalidNode;
        if (@as(usize, self.edge_count) + child_ids.len > MAX_CHILDREN_EDGES) return error.LayoutArenaFull;
        const start = self.edge_count;
        for (child_ids, 0..) |cid, i| {
            self.children[start + i] = cid;
        }
        self.edge_count += @intCast(child_ids.len);
        self.nodes[parent_id].first_child = start;
        self.nodes[parent_id].child_count = @intCast(child_ids.len);
    }

    fn childSlice(self: *const LayoutArena, node_id: u16) []const u16 {
        const n = &self.nodes[node_id];
        return self.children[n.first_child .. n.first_child + n.child_count];
    }

    /// Pass 1: Bottom-up intrinsic sizing.
    fn measure(self: *LayoutArena, id: u16) void {
        const kids = self.childSlice(id);
        for (kids) |cid| self.measure(cid);

        var n = &self.nodes[id];
        const st = n.style;
        const pad2 = st.padding * 2.0;

        if (kids.len == 0 or st.kind == .leaf) {
            n.intrinsic_w = std.math.clamp(st.width, st.min_w, st.max_w);
            n.intrinsic_h = std.math.clamp(st.height, st.min_h, st.max_h);
            return;
        }

        const gaps = if (kids.len > 1) st.gap * @as(f32, @floatFromInt(kids.len - 1)) else 0.0;
        var cw: f32 = 0;
        var ch: f32 = 0;

        switch (st.kind) {
            .flex_row => {
                for (kids) |cid| {
                    cw += self.nodes[cid].intrinsic_w;
                    ch = @max(ch, self.nodes[cid].intrinsic_h);
                }
                cw += gaps + pad2;
                ch += pad2;
            },
            .flex_col => {
                for (kids) |cid| {
                    cw = @max(cw, self.nodes[cid].intrinsic_w);
                    ch += self.nodes[cid].intrinsic_h;
                }
                cw += pad2;
                ch += gaps + pad2;
            },
            .grid => {
                const cols: usize = @max(1, st.grid_cols);
                const rows: usize = (kids.len + cols - 1) / cols;
                var max_cell_w: f32 = 0;
                var max_cell_h: f32 = 0;
                for (kids) |cid| {
                    max_cell_w = @max(max_cell_w, self.nodes[cid].intrinsic_w);
                    max_cell_h = @max(max_cell_h, self.nodes[cid].intrinsic_h);
                }
                const rgap = if (st.row_gap > 0) st.row_gap else st.gap;
                cw = max_cell_w * @as(f32, @floatFromInt(cols)) + st.gap * @as(f32, @floatFromInt(cols -| 1)) + pad2;
                ch = max_cell_h * @as(f32, @floatFromInt(rows)) + rgap * @as(f32, @floatFromInt(rows -| 1)) + pad2;
            },
            .leaf => {},
        }

        const raw_w = if (st.width > 0) st.width else cw;
        const raw_h = if (st.height > 0) st.height else ch;
        n.intrinsic_w = std.math.clamp(raw_w, st.min_w, st.max_w);
        n.intrinsic_h = std.math.clamp(raw_h, st.min_h, st.max_h);
    }

    /// Pass 2: Top-down final rectangle resolution.
    fn place(self: *LayoutArena, id: u16, bounds: LayoutRect) void {
        self.nodes[id].rect = bounds;
        const kids = self.childSlice(id);
        if (kids.len == 0) return;

        const st = self.nodes[id].style;
        const inner_x = bounds.x + st.padding;
        const inner_y = bounds.y + st.padding;
        const inner_w = @max(0.0, bounds.w - st.padding * 2.0);
        const inner_h = @max(0.0, bounds.h - st.padding * 2.0);

        if (st.kind == .grid) {
            const cols: usize = @max(1, st.grid_cols);
            const rows: usize = (kids.len + cols - 1) / cols;
            const rgap = if (st.row_gap > 0) st.row_gap else st.gap;
            const cell_w = @max(0.0, (inner_w - st.gap * @as(f32, @floatFromInt(cols -| 1))) / @as(f32, @floatFromInt(cols)));
            const cell_h = @max(0.0, (inner_h - rgap * @as(f32, @floatFromInt(rows -| 1))) / @as(f32, @floatFromInt(@max(1, rows))));
            for (kids, 0..) |cid, idx| {
                const c = idx % cols;
                const r = idx / cols;
                const cx = inner_x + @as(f32, @floatFromInt(c)) * (cell_w + st.gap);
                const cy = inner_y + @as(f32, @floatFromInt(r)) * (cell_h + rgap);
                self.place(cid, .{ .x = cx, .y = cy, .w = cell_w, .h = cell_h });
            }
            return;
        }

        const is_row = (st.kind == .flex_row);
        const main_avail = if (is_row) inner_w else inner_h;
        const cross_avail = if (is_row) inner_h else inner_w;
        const total_gaps = if (kids.len > 1) st.gap * @as(f32, @floatFromInt(kids.len - 1)) else 0.0;

        var used_main: f32 = total_gaps;
        var sum_grow: f32 = 0;
        var sum_shrink: f32 = 0;
        for (kids) |cid| {
            const kn = &self.nodes[cid];
            used_main += if (is_row) kn.intrinsic_w else kn.intrinsic_h;
            sum_grow += kn.style.flex_grow;
            sum_shrink += kn.style.flex_shrink;
        }
        const free_space = main_avail - used_main;

        var start_off: f32 = 0;
        var extra_gap: f32 = 0;
        if (free_space > 0 and sum_grow == 0) {
            switch (st.justify) {
                .start => {},
                .center => start_off = free_space * 0.5,
                .end => start_off = free_space,
                .space_between => if (kids.len > 1) {
                    extra_gap = free_space / @as(f32, @floatFromInt(kids.len - 1));
                },
                .space_around => {
                    const step = free_space / @as(f32, @floatFromInt(kids.len));
                    start_off = step * 0.5;
                    extra_gap = step;
                },
            }
        }

        var cursor = start_off;
        for (kids) |cid| {
            const kn = &self.nodes[cid];
            var main_sz = if (is_row) kn.intrinsic_w else kn.intrinsic_h;
            if (free_space > 0 and sum_grow > 0) {
                main_sz += free_space * (kn.style.flex_grow / sum_grow);
            } else if (free_space < 0 and sum_shrink > 0) {
                main_sz = @max(0.0, main_sz + free_space * (kn.style.flex_shrink / sum_shrink));
            }
            const cross_base = if (is_row) kn.intrinsic_h else kn.intrinsic_w;
            const cross_sz = if (st.align_items == .stretch or cross_base == 0) cross_avail else @min(cross_base, cross_avail);
            const cross_off: f32 = switch (st.align_items) {
                .start, .stretch => 0,
                .center => (cross_avail - cross_sz) * 0.5,
                .end => cross_avail - cross_sz,
            };

            const child_rect: LayoutRect = if (is_row)
                .{ .x = inner_x + cursor, .y = inner_y + cross_off, .w = main_sz, .h = cross_sz }
            else
                .{ .x = inner_x + cross_off, .y = inner_y + cursor, .w = cross_sz, .h = main_sz };
            self.place(cid, child_rect);
            cursor += main_sz + st.gap + extra_gap;
        }
    }

    pub fn compute(self: *LayoutArena, root_id: u16, viewport_w: f32, viewport_h: f32) void {
        if (root_id >= self.node_count) return;
        self.measure(root_id);
        self.place(root_id, .{ .x = 0, .y = 0, .w = viewport_w, .h = viewport_h });
    }
};

pub var global_layout: LayoutArena = .{};

pub fn layout_reset() anyerror!Dynamic {
    global_layout.reset();
    return Dynamic.initNone();
}

pub fn layout_add_box(kind_dyn: Dynamic, w_dyn: Dynamic, h_dyn: Dynamic, grow_dyn: Dynamic) anyerror!Dynamic {
    const kind_str = if (kind_dyn.value == .str_type) kind_dyn.value.str_type else "leaf";
    const kind: LayoutKind = if (std.mem.eql(u8, kind_str, "row"))
        .flex_row
    else if (std.mem.eql(u8, kind_str, "col"))
        .flex_col
    else if (std.mem.eql(u8, kind_str, "grid"))
        .grid
    else
        .leaf;
    const w: f32 = switch (w_dyn.value) {
        .float_type => |f| @floatCast(f),
        .i64_type => |i| @floatFromInt(i),
        else => 0,
    };
    const h: f32 = switch (h_dyn.value) {
        .float_type => |f| @floatCast(f),
        .i64_type => |i| @floatFromInt(i),
        else => 0,
    };
    const g: f32 = switch (grow_dyn.value) {
        .float_type => |f| @floatCast(f),
        .i64_type => |i| @floatFromInt(i),
        else => 0,
    };
    const id = try global_layout.addNode(.{ .kind = kind, .width = w, .height = h, .flex_grow = g });
    return Dynamic.initInt(id);
}

pub fn layout_compute(root_dyn: Dynamic, vw_dyn: Dynamic, vh_dyn: Dynamic) anyerror!Dynamic {
    const root: u16 = if (root_dyn.value == .i64_type) @intCast(@max(0, root_dyn.value.i64_type)) else 0;
    const vw: f32 = if (vw_dyn.value == .i64_type) @floatFromInt(vw_dyn.value.i64_type) else 800;
    const vh: f32 = if (vh_dyn.value == .i64_type) @floatFromInt(vh_dyn.value.i64_type) else 600;
    global_layout.compute(root, vw, vh);
    return Dynamic.initBool(true);
}

pub fn layout_get_rect(id_dyn: Dynamic) anyerror!Dynamic {
    if (id_dyn.value != .i64_type) return error.TypeError;
    const id: usize = @intCast(@max(0, id_dyn.value.i64_type));
    if (id >= global_layout.node_count) return error.IndexError;
    const r = global_layout.nodes[id].rect;
    var d = try Dynamic.tryInitDict(@import("datatype/arena.zig").alloc);
    try d.value.dict_type.put(Dynamic.initStr("x"), Dynamic.initFloat(r.x));
    try d.value.dict_type.put(Dynamic.initStr("y"), Dynamic.initFloat(r.y));
    try d.value.dict_type.put(Dynamic.initStr("w"), Dynamic.initFloat(r.w));
    try d.value.dict_type.put(Dynamic.initStr("h"), Dynamic.initFloat(r.h));
    return d;
}

test "Flexbox 2-pass grow/justify and 3-column CSS Grid zero-GC arena" {
    var arena: LayoutArena = .{};
    // Test Flexbox Row with flex_grow 1:2 + padding + gap
    const root = try arena.addNode(.{ .kind = .flex_row, .padding = 10, .gap = 10, .align_items = .stretch });
    const left = try arena.addNode(.{ .kind = .leaf, .width = 100, .flex_grow = 1 });
    const right = try arena.addNode(.{ .kind = .leaf, .width = 100, .flex_grow = 2 });
    try arena.setChildren(root, &[_]u16{ left, right });
    arena.compute(root, 630, 200);
    // inner_w = 610, gap = 10, base = 200 -> free = 400 -> left gets 100 + 133.33, right gets 100 + 266.67
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), arena.nodes[left].rect.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 233.333), arena.nodes[left].rect.w, 1e-2);
    try std.testing.expectApproxEqAbs(@as(f32, 180.0), arena.nodes[left].rect.h, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 366.667), arena.nodes[right].rect.w, 1e-2);

    // Test 3-column CSS Grid + zero-alloc O(1) reset
    arena.reset();
    const g = try arena.addNode(.{ .kind = .grid, .grid_cols = 3, .gap = 10 });
    var kids: [6]u16 = undefined;
    for (&kids) |*k| k.* = try arena.addNode(.{ .kind = .leaf });
    try arena.setChildren(g, &kids);
    arena.compute(g, 320, 210); // cell_w = (320-20)/3 = 100, cell_h = (210-10)/2 = 100
    try std.testing.expectApproxEqAbs(@as(f32, 100.0), arena.nodes[kids[0]].rect.w, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 220.0), arena.nodes[kids[5]].rect.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 110.0), arena.nodes[kids[5]].rect.y, 1e-3);
}
