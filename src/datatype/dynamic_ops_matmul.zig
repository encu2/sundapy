const std = @import("std");
const dynamic_mod = @import("dynamic.zig");
const Dynamic = dynamic_mod.Dynamic;
const zig_obj = @import("dynamic/zig_obj.zig");
const ops = @import("dynamic_ops.zig");
const arena = @import("arena.zig");

fn seqItems(d: Dynamic) ?[]const Dynamic {
    return switch (d.value) {
        .list_type => |l| l.items.items,
        .tuple_type => |t| t.items,
        else => null,
    };
}

fn isScalarNum(d: Dynamic) bool {
    return switch (d.value) {
        .i64_type, .i32_type, .i16_type, .i8_type,
        .u64_type, .u32_type, .u16_type, .u8_type,
        .float_type, .bool_type, .complex_type => true,
        else => false,
    };
}

fn validateMatrixRows(rows: []const Dynamic) usize {
    if (rows.len == 0) std.debug.panic("ValueError: matmul: empty matrix\n", .{});
    const first_row = seqItems(rows[0]) orelse std.debug.panic("TypeError: matmul: invalid matrix element\n", .{});
    const cols = first_row.len;
    if (cols == 0) std.debug.panic("ValueError: matmul: empty matrix row\n", .{});
    for (rows) |row_dyn| {
        const row = seqItems(row_dyn) orelse std.debug.panic("ValueError: matmul: ragged matrix\n", .{});
        if (row.len != cols) std.debug.panic("ValueError: matmul: ragged matrix\n", .{});
        for (row) |elem| {
            if (!isScalarNum(elem)) std.debug.panic("TypeError: matmul: non-numeric matrix element\n", .{});
        }
    }
    return cols;
}

fn validateVec(vec: []const Dynamic) void {
    if (vec.len == 0) std.debug.panic("ValueError: matmul: empty vector\n", .{});
    for (vec) |elem| {
        if (!isScalarNum(elem)) std.debug.panic("TypeError: matmul: non-numeric vector element\n", .{});
    }
}

fn dotRowCol(a: []const Dynamic, b: []const Dynamic) !Dynamic {
    var acc = try ops.mul(a[0], b[0]);
    var k: usize = 1;
    while (k < a.len) : (k += 1) {
        acc = try ops.add(acc, try ops.mul(a[k], b[k]));
    }
    return acc;
}

fn dotRowMatCol(row: []const Dynamic, mat_b: []const Dynamic, col_idx: usize) !Dynamic {
    var acc = try ops.mul(row[0], seqItems(mat_b[0]).?[col_idx]);
    var k: usize = 1;
    while (k < row.len) : (k += 1) {
        acc = try ops.add(acc, try ops.mul(row[k], seqItems(mat_b[k]).?[col_idx]));
    }
    return acc;
}

fn makeDynListOwned(alloc: std.mem.Allocator, owned_slice: []Dynamic) Dynamic {
    return Dynamic.initListWith(alloc, std.ArrayList(Dynamic).fromOwnedSlice(owned_slice));
}

pub fn matmul(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type or b.value == .zig_obj_type) {
        if (zig_obj.tryBinOp(a, b, .matmul, .rmatmul)) |res| return res;
    }
    if (ops.tryDictBinOp(a, b, "__matmul__")) |res| return res;
    if (ops.tryDictBinOp(b, a, "__rmatmul__")) |res| return res;
    if (a.value == .py_obj_type) {
        if (a.value.py_obj_type) |p| {
            return @import("python_abi.zig").sundapyBridge.doMath(p, b, "@") catch std.debug.panic("Python ABI Math Error for @\n", .{});
        }
    }
    if (b.value == .py_obj_type) {
        if (b.value.py_obj_type) |p| {
            return @import("python_abi.zig").sundapyBridge.doMathReverse(a, p, "@") catch std.debug.panic("Python ABI Math Error for @\n", .{});
        }
    }

    const a_items = seqItems(a) orelse std.debug.panic("TypeError: unsupported operand type(s) for @\n", .{});
    const b_items = seqItems(b) orelse std.debug.panic("TypeError: unsupported operand type(s) for @\n", .{});
    if (a_items.len == 0 or b_items.len == 0) std.debug.panic("ValueError: matmul: empty operand\n", .{});

    const a_is_2d = seqItems(a_items[0]) != null;
    const b_is_2d = seqItems(b_items[0]) != null;

    if (!a_is_2d and !b_is_2d) {
        validateVec(a_items);
        validateVec(b_items);
        if (a_items.len != b_items.len) std.debug.panic("ValueError: matmul: vector length mismatch\n", .{});
        return dotRowCol(a_items, b_items);
    }

    const alloc = arena.alloc;
    if (a_is_2d and b_is_2d) {
        const k_cols = validateMatrixRows(a_items);
        const n_cols = validateMatrixRows(b_items);
        if (k_cols != b_items.len) std.debug.panic("ValueError: matmul: dimension mismatch\n", .{});
        const out_rows = try alloc.alloc(Dynamic, a_items.len);
        errdefer alloc.free(out_rows);
        for (a_items, 0..) |row_dyn, i| {
            const row = seqItems(row_dyn).?;
            const out_row = try alloc.alloc(Dynamic, n_cols);
            errdefer alloc.free(out_row);
            for (0..n_cols) |j| {
                out_row[j] = try dotRowMatCol(row, b_items, j);
            }
            out_rows[i] = makeDynListOwned(alloc, out_row);
        }
        return makeDynListOwned(alloc, out_rows);
    }

    if (a_is_2d) {
        const k_cols = validateMatrixRows(a_items);
        validateVec(b_items);
        if (k_cols != b_items.len) std.debug.panic("ValueError: matmul: dimension mismatch\n", .{});
        const out = try alloc.alloc(Dynamic, a_items.len);
        errdefer alloc.free(out);
        for (a_items, 0..) |row_dyn, i| {
            out[i] = try dotRowCol(seqItems(row_dyn).?, b_items);
        }
        return makeDynListOwned(alloc, out);
    }

    // 1D @ 2D
    validateVec(a_items);
    const n_cols = validateMatrixRows(b_items);
    if (a_items.len != b_items.len) std.debug.panic("ValueError: matmul: dimension mismatch\n", .{});
    const out = try alloc.alloc(Dynamic, n_cols);
    errdefer alloc.free(out);
    for (0..n_cols) |j| {
        out[j] = try dotRowMatCol(a_items, b_items, j);
    }
    return makeDynListOwned(alloc, out);
}

pub fn imatmul(a: Dynamic, b: Dynamic) !Dynamic {
    if (a.value == .zig_obj_type) {
        const zo = a.value.zig_obj_type;
        if (zo.vtable.bin_op(zo.ptr, .imatmul, b) catch null) |res| {
            if (!(res.value == .str_type and std.mem.eql(u8, res.value.str_type, "NotImplemented"))) return res;
        }
    }
    if (ops.tryDictBinOp(a, b, "__imatmul__")) |res| return res;
    return matmul(a, b);
}
