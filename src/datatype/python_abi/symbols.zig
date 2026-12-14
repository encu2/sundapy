const std = @import("std");
const builtin = @import("builtin");
const discovery = @import("discovery.zig");

pub const PyStatus = extern struct {
    _type: c_int = 0,
    func: ?[*:0]const u8 = null,
    err_msg: ?[*:0]const u8 = null,
    exitcode: c_int = 0,
};

pub const PyPreConfig = if (builtin.target.os.tag == .windows) extern struct {
    _config_init: c_int = 0,
    parse_argv: c_int = 0,
    isolated: c_int = 0,
    use_environment: c_int = 1,
    configure_locale: c_int = 1,
    coerce_c_locale: c_int = -1,
    coerce_c_locale_warn: c_int = 0,
    legacy_windows_fs_encoding: c_int = 0,
    utf8_mode: c_int = -1,
    dev_mode: c_int = -1,
    allocator: c_int = 0,
} else extern struct {
    _config_init: c_int = 0,
    parse_argv: c_int = 0,
    isolated: c_int = 0,
    use_environment: c_int = 1,
    configure_locale: c_int = 1,
    coerce_c_locale: c_int = -1,
    coerce_c_locale_warn: c_int = 0,
    utf8_mode: c_int = -1,
    dev_mode: c_int = -1,
    allocator: c_int = 0,
};

pub const PyConfigHead = extern struct {
    _config_init: c_int,
    isolated: c_int,
    use_environment: c_int,
    dev_mode: c_int,
    install_signal_handlers: c_int,
};

pub const PyInterpreterConfig = extern struct {
    use_main_obmalloc: c_int = 0,
    allow_fork: c_int = 0,
    allow_exec: c_int = 0,
    allow_threads: c_int = 1,
    allow_daemon_threads: c_int = 0,
    check_multi_interp_extensions: c_int = 1,
    gil: c_int = 2,
};

pub const Py_buffer = extern struct {
    buf: ?*anyopaque = null,
    obj: ?*anyopaque = null,
    len: isize = 0,
    itemsize: isize = 0,
    readonly: c_int = 0,
    ndim: c_int = 0,
    format: ?[*:0]u8 = null,
    shape: ?[*]isize = null,
    strides: ?[*]isize = null,
    suboffsets: ?[*]isize = null,
    internal: ?*anyopaque = null,
};

pub var lib: ?std.DynLib = null;

pub var fn_PyNumber_Add: *const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyNumber_Subtract: *const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyNumber_Multiply: *const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyNumber_TrueDivide: *const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyNumber_FloorDivide: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Remainder: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Power: ?*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_And: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Or: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Xor: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Lshift: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_Rshift: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_MatrixMultiply: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyNumber_InPlaceMatrixMultiply: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;

pub var fn_PyCallable_Check: ?*const fn (*anyopaque) callconv(.c) c_int = null;
pub var fn_PyObject_SetAttrString: ?*const fn (*anyopaque, [*c]const u8, *anyopaque) callconv(.c) c_int = null;
pub var fn_PyObject_SetAttr: ?*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int = null;
pub var fn_PyObject_GetAttr: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_GetOptionalAttr: ?*const fn (*anyopaque, *anyopaque, *?*anyopaque) callconv(.c) c_int = null;
pub var fn_PyObject_SetItem: ?*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int = null;
pub var fn_PySlice_New: ?*const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_DelItem: ?*const fn (*anyopaque, *anyopaque) callconv(.c) c_int = null;

pub var fn_Py_Initialize: *const fn () callconv(.c) void = undefined;
pub var fn_PyRun_SimpleString: *const fn ([*c]const u8) callconv(.c) c_int = undefined;
pub var fn_Py_FinalizeEx: *const fn () callconv(.c) c_int = undefined;
pub var fn_Py_GetVersion: ?*const fn () callconv(.c) [*:0]const u8 = null;
pub var fn_PyUnicode_DecodeFSDefault: *const fn ([*c]const u8) callconv(.c) *anyopaque = undefined;
pub var fn_Py_IncRef: *const fn (*anyopaque) callconv(.c) void = undefined;
pub var fn_Py_DecRef: *const fn (*anyopaque) callconv(.c) void = undefined;
pub var fn_PyImport_Import: *const fn (*anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyObject_CallObject: *const fn (*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyObject_CallNoArgs: ?*const fn (*anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_CallOneArg: ?*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_Vectorcall: ?*const fn (*anyopaque, ?[*]const ?*anyopaque, usize, ?*anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_VectorcallDict: ?*const fn (*anyopaque, ?[*]const ?*anyopaque, usize, ?*anyopaque) callconv(.c) ?*anyopaque = null;

pub var fn_PyEval_SaveThread: *const fn () callconv(.c) ?*anyopaque = undefined;
pub var fn_PyEval_RestoreThread: *const fn (?*anyopaque) callconv(.c) void = undefined;
pub var fn_PyGILState_Ensure: *const fn () callconv(.c) c_int = undefined;
pub var fn_PyGILState_Release: *const fn (c_int) callconv(.c) void = undefined;
pub var fn_PyGILState_Check: ?*const fn () callconv(.c) c_int = null;
pub var _main_thread_state: ?*anyopaque = null;

pub var fn_PyTuple_New: *const fn (isize) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyTuple_SetItem: *const fn (*anyopaque, isize, *anyopaque) callconv(.c) c_int = undefined;
pub var fn_PyErr_Print: *const fn () callconv(.c) void = undefined;
pub var fn_PyErr_Clear: *const fn () callconv(.c) void = undefined;
pub var fn_PyErr_Occurred: ?*const fn () callconv(.c) ?*anyopaque = null;
pub var fn_PyObject_GetAttrString: *const fn (*anyopaque, [*c]const u8) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyObject_Call: *const fn (*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyDict_New: *const fn () callconv(.c) ?*anyopaque = undefined;
pub var fn_PyDict_SetItem: ?*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int = null;
pub var fn_PyDict_SetItemString: *const fn (*anyopaque, [*c]const u8, *anyopaque) callconv(.c) c_int = undefined;
pub var fn_PyUnicode_FromStringAndSize: *const fn ([*c]const u8, isize) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyUnicode_InternFromString: ?*const fn ([*c]const u8) callconv(.c) ?*anyopaque = null;
pub var fn_PyBytes_FromStringAndSize: *const fn ([*c]const u8, isize) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyLong_FromLongLong: *const fn (i64) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyLong_FromUnsignedLongLong: ?*const fn (u64) callconv(.c) ?*anyopaque = null;
pub var fn_PyFloat_FromDouble: *const fn (f64) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyBool_FromLong: *const fn (c_long) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyObject_Length: *const fn (*anyopaque) callconv(.c) isize = undefined;
pub var fn_PySequence_GetItem: *const fn (*anyopaque, isize) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyObject_Str: *const fn (*anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyUnicode_AsUTF8: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8 = undefined;
pub var fn_PyObject_RichCompareBool: *const fn (*anyopaque, *anyopaque, c_int) callconv(.c) c_int = undefined;
pub var fn_PyObject_GetItem: *const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyUnicode_AsUTF8AndSize: *const fn (*anyopaque, ?*isize) callconv(.c) [*c]const u8 = undefined;
pub var fn_PyLong_AsLongLong: *const fn (*anyopaque) callconv(.c) i64 = undefined;
pub var fn_PyLong_AsLongLongAndOverflow: ?*const fn (*anyopaque, *c_int) callconv(.c) i64 = null;
pub var fn_PyFloat_AsDouble: *const fn (*anyopaque) callconv(.c) f64 = undefined;
pub var fn_PyObject_Type: ?*const fn (*anyopaque) callconv(.c) ?*anyopaque = null;
pub var fn_PyBool_Type: *anyopaque = undefined;
pub var fn_PyObject_IsTrue: *const fn (*anyopaque) callconv(.c) c_int = undefined;

pub var py_none: ?*anyopaque = null;
pub var py_true: ?*anyopaque = null;
pub var py_false: ?*anyopaque = null;
pub var py_ellipsis: ?*anyopaque = null;
pub var py_long_type: ?*anyopaque = null;
pub var py_float_type: ?*anyopaque = null;
pub var py_unicode_type: ?*anyopaque = null;
pub var py_module_type: ?*anyopaque = null;
pub var py_cfunction_type: ?*anyopaque = null;
pub var py_method_type: ?*anyopaque = null;
pub var py_coro_type: ?*anyopaque = null;
pub var py_async_gen_type: ?*anyopaque = null;

pub var fn_PyStatus_Exception: ?*const fn (PyStatus) callconv(.c) c_int = null;
pub var fn_PyPreConfig_InitPythonConfig: ?*const fn (*PyPreConfig) callconv(.c) void = null;
pub var fn_PyPreConfig_InitIsolatedConfig: ?*const fn (*PyPreConfig) callconv(.c) void = null;
pub var fn_Py_PreInitialize: ?*const fn (*const PyPreConfig) callconv(.c) PyStatus = null;
pub var fn_PyConfig_InitPythonConfig: ?*const fn (*anyopaque) callconv(.c) void = null;
pub var fn_PyConfig_InitIsolatedConfig: ?*const fn (*anyopaque) callconv(.c) void = null;
pub var fn_PyConfig_Clear: ?*const fn (*anyopaque) callconv(.c) void = null;
pub var fn_PyConfig_SetBytesString: ?*const fn (*anyopaque, *?*anyopaque, [*:0]const u8) callconv(.c) PyStatus = null;
pub var fn_PyConfig_SetString: ?*const fn (*anyopaque, *?*anyopaque, ?*const anyopaque) callconv(.c) PyStatus = null;
pub var fn_Py_InitializeFromConfig: ?*const fn (*const anyopaque) callconv(.c) PyStatus = null;

pub var fn_Py_NewInterpreterFromConfig: ?*const fn (*?*anyopaque, *const PyInterpreterConfig) callconv(.c) PyStatus = null;
pub var fn_Py_EndInterpreter: ?*const fn (*anyopaque) callconv(.c) void = null;
pub var fn_PyThreadState_Get: ?*const fn () callconv(.c) ?*anyopaque = null;
pub var fn_PyThreadState_Swap: ?*const fn (?*anyopaque) callconv(.c) ?*anyopaque = null;

pub var fn_PyObject_CheckBuffer: ?*const fn (*anyopaque) callconv(.c) c_int = null;
pub var fn_PyObject_GetBuffer: ?*const fn (*anyopaque, *Py_buffer, c_int) callconv(.c) c_int = null;
pub var fn_PyBuffer_Release: ?*const fn (*Py_buffer) callconv(.c) void = null;
pub var fn_PyBuffer_IsContiguous: ?*const fn (*const Py_buffer, u8) callconv(.c) c_int = null;
pub var fn_PyBuffer_ToContiguous: ?*const fn (*anyopaque, *const Py_buffer, isize, u8) callconv(.c) c_int = null;

pub var fn_PyList_New: *const fn (isize) callconv(.c) ?*anyopaque = undefined;
pub var fn_PyList_SetItem: *const fn (*anyopaque, isize, *anyopaque) callconv(.c) c_int = undefined;

pub fn loadSymbols() !void {
    if (lib != null) return;
    lib = discovery.openPythonDynLib() orelse return error.PythonRuntimeNotFound;
    const dl = &lib.?;
    fn_PyNumber_Add = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Add") orelse return error.MissingSymbol;
    fn_PyNumber_Subtract = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Subtract") orelse return error.MissingSymbol;
    fn_PyNumber_Multiply = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Multiply") orelse return error.MissingSymbol;
    fn_PyNumber_TrueDivide = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_TrueDivide") orelse return error.MissingSymbol;

    fn_Py_Initialize = dl.lookup(*const fn () callconv(.c) void, "Py_Initialize") orelse return error.MissingSymbol;
    fn_PyRun_SimpleString = dl.lookup(*const fn ([*c]const u8) callconv(.c) c_int, "PyRun_SimpleString") orelse return error.MissingSymbol;
    fn_Py_FinalizeEx = dl.lookup(*const fn () callconv(.c) c_int, "Py_FinalizeEx") orelse return error.MissingSymbol;
    fn_Py_GetVersion = dl.lookup(*const fn () callconv(.c) [*:0]const u8, "Py_GetVersion");
    fn_PyUnicode_DecodeFSDefault = dl.lookup(*const fn ([*c]const u8) callconv(.c) *anyopaque, "PyUnicode_DecodeFSDefault") orelse return error.MissingSymbol;
    fn_Py_IncRef = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "Py_IncRef") orelse return error.MissingSymbol;
    fn_Py_DecRef = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "Py_DecRef") orelse return error.MissingSymbol;
    fn_PyImport_Import = dl.lookup(*const fn (*anyopaque) callconv(.c) ?*anyopaque, "PyImport_Import") orelse return error.MissingSymbol;
    fn_PyErr_Print = dl.lookup(*const fn () callconv(.c) void, "PyErr_Print") orelse return error.MissingSymbol;
    fn_PyErr_Clear = dl.lookup(*const fn () callconv(.c) void, "PyErr_Clear") orelse return error.MissingSymbol;
    fn_PyErr_Occurred = dl.lookup(*const fn () callconv(.c) ?*anyopaque, "PyErr_Occurred");
    fn_PyTuple_New = dl.lookup(*const fn (isize) callconv(.c) ?*anyopaque, "PyTuple_New") orelse return error.MissingSymbol;
    fn_PyTuple_SetItem = dl.lookup(*const fn (*anyopaque, isize, *anyopaque) callconv(.c) c_int, "PyTuple_SetItem") orelse return error.MissingSymbol;

    fn_PyEval_SaveThread = dl.lookup(*const fn () callconv(.c) ?*anyopaque, "PyEval_SaveThread") orelse return error.MissingSymbol;
    fn_PyEval_RestoreThread = dl.lookup(*const fn (?*anyopaque) callconv(.c) void, "PyEval_RestoreThread") orelse return error.MissingSymbol;
    fn_PyGILState_Ensure = dl.lookup(*const fn () callconv(.c) c_int, "PyGILState_Ensure") orelse return error.MissingSymbol;
    fn_PyGILState_Release = dl.lookup(*const fn (c_int) callconv(.c) void, "PyGILState_Release") orelse return error.MissingSymbol;
    fn_PyGILState_Check = dl.lookup(*const fn () callconv(.c) c_int, "PyGILState_Check");

    fn_PyList_New = dl.lookup(*const fn (isize) callconv(.c) ?*anyopaque, "PyList_New") orelse return error.MissingSymbol;
    fn_PyList_SetItem = dl.lookup(*const fn (*anyopaque, isize, *anyopaque) callconv(.c) c_int, "PyList_SetItem") orelse return error.MissingSymbol;
    fn_PyObject_CallObject = dl.lookup(*const fn (*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque, "PyObject_CallObject") orelse return error.MissingSymbol;
    fn_PyObject_CallNoArgs = dl.lookup(*const fn (*anyopaque) callconv(.c) ?*anyopaque, "PyObject_CallNoArgs");
    fn_PyObject_CallOneArg = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyObject_CallOneArg");
    fn_PyObject_Vectorcall = dl.lookup(*const fn (*anyopaque, ?[*]const ?*anyopaque, usize, ?*anyopaque) callconv(.c) ?*anyopaque, "PyObject_Vectorcall");
    fn_PyObject_VectorcallDict = dl.lookup(*const fn (*anyopaque, ?[*]const ?*anyopaque, usize, ?*anyopaque) callconv(.c) ?*anyopaque, "PyObject_VectorcallDict");
    fn_PyObject_GetAttrString = dl.lookup(*const fn (*anyopaque, [*c]const u8) callconv(.c) ?*anyopaque, "PyObject_GetAttrString") orelse return error.MissingSymbol;
    fn_PyObject_GetAttr = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyObject_GetAttr");
    fn_PyObject_GetOptionalAttr = dl.lookup(*const fn (*anyopaque, *anyopaque, *?*anyopaque) callconv(.c) c_int, "PyObject_GetOptionalAttr");
    fn_PyObject_SetAttr = dl.lookup(*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int, "PyObject_SetAttr");
    fn_PyObject_Call = dl.lookup(*const fn (*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque, "PyObject_Call") orelse return error.MissingSymbol;
    fn_PyDict_New = dl.lookup(*const fn () callconv(.c) ?*anyopaque, "PyDict_New") orelse return error.MissingSymbol;
    fn_PyDict_SetItem = dl.lookup(*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int, "PyDict_SetItem");
    fn_PyDict_SetItemString = dl.lookup(*const fn (*anyopaque, [*c]const u8, *anyopaque) callconv(.c) c_int, "PyDict_SetItemString") orelse return error.MissingSymbol;
    fn_PyUnicode_FromStringAndSize = dl.lookup(*const fn ([*c]const u8, isize) callconv(.c) ?*anyopaque, "PyUnicode_FromStringAndSize") orelse return error.MissingSymbol;
    fn_PyUnicode_InternFromString = dl.lookup(*const fn ([*c]const u8) callconv(.c) ?*anyopaque, "PyUnicode_InternFromString");
    fn_PyBytes_FromStringAndSize = dl.lookup(*const fn ([*c]const u8, isize) callconv(.c) ?*anyopaque, "PyBytes_FromStringAndSize") orelse return error.MissingSymbol;
    fn_PyLong_FromLongLong = dl.lookup(*const fn (i64) callconv(.c) ?*anyopaque, "PyLong_FromLongLong") orelse return error.MissingSymbol;
    fn_PyLong_FromUnsignedLongLong = dl.lookup(*const fn (u64) callconv(.c) ?*anyopaque, "PyLong_FromUnsignedLongLong");
    fn_PyFloat_FromDouble = dl.lookup(*const fn (f64) callconv(.c) ?*anyopaque, "PyFloat_FromDouble") orelse return error.MissingSymbol;
    fn_PyBool_FromLong = dl.lookup(*const fn (c_long) callconv(.c) ?*anyopaque, "PyBool_FromLong") orelse return error.MissingSymbol;
    fn_PyObject_Length = dl.lookup(*const fn (*anyopaque) callconv(.c) isize, "PyObject_Length") orelse return error.MissingSymbol;
    fn_PySequence_GetItem = dl.lookup(*const fn (*anyopaque, isize) callconv(.c) ?*anyopaque, "PySequence_GetItem") orelse return error.MissingSymbol;
    fn_PyObject_Str = dl.lookup(*const fn (*anyopaque) callconv(.c) ?*anyopaque, "PyObject_Str") orelse return error.MissingSymbol;
    fn_PyUnicode_AsUTF8 = dl.lookup(*const fn (*anyopaque) callconv(.c) ?[*:0]const u8, "PyUnicode_AsUTF8") orelse return error.MissingSymbol;
    fn_PyObject_RichCompareBool = dl.lookup(*const fn (*anyopaque, *anyopaque, c_int) callconv(.c) c_int, "PyObject_RichCompareBool") orelse return error.MissingSymbol;
    fn_PyObject_GetItem = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyObject_GetItem") orelse return error.MissingSymbol;
    fn_PyUnicode_AsUTF8AndSize = dl.lookup(*const fn (*anyopaque, ?*isize) callconv(.c) [*c]const u8, "PyUnicode_AsUTF8AndSize") orelse return error.MissingSymbol;
    fn_PyLong_AsLongLong = dl.lookup(*const fn (*anyopaque) callconv(.c) i64, "PyLong_AsLongLong") orelse return error.MissingSymbol;
    fn_PyLong_AsLongLongAndOverflow = dl.lookup(*const fn (*anyopaque, *c_int) callconv(.c) i64, "PyLong_AsLongLongAndOverflow");
    fn_PyFloat_AsDouble = dl.lookup(*const fn (*anyopaque) callconv(.c) f64, "PyFloat_AsDouble") orelse return error.MissingSymbol;
    fn_PyObject_Type = dl.lookup(*const fn (*anyopaque) callconv(.c) ?*anyopaque, "PyObject_Type");
    fn_PyBool_Type = dl.lookup(*anyopaque, "PyBool_Type") orelse return error.MissingSymbol;
    fn_PyObject_IsTrue = dl.lookup(*const fn (*anyopaque) callconv(.c) c_int, "PyObject_IsTrue") orelse return error.MissingSymbol;

    py_none = dl.lookup(*anyopaque, "_Py_NoneStruct");
    py_true = dl.lookup(*anyopaque, "_Py_TrueStruct");
    py_false = dl.lookup(*anyopaque, "_Py_FalseStruct");
    py_ellipsis = dl.lookup(*anyopaque, "_Py_EllipsisObject");
    py_long_type = dl.lookup(*anyopaque, "PyLong_Type");
    py_float_type = dl.lookup(*anyopaque, "PyFloat_Type");
    py_unicode_type = dl.lookup(*anyopaque, "PyUnicode_Type");
    py_module_type = dl.lookup(*anyopaque, "PyModule_Type");
    py_cfunction_type = dl.lookup(*anyopaque, "PyCFunction_Type");
    py_method_type = dl.lookup(*anyopaque, "PyMethod_Type");
    py_coro_type = dl.lookup(*anyopaque, "PyCoro_Type");
    py_async_gen_type = dl.lookup(*anyopaque, "PyAsyncGen_Type");

    fn_PyNumber_FloorDivide = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_FloorDivide");
    fn_PyNumber_Remainder = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Remainder");
    fn_PyNumber_Power = dl.lookup(*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Power");
    fn_PyNumber_And = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_And");
    fn_PyNumber_Or = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Or");
    fn_PyNumber_Xor = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Xor");
    fn_PyNumber_Lshift = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Lshift");
    fn_PyNumber_Rshift = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_Rshift");
    fn_PyNumber_MatrixMultiply = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_MatrixMultiply");
    fn_PyNumber_InPlaceMatrixMultiply = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) ?*anyopaque, "PyNumber_InPlaceMatrixMultiply");
    fn_PyCallable_Check = dl.lookup(*const fn (*anyopaque) callconv(.c) c_int, "PyCallable_Check");
    fn_PyObject_SetAttrString = dl.lookup(*const fn (*anyopaque, [*c]const u8, *anyopaque) callconv(.c) c_int, "PyObject_SetAttrString");
    fn_PyObject_SetItem = dl.lookup(*const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) c_int, "PyObject_SetItem");
    fn_PySlice_New = dl.lookup(*const fn (?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque, "PySlice_New");
    fn_PyObject_DelItem = dl.lookup(*const fn (*anyopaque, *anyopaque) callconv(.c) c_int, "PyObject_DelItem");

    fn_PyStatus_Exception = dl.lookup(*const fn (PyStatus) callconv(.c) c_int, "PyStatus_Exception");
    fn_PyPreConfig_InitPythonConfig = dl.lookup(*const fn (*PyPreConfig) callconv(.c) void, "PyPreConfig_InitPythonConfig");
    fn_PyPreConfig_InitIsolatedConfig = dl.lookup(*const fn (*PyPreConfig) callconv(.c) void, "PyPreConfig_InitIsolatedConfig");
    fn_Py_PreInitialize = dl.lookup(*const fn (*const PyPreConfig) callconv(.c) PyStatus, "Py_PreInitialize");
    fn_PyConfig_InitPythonConfig = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "PyConfig_InitPythonConfig");
    fn_PyConfig_InitIsolatedConfig = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "PyConfig_InitIsolatedConfig");
    fn_PyConfig_Clear = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "PyConfig_Clear");
    fn_PyConfig_SetBytesString = dl.lookup(*const fn (*anyopaque, *?*anyopaque, [*:0]const u8) callconv(.c) PyStatus, "PyConfig_SetBytesString");
    fn_PyConfig_SetString = dl.lookup(*const fn (*anyopaque, *?*anyopaque, ?*const anyopaque) callconv(.c) PyStatus, "PyConfig_SetString");
    fn_Py_InitializeFromConfig = dl.lookup(*const fn (*const anyopaque) callconv(.c) PyStatus, "Py_InitializeFromConfig");

    fn_Py_NewInterpreterFromConfig = dl.lookup(*const fn (*?*anyopaque, *const PyInterpreterConfig) callconv(.c) PyStatus, "Py_NewInterpreterFromConfig");
    fn_Py_EndInterpreter = dl.lookup(*const fn (*anyopaque) callconv(.c) void, "Py_EndInterpreter");
    fn_PyThreadState_Get = dl.lookup(*const fn () callconv(.c) ?*anyopaque, "PyThreadState_Get");
    fn_PyThreadState_Swap = dl.lookup(*const fn (?*anyopaque) callconv(.c) ?*anyopaque, "PyThreadState_Swap");

    fn_PyObject_CheckBuffer = dl.lookup(*const fn (*anyopaque) callconv(.c) c_int, "PyObject_CheckBuffer");
    fn_PyObject_GetBuffer = dl.lookup(*const fn (*anyopaque, *Py_buffer, c_int) callconv(.c) c_int, "PyObject_GetBuffer");
    fn_PyBuffer_Release = dl.lookup(*const fn (*Py_buffer) callconv(.c) void, "PyBuffer_Release");
    fn_PyBuffer_IsContiguous = dl.lookup(*const fn (*const Py_buffer, u8) callconv(.c) c_int, "PyBuffer_IsContiguous");
    fn_PyBuffer_ToContiguous = dl.lookup(*const fn (*anyopaque, *const Py_buffer, isize, u8) callconv(.c) c_int, "PyBuffer_ToContiguous");
}
