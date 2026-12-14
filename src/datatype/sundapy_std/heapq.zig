const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn less(a: Dynamic, b: Dynamic) bool {
    return a.lt(b).toBool();
}

fn siftDown(items: []Dynamic, start_pos: usize) void {
    var pos = start_pos;
    const n = items.len;
    while (true) {
        var smallest = pos;
        const left = 2 * pos + 1;
        const right = 2 * pos + 2;
        if (left < n and less(items[left], items[smallest])) smallest = left;
        if (right < n and less(items[right], items[smallest])) smallest = right;
        if (smallest != pos) {
            const tmp = items[pos];
            items[pos] = items[smallest];
            items[smallest] = tmp;
            pos = smallest;
        } else break;
    }
}

pub fn heappush(heap_arg: anytype, item_arg: anytype) anyerror!void {
    const T = @TypeOf(heap_arg);
    const d_ptr: ?*Dynamic = if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.child == Dynamic)
        heap_arg
    else
        null;

    var local_d = Dynamic.fromAny(heap_arg);
    const d = if (d_ptr) |p| p else &local_d;
    const item = Dynamic.fromAny(item_arg);
    if (d.value != .list_type) return;
    const list = d.value.list_type.items;
    const alloc = d.value.list_type.activeAlloc(@import("datatype/arena.zig").alloc);
    try list.append(alloc, item);

    var pos = list.items.len - 1;
    while (pos > 0) {
        const parent = (pos - 1) / 2;
        if (less(list.items[pos], list.items[parent])) {
            const tmp = list.items[pos];
            list.items[pos] = list.items[parent];
            list.items[parent] = tmp;
            pos = parent;
        } else break;
    }
}

pub fn heappop(heap_arg: anytype) Dynamic {
    const T = @TypeOf(heap_arg);
    const d_ptr: ?*Dynamic = if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.child == Dynamic)
        heap_arg
    else
        null;

    var local_d = Dynamic.fromAny(heap_arg);
    const d = if (d_ptr) |p| p else &local_d;
    if (d.value != .list_type or d.value.list_type.items.items.len == 0) return Dynamic.initNone();
    const list = d.value.list_type.items;
    const last = list.pop() orelse return Dynamic.initNone();
    if (list.items.len == 0) return last;

    const return_item = list.items[0];
    list.items[0] = last;
    siftDown(list.items, 0);
    return return_item;
}

pub fn heappushpop(heap_arg: anytype, item_arg: anytype) Dynamic {
    const item = Dynamic.fromAny(item_arg);
    const d = Dynamic.fromAny(heap_arg);
    if (d.value != .list_type or d.value.list_type.items.items.len == 0) return item;
    const list = d.value.list_type.items;
    if (less(list.items[0], item)) {
        const root = list.items[0];
        list.items[0] = item;
        siftDown(list.items, 0);
        return root;
    }
    return item;
}

pub fn heapreplace(heap_arg: anytype, item_arg: anytype) Dynamic {
    const item = Dynamic.fromAny(item_arg);
    const d = Dynamic.fromAny(heap_arg);
    if (d.value != .list_type or d.value.list_type.items.items.len == 0) return Dynamic.initNone();
    const list = d.value.list_type.items;
    const root = list.items[0];
    list.items[0] = item;
    siftDown(list.items, 0);
    return root;
}

pub fn heapify(heap_arg: anytype) void {
    const T = @TypeOf(heap_arg);
    const d_ptr: ?*Dynamic = if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.child == Dynamic)
        heap_arg
    else
        null;

    var local_d = Dynamic.fromAny(heap_arg);
    const d = if (d_ptr) |p| p else &local_d;
    if (d.value != .list_type) return;
    const list = d.value.list_type.items;
    const n = list.items.len;
    if (n <= 1) return;

    var i: usize = n / 2;
    while (i > 0) {
        i -= 1;
        siftDown(list.items, i);
    }
}

pub fn nlargest(n_arg: anytype, iter_arg: anytype) Dynamic {
    const n_dyn = Dynamic.fromAny(n_arg);
    const n_val = n_dyn.toInt();
    if (n_val <= 0) return Dynamic.initList(std.ArrayList(Dynamic).empty);
    const iter = Dynamic.fromAny(iter_arg);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    const total = iter.len();
    var idx: usize = 0;
    while (idx < total) : (idx += 1) list.append(alloc, iter.getItem(idx)) catch {};
    if (list.items.len == 0) return Dynamic.initList(list);
    std.mem.sort(Dynamic, list.items, {}, struct {
        fn gt(_: void, a: Dynamic, b: Dynamic) bool { return b.lt(a).toBool(); }
    }.gt);
    const k: usize = @intCast(@min(@as(u64, @intCast(n_val)), @as(u64, list.items.len)));
    list.shrinkRetainingCapacity(k);
    return Dynamic.initList(list);
}

pub fn nsmallest(n_arg: anytype, iter_arg: anytype) Dynamic {
    const n_dyn = Dynamic.fromAny(n_arg);
    const n_val = n_dyn.toInt();
    if (n_val <= 0) return Dynamic.initList(std.ArrayList(Dynamic).empty);
    const iter = Dynamic.fromAny(iter_arg);
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;
    const total = iter.len();
    var idx: usize = 0;
    while (idx < total) : (idx += 1) list.append(alloc, iter.getItem(idx)) catch {};
    if (list.items.len == 0) return Dynamic.initList(list);
    std.mem.sort(Dynamic, list.items, {}, struct {
        fn lt(_: void, a: Dynamic, b: Dynamic) bool { return a.lt(b).toBool(); }
    }.lt);
    const k: usize = @intCast(@min(@as(u64, @intCast(n_val)), @as(u64, list.items.len)));
    list.shrinkRetainingCapacity(k);
    return Dynamic.initList(list);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "heappush")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; try heappush(a[0], a[1]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "heappop")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return heappop(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "heappushpop")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return heappushpop(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "heapreplace")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return heapreplace(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "heapify")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; heapify(a[0]); return Dynamic.initNone(); } }.f } };
    if (std.mem.eql(u8, attr, "nlargest")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return nlargest(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "nsmallest")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return nsmallest(a[0], a[1]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
