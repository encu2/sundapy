const std = @import("std");
const dynamic = @import("../dynamic.zig");
const Dynamic = dynamic.Dynamic;
const sym = @import("symbols.zig");
const cache = @import("cache.zig");
const scope = @import("scope.zig");

pub fn pyObjectToDynamicUnlocked(obj: *anyopaque, known_type: ?*anyopaque) Dynamic {
    if (obj == sym.py_none) {
        sym.fn_Py_DecRef(obj);
        return Dynamic{ .value = .{ .none_type = {} } };
    }
    if (obj == sym.py_ellipsis) {
        sym.fn_Py_DecRef(obj);
        return Dynamic{ .value = .{ .ellipsis_type = {} } };
    }
    if (obj == sym.py_true or obj == sym.py_false) {
        const is_t = (obj == sym.py_true);
        sym.fn_Py_DecRef(obj);
        return Dynamic{ .value = .{ .bool_type = is_t } };
    }

    var fetched_t: ?*anyopaque = null;
    const t_opt = known_type orelse if (sym.fn_PyObject_Type) |tp_fn| blk: {
        fetched_t = tp_fn(obj);
        break :blk fetched_t;
    } else null;
    defer if (fetched_t) |ft| sym.fn_Py_DecRef(ft);

    if (t_opt) |t| {
        if (t == sym.py_long_type) {
            if (sym.fn_PyLong_AsLongLongAndOverflow) |as_ll| {
                var overflow: c_int = 0;
                const val = as_ll(obj, &overflow);
                if (overflow == 0 and (sym.fn_PyErr_Occurred == null or sym.fn_PyErr_Occurred.?() == null)) {
                    sym.fn_Py_DecRef(obj);
                    return Dynamic{ .value = .{ .i64_type = val } };
                }
                sym.fn_PyErr_Clear();
            }
            scope.trackUnlocked(obj);
            return Dynamic{ .value = .{ .py_obj_type = obj } };
        }
        if (t == sym.py_float_type) {
            const val = sym.fn_PyFloat_AsDouble(obj);
            if (sym.fn_PyErr_Occurred == null or sym.fn_PyErr_Occurred.?() == null) {
                sym.fn_Py_DecRef(obj);
                return Dynamic{ .value = .{ .float_type = val } };
            }
            sym.fn_PyErr_Clear();
            scope.trackUnlocked(obj);
            return Dynamic{ .value = .{ .py_obj_type = obj } };
        }
        if (t == @as(*anyopaque, sym.fn_PyBool_Type)) {
            const b = sym.fn_PyObject_IsTrue(obj);
            if (b >= 0) {
                sym.fn_Py_DecRef(obj);
                return Dynamic{ .value = .{ .bool_type = (b == 1) } };
            }
            sym.fn_PyErr_Clear();
        }
    }
    scope.trackUnlocked(obj);
    return Dynamic{ .value = .{ .py_obj_type = obj } };
}

pub fn dynamicOrNoneUnlocked(item: Dynamic) ?*anyopaque {
    if (dynamicToPyObjectUnlocked(item)) |p| return p;
    if (sym.py_none) |n| {
        sym.fn_Py_IncRef(n);
        return n;
    }
    return null;
}

fn incRefOrNull(p: ?*anyopaque) ?*anyopaque {
    if (p) |ptr| sym.fn_Py_IncRef(ptr);
    return p;
}

pub fn dynamicToPyObjectUnlocked(arg: Dynamic) ?*anyopaque {
    return switch (arg.value) {
        .none_type => incRefOrNull(sym.py_none),
        .ellipsis_type => incRefOrNull(sym.py_ellipsis),
        .str_type => |s| sym.fn_PyUnicode_FromStringAndSize(if (s.len > 0) @ptrCast(s.ptr) else "", @intCast(s.len)),
        .bytes_type => |b| sym.fn_PyBytes_FromStringAndSize(if (b.len > 0) @ptrCast(b.ptr) else "", @intCast(b.len)),
        .i64_type => |i| sym.fn_PyLong_FromLongLong(i),
        .i32_type => |i| sym.fn_PyLong_FromLongLong(@as(i64, i)),
        .i16_type => |i| sym.fn_PyLong_FromLongLong(@as(i64, i)),
        .i8_type => |i| sym.fn_PyLong_FromLongLong(@as(i64, i)),
        .u64_type => |u| if (sym.fn_PyLong_FromUnsignedLongLong) |f| f(u) else sym.fn_PyLong_FromLongLong(@as(i64, @bitCast(u))),
        .u32_type => |u| sym.fn_PyLong_FromLongLong(@as(i64, u)),
        .u16_type => |u| sym.fn_PyLong_FromLongLong(@as(i64, u)),
        .u8_type => |u| sym.fn_PyLong_FromLongLong(@as(i64, u)),
        .float_type => |f| sym.fn_PyFloat_FromDouble(f),
        .bool_type => |b| incRefOrNull(if (b) sym.py_true else sym.py_false) orelse sym.fn_PyBool_FromLong(if (b) 1 else 0),
        .py_obj_type => |p| incRefOrNull(p),
        .list_type => |l| {
            const py_list = sym.fn_PyList_New(@intCast(l.items.items.len)) orelse return null;
            for (l.items.items, 0..) |item, i| {
                const py_item = dynamicOrNoneUnlocked(item) orelse {
                    sym.fn_Py_DecRef(py_list);
                    return null;
                };
                _ = sym.fn_PyList_SetItem(py_list, @intCast(i), py_item);
            }
            return py_list;
        },
        .tuple_type => |t| {
            const py_tuple = sym.fn_PyTuple_New(@intCast(t.items.len)) orelse return null;
            for (t.items, 0..) |item, i| {
                const py_item = dynamicOrNoneUnlocked(item) orelse {
                    sym.fn_Py_DecRef(py_tuple);
                    return null;
                };
                _ = sym.fn_PyTuple_SetItem(py_tuple, @intCast(i), py_item);
            }
            return py_tuple;
        },
        .dict_type => |d| {
            const py_dict = sym.fn_PyDict_New() orelse return null;
            d.lock();
            defer d.unlock();
            var it = d.map.iterator();
            while (it.next()) |entry| {
                const py_k = dynamicToPyObjectUnlocked(entry.value_ptr.key) orelse continue;
                defer sym.fn_Py_DecRef(py_k);
                const v_obj = dynamicToPyObjectUnlocked(entry.value_ptr.value) orelse continue;
                defer sym.fn_Py_DecRef(v_obj);
                if (sym.fn_PyDict_SetItem) |set_dict_item| {
                    _ = set_dict_item(py_dict, py_k, v_obj);
                } else if (sym.fn_PyObject_SetItem) |set_item| {
                    _ = set_item(py_dict, py_k, v_obj);
                }
            }
            return py_dict;
        },
        else => null,
    };
}

pub fn dynamicToPyObject(arg: Dynamic) ?*anyopaque {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    return dynamicToPyObjectUnlocked(arg);
}

pub fn getLength(obj: *anyopaque) usize {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const length = sym.fn_PyObject_Length(obj);
    if (length < 0) {
        sym.fn_PyErr_Clear();
        return 0;
    }
    return @intCast(length);
}

pub fn getItem(obj: *anyopaque, idx: usize) Dynamic {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const item = sym.fn_PySequence_GetItem(obj, @intCast(idx));
    if (item == null) {
        sym.fn_PyErr_Clear();
        return Dynamic{ .value = .{ .none_type = {} } };
    }
    return pyObjectToDynamicUnlocked(item.?, null);
}

pub fn compare(obj1: *anyopaque, val2: Dynamic, op: c_int) bool {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const py_val2 = dynamicToPyObjectUnlocked(val2) orelse return false;
    defer sym.fn_Py_DecRef(py_val2);
    const res = sym.fn_PyObject_RichCompareBool(obj1, py_val2, op);
    if (res < 0) {
        sym.fn_PyErr_Clear();
        return false;
    }
    return res == 1;
}

pub fn isTrue(obj: *anyopaque) bool {
    if (obj == sym.py_none or obj == sym.py_false) return false;
    if (obj == sym.py_true or obj == sym.py_ellipsis) return true;
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const res = sym.fn_PyObject_IsTrue(obj);
    if (res < 0) {
        sym.fn_PyErr_Clear();
        return false;
    }
    return res == 1;
}

pub fn getString(obj: *anyopaque) []const u8 {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);

    var str_obj: ?*anyopaque = null;
    var owned_str = false;
    if (sym.fn_PyObject_Type != null and sym.py_unicode_type != null) {
        if (sym.fn_PyObject_Type.?(obj)) |t| {
            defer sym.fn_Py_DecRef(t);
            if (t == sym.py_unicode_type) str_obj = obj;
        }
    }
    if (str_obj == null) {
        str_obj = sym.fn_PyObject_Str(obj) orelse {
            sym.fn_PyErr_Print();
            return "<error formatting python object>";
        };
        owned_str = true;
    }
    defer if (owned_str) sym.fn_Py_DecRef(str_obj.?);

    var sz: isize = 0;
    const utf8 = sym.fn_PyUnicode_AsUTF8AndSize(str_obj.?, &sz);
    if (utf8 == null or sz < 0) {
        sym.fn_PyErr_Print();
        return "<error extracting python string>";
    }
    if (sz == 0) return "";
    return std.heap.c_allocator.dupe(u8, utf8[0..@intCast(sz)]) catch "<oom formatting python string>";
}

fn dynamicListToPyTupleUnlocked(l: anytype) ?*anyopaque {
    const py_tuple = sym.fn_PyTuple_New(@intCast(l.items.items.len)) orelse return null;
    for (l.items.items, 0..) |item, i| {
        const py_item = dynamicOrNoneUnlocked(item) orelse {
            sym.fn_Py_DecRef(py_tuple);
            return null;
        };
        _ = sym.fn_PyTuple_SetItem(py_tuple, @intCast(i), py_item);
    }
    return py_tuple;
}

pub fn getDynamicItem(obj: *anyopaque, alloc: std.mem.Allocator, key: Dynamic) !Dynamic {
    _ = alloc;
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);

    const py_key = dynamicToPyObjectUnlocked(key) orelse return error.PythonError;
    defer sym.fn_Py_DecRef(py_key);

    var item = sym.fn_PyObject_GetItem(obj, py_key);
    if (item == null and key.value == .list_type) {
        sym.fn_PyErr_Clear();
        if (dynamicListToPyTupleUnlocked(key.value.list_type)) |pt| {
            defer sym.fn_Py_DecRef(pt);
            item = sym.fn_PyObject_GetItem(obj, pt);
        }
    }
    if (item == null) {
        sym.fn_PyErr_Print();
        return error.PythonError;
    }
    return pyObjectToDynamicUnlocked(item.?, null);
}

fn applyPyBinaryOpUnlocked(lhs: *anyopaque, rhs: *anyopaque, op: []const u8) !Dynamic {
    var res: ?*anyopaque = null;
    if (std.mem.eql(u8, op, "+")) {
        res = sym.fn_PyNumber_Add(lhs, rhs);
    } else if (std.mem.eql(u8, op, "-")) {
        res = sym.fn_PyNumber_Subtract(lhs, rhs);
    } else if (std.mem.eql(u8, op, "*")) {
        res = sym.fn_PyNumber_Multiply(lhs, rhs);
    } else if (std.mem.eql(u8, op, "/")) {
        res = sym.fn_PyNumber_TrueDivide(lhs, rhs);
    } else if (std.mem.eql(u8, op, "**")) {
        if (sym.fn_PyNumber_Power) |f| res = f(lhs, rhs, sym.py_none orelse lhs);
    } else {
        const opt_ops = [_]struct { sym_op: []const u8, func: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque }{
            .{ .sym_op = "//", .func = sym.fn_PyNumber_FloorDivide },
            .{ .sym_op = "%", .func = sym.fn_PyNumber_Remainder },
            .{ .sym_op = "&", .func = sym.fn_PyNumber_And },
            .{ .sym_op = "|", .func = sym.fn_PyNumber_Or },
            .{ .sym_op = "^", .func = sym.fn_PyNumber_Xor },
            .{ .sym_op = "<<", .func = sym.fn_PyNumber_Lshift },
            .{ .sym_op = ">>", .func = sym.fn_PyNumber_Rshift },
            .{ .sym_op = "@", .func = sym.fn_PyNumber_MatrixMultiply },
            .{ .sym_op = "@=", .func = sym.fn_PyNumber_InPlaceMatrixMultiply orelse sym.fn_PyNumber_MatrixMultiply },
        };
        for (opt_ops) |entry| {
            if (std.mem.eql(u8, op, entry.sym_op)) {
                if (entry.func) |f| res = f(lhs, rhs);
                break;
            }
        }
    }
    if (res == null) {
        sym.fn_PyErr_Print();
        return error.MathError;
    }
    return pyObjectToDynamicUnlocked(res.?, null);
}

pub fn doMathReverse(val1: Dynamic, obj2: *anyopaque, op: []const u8) !Dynamic {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const py_val1 = dynamicToPyObjectUnlocked(val1) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_val1);
    return applyPyBinaryOpUnlocked(py_val1, obj2, op);
}

pub fn doMath(obj1: *anyopaque, val2: Dynamic, op: []const u8) !Dynamic {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const py_val2 = dynamicToPyObjectUnlocked(val2) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_val2);
    return applyPyBinaryOpUnlocked(obj1, py_val2, op);
}

pub fn setDynamicItem(obj: *anyopaque, index: Dynamic, value: Dynamic) !void {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const set_fn = sym.fn_PyObject_SetItem orelse return error.TypeError;
    const py_key = dynamicToPyObjectUnlocked(index) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_key);
    const py_val = dynamicToPyObjectUnlocked(value) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_val);

    var res = set_fn(obj, py_key, py_val);
    if (res != 0 and index.value == .list_type) {
        sym.fn_PyErr_Clear();
        if (dynamicListToPyTupleUnlocked(index.value.list_type)) |pt| {
            defer sym.fn_Py_DecRef(pt);
            res = set_fn(obj, pt, py_val);
        }
    }
    if (res != 0) {
        sym.fn_PyErr_Clear();
        return error.KeyError;
    }
}

pub fn delDynamicItem(obj: *anyopaque, index: Dynamic) !void {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const del_fn = sym.fn_PyObject_DelItem orelse return error.TypeError;
    const py_key = dynamicToPyObjectUnlocked(index) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_key);
    if (del_fn(obj, py_key) != 0) {
        sym.fn_PyErr_Clear();
        return error.KeyError;
    }
}

fn makePySliceUnlocked(start: Dynamic, stop: Dynamic, step: Dynamic) ?*anyopaque {
    const slice_fn = sym.fn_PySlice_New orelse return null;
    const py_start: ?*anyopaque = if (start.value != .none_type) dynamicToPyObjectUnlocked(start) else null;
    defer if (py_start) |ps| sym.fn_Py_DecRef(ps);
    const py_stop: ?*anyopaque = if (stop.value != .none_type) dynamicToPyObjectUnlocked(stop) else null;
    defer if (py_stop) |ps| sym.fn_Py_DecRef(ps);
    const py_step: ?*anyopaque = if (step.value != .none_type) dynamicToPyObjectUnlocked(step) else null;
    defer if (py_step) |ps| sym.fn_Py_DecRef(ps);
    return slice_fn(py_start, py_stop, py_step);
}

pub fn getDynamicSlice(obj: *anyopaque, start: Dynamic, stop: Dynamic, step: Dynamic) !Dynamic {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const slice_obj = makePySliceUnlocked(start, stop, step) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(slice_obj);
    const res_obj = sym.fn_PyObject_GetItem(obj, slice_obj) orelse {
        sym.fn_PyErr_Clear();
        return error.TypeError;
    };
    return pyObjectToDynamicUnlocked(res_obj, null);
}

pub fn makePySlice(start: Dynamic, stop: Dynamic, step: Dynamic) ?*anyopaque {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    return makePySliceUnlocked(start, stop, step);
}

pub fn setDynamicSlice(obj: *anyopaque, start: Dynamic, stop: Dynamic, step: Dynamic, value: Dynamic) !void {
    const _gstate = cache.gilEnter();
    defer cache.gilExit(_gstate);
    const set_fn = sym.fn_PyObject_SetItem orelse return error.TypeError;
    const slice_obj = makePySliceUnlocked(start, stop, step) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(slice_obj);
    const py_val = dynamicToPyObjectUnlocked(value) orelse return error.TypeError;
    defer sym.fn_Py_DecRef(py_val);
    if (set_fn(obj, slice_obj, py_val) != 0) {
        sym.fn_PyErr_Clear();
        return error.TypeError;
    }
}
