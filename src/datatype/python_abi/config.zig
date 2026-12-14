const std = @import("std");
const builtin = @import("builtin");
const sym = @import("symbols.zig");
const cache = @import("cache.zig");

pub const PyStatus = sym.PyStatus;
pub const PyPreConfig = sym.PyPreConfig;
pub const PyConfigHead = sym.PyConfigHead;
pub const PyInterpreterConfig = sym.PyInterpreterConfig;

pub const GIL_DEFAULT: c_int = 0;
pub const GIL_SHARED: c_int = 1;
pub const GIL_OWN: c_int = 2;

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

pub var initialized_via_config: bool = false;
pub var isolated_mode_active: bool = false;

pub const Subinterpreter = struct {
    tstate: *anyopaque,
    prev_tstate: ?*anyopaque,
    gstate: ?c_int,

    pub fn end(self: *Subinterpreter) void {
        const end_fn = sym.fn_Py_EndInterpreter orelse return;
        const swap_fn = sym.fn_PyThreadState_Swap orelse return;
        _ = swap_fn(self.tstate);
        end_fn(self.tstate);
        _ = swap_fn(self.prev_tstate);
        cache.gilExit(self.gstate);
    }
};

pub fn isIsolatedEnv() bool {
    const raw = getenv("SUNDAPY_ISOLATED") orelse return false;
    const val = std.mem.span(raw);
    return std.mem.eql(u8, val, "1") or
        std.mem.eql(u8, val, "true") or
        std.mem.eql(u8, val, "TRUE") or
        std.mem.eql(u8, val, "yes") or
        std.mem.eql(u8, val, "YES");
}

pub fn statusHasError(st: PyStatus) bool {
    if (sym.fn_PyStatus_Exception) |exc_fn| {
        return exc_fn(st) != 0;
    }
    return st._type != 0;
}

pub fn hasPep587Config() bool {
    return sym.fn_PyConfig_InitPythonConfig != null and
        sym.fn_PyConfig_Clear != null and
        sym.fn_Py_InitializeFromConfig != null and
        sym.fn_PyStatus_Exception != null;
}

pub fn hasSubinterpreterConfig() bool {
    return sym.fn_Py_NewInterpreterFromConfig != null and
        sym.fn_Py_EndInterpreter != null and
        sym.fn_PyThreadState_Get != null and
        sym.fn_PyThreadState_Swap != null and
        sym.fn_PyStatus_Exception != null;
}

pub fn setConfigBytesString(cfg_ptr: *anyopaque, slot: *?*anyopaque, val: [*:0]const u8) bool {
    const set_fn = sym.fn_PyConfig_SetBytesString orelse return false;
    return !statusHasError(set_fn(cfg_ptr, slot, val));
}

pub fn setConfigString(cfg_ptr: *anyopaque, slot: *?*anyopaque, val: ?*const anyopaque) bool {
    const set_fn = sym.fn_PyConfig_SetString orelse return false;
    return !statusHasError(set_fn(cfg_ptr, slot, val));
}

fn preInitializeUtf8(isolated: bool) bool {
    const init_py = sym.fn_PyPreConfig_InitPythonConfig orelse return false;
    const preinit = sym.fn_Py_PreInitialize orelse return false;

    var pre: PyPreConfig = .{};
    if (isolated) {
        if (sym.fn_PyPreConfig_InitIsolatedConfig) |init_iso| {
            init_iso(&pre);
        } else {
            init_py(&pre);
        }
    } else {
        init_py(&pre);
    }
    pre.isolated = if (isolated) 1 else 0;
    pre.use_environment = if (isolated) 0 else 1;
    pre.utf8_mode = 1;
    pre.configure_locale = 1;

    return !statusHasError(preinit(&pre));
}

pub fn initPythonRuntime() void {
    const isolated = isIsolatedEnv();
    isolated_mode_active = isolated;
    initialized_via_config = false;

    _ = preInitializeUtf8(isolated);

    if (sym.fn_PyConfig_InitPythonConfig) |init_py| {
        if (sym.fn_Py_InitializeFromConfig) |init_from_cfg| {
            if (sym.fn_PyConfig_Clear) |clear_fn| {
                // Oversized aligned buffer protects across CPython 3.8–3.16 PyConfig size growth.
                var cfg_buf: [2048]u8 align(@alignOf(usize)) = @splat(0);
                const cfg_ptr: *anyopaque = @ptrCast(&cfg_buf);
                if (isolated) {
                    if (sym.fn_PyConfig_InitIsolatedConfig) |init_iso| {
                        init_iso(cfg_ptr);
                    } else {
                        init_py(cfg_ptr);
                    }
                } else {
                    init_py(cfg_ptr);
                }
                defer clear_fn(cfg_ptr);

                const head: *PyConfigHead = @ptrCast(@alignCast(&cfg_buf));
                head.isolated = if (isolated) 1 else 0;
                head.use_environment = if (isolated) 0 else 1;

                const st = init_from_cfg(cfg_ptr);
                if (!statusHasError(st)) {
                    initialized_via_config = true;
                    return;
                }
            }
        }
    }

    sym.fn_Py_Initialize();
}

pub fn newSubinterpreter(own_gil: bool, allow_threads: bool) !Subinterpreter {
    const new_fn = sym.fn_Py_NewInterpreterFromConfig orelse return error.UnsupportedOperation;
    const get_ts = sym.fn_PyThreadState_Get orelse return error.UnsupportedOperation;
    if (sym.fn_Py_EndInterpreter == null or sym.fn_PyThreadState_Swap == null) {
        return error.UnsupportedOperation;
    }

    const gstate = cache.gilEnter();
    const prev_tstate = get_ts();
    var sub_tstate: ?*anyopaque = null;
    const cfg = PyInterpreterConfig{
        .use_main_obmalloc = if (own_gil) 0 else 1,
        .allow_fork = 0,
        .allow_exec = 0,
        .allow_threads = if (allow_threads) 1 else 0,
        .allow_daemon_threads = 0,
        .check_multi_interp_extensions = 1,
        .gil = if (own_gil) GIL_OWN else GIL_SHARED,
    };
    const st = new_fn(&sub_tstate, &cfg);
    if (statusHasError(st) or sub_tstate == null) {
        cache.gilExit(gstate);
        return error.SubinterpreterInitFailed;
    }

    return .{
        .tstate = sub_tstate.?,
        .prev_tstate = prev_tstate,
        .gstate = gstate,
    };
}

test "PEP 587 and PEP 684 struct layout invariants" {
    try std.testing.expectEqual(@as(usize, 20), @sizeOf(PyConfigHead));
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(PyConfigHead, "_config_init"));
    try std.testing.expectEqual(@as(usize, 4), @offsetOf(PyConfigHead, "isolated"));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(PyConfigHead, "use_environment"));
    try std.testing.expectEqual(@as(usize, 28), @sizeOf(PyInterpreterConfig));
    const expected_pre_size: usize = if (builtin.target.os.tag == .windows) 44 else 40;
    try std.testing.expectEqual(expected_pre_size, @sizeOf(PyPreConfig));
}
