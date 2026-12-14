const std = @import("std");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;

pub const sym = @import("python_abi/symbols.zig");
pub const cache = @import("python_abi/cache.zig");
pub const conv = @import("python_abi/conv.zig");
pub const config = @import("python_abi/config.zig");
pub const buffer = @import("python_abi/buffer.zig");
pub const scope = @import("python_abi/scope.zig");
const bootstrap = @import("python_abi/bootstrap.zig");

pub const sundapyBridge = struct {
    pub const PythonAbi = sundapyBridge;
    pub const PikaPython = sundapyBridge;
    pub const BufferView = buffer.BufferView;
    pub const Py_buffer = buffer.Py_buffer;
    pub const Subinterpreter = config.Subinterpreter;
    pub const PyInterpreterConfig = config.PyInterpreterConfig;
    pub const PyScope = scope.PyScope;
    pub const pyScopeEnter = scope.pyScopeEnter;
    pub const pyScopeExit = scope.pyScopeExit;
    pub const pyScopeTrack = scope.pyScopeTrack;
    pub const pyScopeEscape = scope.pyScopeEscape;

    pub fn setMultithreaded(enabled: bool) void {
        if (!enabled) return;
        cache.multithreaded = true;
        if (cache.initialized and !cache.gil_released and sym.lib != null) {
            cache.gil_released = true;
            sym._main_thread_state = sym.fn_PyEval_SaveThread();
        }
    }

    pub fn init() !void {
        if (cache.initialized) return;
        if (sym.lib == null) try sym.loadSymbols();

        config.initPythonRuntime();
        _ = sym.fn_PyRun_SimpleString(bootstrap.BOOTSTRAP_PY);

        if (std.c.getenv("SUNDAPY_SHARED_GIL")) |v| {
            if (std.mem.eql(u8, std.mem.span(v), "1")) cache.multithreaded = true;
        }
        cache.initialized = true;
        if (cache.multithreaded) {
            cache.gil_released = true;
            sym._main_thread_state = sym.fn_PyEval_SaveThread();
        } else {
            cache.gil_released = false;
            sym._main_thread_state = null;
        }
    }

    pub fn deinit() void {
        if (sym.lib == null or !cache.initialized) return;
        if (cache.gil_released) {
            sym.fn_PyEval_RestoreThread(sym._main_thread_state);
            sym._main_thread_state = null;
            cache.gil_released = false;
        }
        cache.clearUnlocked();
        _ = sym.fn_Py_FinalizeEx();
        cache.initialized = false;
    }

    fn finishPyObjResultUnlocked(raw_obj: *anyopaque) Dynamic {
        if (raw_obj == sym.py_none or raw_obj == sym.py_true or raw_obj == sym.py_false or raw_obj == sym.py_ellipsis) {
            return conv.pyObjectToDynamicUnlocked(raw_obj, null);
        }
        var t_obj: ?*anyopaque = null;
        if (sym.fn_PyObject_Type) |tp_fn| t_obj = tp_fn(raw_obj);
        defer if (t_obj) |t| sym.fn_Py_DecRef(t);

        const resolved = cache.evalCoroIfNeededUnlocked(raw_obj, t_obj);
        return conv.pyObjectToDynamicUnlocked(resolved, if (resolved == raw_obj) t_obj else null);
    }

    pub fn importModule(name: [*c]const u8) !Dynamic {
        if (!cache.initialized) try init();
        const _gstate = cache.gilEnter();
        defer cache.gilExit(_gstate);

        const py_name = sym.fn_PyUnicode_DecodeFSDefault(name);
        defer sym.fn_Py_DecRef(py_name);

        const module = sym.fn_PyImport_Import(py_name) orelse {
            sym.fn_PyErr_Print();
            return error.ImportError;
        };
        const mod_slice = std.mem.span(@as([*:0]const u8, @ptrCast(name)));
        if (std.mem.eql(u8, mod_slice, "httpx") or std.mem.startsWith(u8, mod_slice, "httpx.")) {
            _ = sym.fn_PyRun_SimpleString(bootstrap.HTTPX_PATCH_PY);
        }
        scope.trackUnlocked(module);
        return Dynamic{ .value = .{ .py_obj_type = module } };
    }

    pub fn getAttribute(obj: *anyopaque, attr: []const u8) !Dynamic {
        if (sym.lib == null) return error.PythonNotLoaded;
        const _gstate = cache.gilEnter();
        defer cache.gilExit(_gstate);

        const key = cache.getAttrKeyUnlocked(attr) orelse return error.PythonError;
        defer if (key.owned) sym.fn_Py_DecRef(key.ptr);

        var method_obj: ?*anyopaque = null;
        if (sym.fn_PyObject_GetOptionalAttr) |opt_get| {
            const rc = opt_get(obj, key.ptr, &method_obj);
            if (rc < 0) {
                sym.fn_PyErr_Print();
                return error.PythonError;
            }
        } else if (sym.fn_PyObject_GetAttr) |ga| {
            method_obj = ga(obj, key.ptr);
            if (method_obj == null) sym.fn_PyErr_Clear();
        } else {
            var attr_c: [256]u8 = undefined;
            if (attr.len >= 256) return error.AttributeTooLong;
            @memcpy(attr_c[0..attr.len], attr);
            attr_c[attr.len] = 0;
            method_obj = sym.fn_PyObject_GetAttrString(obj, @ptrCast(&attr_c));
            if (method_obj == null) sym.fn_PyErr_Clear();
        }

        if (method_obj) |mo| return finishPyObjResultUnlocked(mo);

        // Only modules/packages can expose unimported submodules (e.g. PIL.Image).
        var is_mod = (sym.py_module_type == null or sym.fn_PyObject_Type == null);
        if (!is_mod) {
            if (sym.fn_PyObject_Type.?(obj)) |t| {
                defer sym.fn_Py_DecRef(t);
                is_mod = (t == sym.py_module_type);
            }
        }
        if (is_mod) {
            const name_key = cache.getKnownKeyUnlocked(&cache.k_name, "__name__");
            const mod_name_obj = if (name_key != null and sym.fn_PyObject_GetAttr != null)
                sym.fn_PyObject_GetAttr.?(obj, name_key.?)
            else
                sym.fn_PyObject_GetAttrString(obj, "__name__");
            if (mod_name_obj) |m_obj| {
                defer sym.fn_Py_DecRef(m_obj);
                var size: isize = 0;
                const mod_name_ptr = sym.fn_PyUnicode_AsUTF8AndSize(m_obj, &size);
                if (mod_name_ptr != null and size > 0) {
                    const mod_name = mod_name_ptr[0..@intCast(size)];
                    var full_name_buf: [512]u8 = undefined;
                    if (mod_name.len + 1 + attr.len < 512) {
                        @memcpy(full_name_buf[0..mod_name.len], mod_name);
                        full_name_buf[mod_name.len] = '.';
                        @memcpy(full_name_buf[mod_name.len + 1 .. mod_name.len + 1 + attr.len], attr);
                        full_name_buf[mod_name.len + 1 + attr.len] = 0;
                        const sub_py_name = sym.fn_PyUnicode_DecodeFSDefault(@ptrCast(&full_name_buf));
                        defer sym.fn_Py_DecRef(sub_py_name);
                        if (sym.fn_PyImport_Import(sub_py_name)) |sm| {
                            scope.trackUnlocked(sm);
                            return Dynamic{ .value = .{ .py_obj_type = sm } };
                        }
                        sym.fn_PyErr_Clear();
                    }
                }
            } else {
                sym.fn_PyErr_Clear();
            }
        }
        return error.AttributeNotFound;
    }

    pub fn setAttribute(obj: *anyopaque, attr: []const u8, val: Dynamic) !void {
        if (sym.lib == null) return error.PythonNotLoaded;
        const _gstate = cache.gilEnter();
        defer cache.gilExit(_gstate);

        const py_val = conv.dynamicToPyObjectUnlocked(val) orelse return error.TypeError;
        defer sym.fn_Py_DecRef(py_val);

        if (sym.fn_PyObject_SetAttr) |set_attr| {
            const key = cache.getAttrKeyUnlocked(attr) orelse return error.PythonError;
            defer if (key.owned) sym.fn_Py_DecRef(key.ptr);
            if (set_attr(obj, key.ptr, py_val) < 0) {
                sym.fn_PyErr_Clear();
                return error.PythonError;
            }
            return;
        }
        if (sym.fn_PyObject_SetAttrString) |pySetAttr| {
            var attr_c: [256]u8 = undefined;
            if (attr.len >= 256) return error.AttributeTooLong;
            @memcpy(attr_c[0..attr.len], attr);
            attr_c[attr.len] = 0;
            if (pySetAttr(obj, @ptrCast(&attr_c), py_val) < 0) {
                sym.fn_PyErr_Clear();
                return error.PythonError;
            }
        }
    }

    fn buildKwargsDictUnlocked(kw_opt: ?Dynamic) ?*anyopaque {
        const kw = kw_opt orelse return null;
        if (kw.value != .dict_type) return null;
        const d = kw.value.dict_type;
        d.lock();
        defer d.unlock();
        if (d.map.count() == 0) return null;

        const kwargs_dict = sym.fn_PyDict_New() orelse return null;
        var it = d.map.iterator();
        while (it.next()) |entry| {
            const kd = entry.value_ptr.key;
            var owned_k = true;
            const py_k: ?*anyopaque = if (kd.value == .str_type) blk: {
                const ak = cache.getAttrKeyUnlocked(kd.value.str_type) orelse break :blk null;
                owned_k = ak.owned;
                break :blk ak.ptr;
            } else conv.dynamicToPyObjectUnlocked(kd);
            if (py_k == null) continue;
            defer if (owned_k) sym.fn_Py_DecRef(py_k.?);

            const v_obj = conv.dynamicToPyObjectUnlocked(entry.value_ptr.value) orelse continue;
            defer sym.fn_Py_DecRef(v_obj);
            if (sym.fn_PyDict_SetItem) |set_d| {
                _ = set_d(kwargs_dict, py_k.?, v_obj);
            } else if (sym.fn_PyObject_SetItem) |set_i| {
                _ = set_i(kwargs_dict, py_k.?, v_obj);
            }
        }
        return kwargs_dict;
    }

    fn convertStackArgsUnlocked(args: []const Dynamic, out: *[16]?*anyopaque, converted: *usize) bool {
        for (args, 0..) |arg, i| {
            out[i] = conv.dynamicOrNoneUnlocked(arg) orelse return false;
            converted.* = i + 1;
        }
        return true;
    }

    pub fn callObject(func: *anyopaque, alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) !Dynamic {
        _ = alloc;
        if (sym.lib == null) return error.PythonNotLoaded;
        const _gstate = cache.gilEnter();
        defer cache.gilExit(_gstate);

        const kwargs_dict = buildKwargsDictUnlocked(kwargs);
        defer if (kwargs_dict) |d| sym.fn_Py_DecRef(d);

        var res: ?*anyopaque = null;
        if (kwargs_dict == null and args.len == 0 and sym.fn_PyObject_CallNoArgs != null) {
            res = sym.fn_PyObject_CallNoArgs.?(func);
        } else if (kwargs_dict == null and args.len == 1 and sym.fn_PyObject_CallOneArg != null) {
            const a0 = conv.dynamicOrNoneUnlocked(args[0]) orelse return error.PythonError;
            defer sym.fn_Py_DecRef(a0);
            res = sym.fn_PyObject_CallOneArg.?(func, a0);
        } else if (args.len <= 16 and ((kwargs_dict == null and sym.fn_PyObject_Vectorcall != null) or
            (kwargs_dict != null and sym.fn_PyObject_VectorcallDict != null)))
        {
            var py_args: [16]?*anyopaque = @splat(null);
            var converted: usize = 0;
            defer for (py_args[0..converted]) |p| {
                if (p) |ptr| sym.fn_Py_DecRef(ptr);
            };
            if (!convertStackArgsUnlocked(args, &py_args, &converted)) return error.PythonError;
            const args_ptr: ?[*]const ?*anyopaque = if (args.len > 0) &py_args else null;
            res = if (kwargs_dict) |kd|
                sym.fn_PyObject_VectorcallDict.?(func, args_ptr, args.len, kd)
            else
                sym.fn_PyObject_Vectorcall.?(func, args_ptr, args.len, null);
        }

        if (res == null and (sym.fn_PyErr_Occurred == null or sym.fn_PyErr_Occurred.?() == null)) {
            const args_tuple = sym.fn_PyTuple_New(@intCast(args.len)) orelse return error.PythonError;
            defer sym.fn_Py_DecRef(args_tuple);
            for (args, 0..) |arg, i| {
                const py_arg = conv.dynamicOrNoneUnlocked(arg) orelse return error.PythonError;
                _ = sym.fn_PyTuple_SetItem(args_tuple, @intCast(i), py_arg);
            }
            res = if (kwargs_dict != null)
                sym.fn_PyObject_Call(func, args_tuple, kwargs_dict)
            else
                sym.fn_PyObject_CallObject(func, args_tuple);
        }

        if (res == null) {
            sym.fn_PyErr_Print();
            return error.PythonError;
        }
        return finishPyObjResultUnlocked(res.?);
    }

    pub const dynamicToPyObject = conv.dynamicToPyObject;
    pub const getLength = conv.getLength;
    pub const getItem = conv.getItem;
    pub const compare = conv.compare;
    pub const isTrue = conv.isTrue;
    pub const getString = conv.getString;
    pub const getDynamicItem = conv.getDynamicItem;
    pub const setDynamicItem = conv.setDynamicItem;
    pub const delDynamicItem = conv.delDynamicItem;
    pub const getDynamicSlice = conv.getDynamicSlice;
    pub const setDynamicSlice = conv.setDynamicSlice;
    pub const doMath = conv.doMath;
    pub const doMathReverse = conv.doMathReverse;

    pub const hasPep587Config = config.hasPep587Config;
    pub const hasSubinterpreterConfig = config.hasSubinterpreterConfig;
    pub const newSubinterpreter = config.newSubinterpreter;
    pub const hasBufferProtocol = buffer.hasBufferProtocol;

    pub fn isInitializedViaConfig() bool {
        return config.initialized_via_config;
    }

    pub fn isIsolatedMode() bool {
        return config.isolated_mode_active;
    }

    pub fn checkBuffer(val: Dynamic) bool {
        return switch (val.value) {
            .py_obj_type => |p_opt| if (p_opt) |p| buffer.checkBufferRaw(p) else false,
            else => false,
        };
    }

    pub fn acquireBuffer(val: Dynamic, flags: c_int) !buffer.BufferView {
        return switch (val.value) {
            .py_obj_type => |p_opt| if (p_opt) |p| buffer.acquireBufferRaw(p, flags) else error.TypeError,
            else => error.TypeError,
        };
    }

    pub fn acquireContiguousView(val: Dynamic, writable: bool) !buffer.BufferView {
        return switch (val.value) {
            .py_obj_type => |p_opt| if (p_opt) |p| buffer.acquireContiguousRaw(p, writable) else error.TypeError,
            else => error.TypeError,
        };
    }

    pub fn copyContiguousBytes(allocator: std.mem.Allocator, val: Dynamic) ![]u8 {
        return switch (val.value) {
            .py_obj_type => |p_opt| if (p_opt) |p| buffer.copyContiguousBytesRaw(allocator, p) else error.TypeError,
            .bytes_type => |b| allocator.dupe(u8, b),
            .str_type => |s| allocator.dupe(u8, s),
            else => error.TypeError,
        };
    }
};

test {
    _ = scope;
    _ = buffer;
}
