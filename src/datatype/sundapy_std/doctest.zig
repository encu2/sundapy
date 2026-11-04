const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const DONT_ACCEPT_TRUE_FOR_1: i64 = 1 << 0;
pub const DONT_ACCEPT_BLANKLINE: i64 = 1 << 1;
pub const NORMALIZE_WHITESPACE: i64 = 1 << 2;
pub const ELLIPSIS: i64 = 1 << 3;
pub const SKIP: i64 = 1 << 4;
pub const IGNORE_EXCEPTION_DETAIL: i64 = 1 << 5;
pub const REPORT_UDIFF: i64 = 1 << 6;
pub const REPORT_CDIFF: i64 = 1 << 7;
pub const REPORT_NDIFF: i64 = 1 << 8;
pub const REPORT_ONLY_FIRST_FAILURE: i64 = 1 << 9;

pub fn makeTestResults(alloc: std.mem.Allocator, failed: i64, attempted: i64) Dynamic {
    const items = alloc.alloc(Dynamic, 2) catch return Dynamic.initNone();
    items[0] = Dynamic.initInt(failed);
    items[1] = Dynamic.initInt(attempted);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
}

pub fn testmod(_: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    return makeTestResults(alloc, 0, 0);
}

pub fn run_docstring_examples(f: anytype, globs: anytype) void {
    _ = f; _ = globs;
}

pub fn Example(source: anytype, want: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("source"), Dynamic.fromAny(source)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("want"), Dynamic.fromAny(want)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("exc_msg"), Dynamic.initNone()) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("lineno"), Dynamic.initInt(0)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("indent"), Dynamic.initInt(0)) catch {};
    return d;
}

pub fn DocTest(examples: anytype, globs: anytype, name: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("examples"), Dynamic.fromAny(examples)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("globs"), Dynamic.fromAny(globs)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("name"), Dynamic.fromAny(name)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("filename"), Dynamic.initNone()) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("lineno"), Dynamic.initNone()) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("docstring"), Dynamic.initNone()) catch {};
    return d;
}

fn dyn_runner_run(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return makeTestResults(alloc, 0, 0);
}

fn dyn_runner_summarize(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return makeTestResults(alloc, 0, 0);
}

pub fn DocTestRunner() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("run"), Dynamic{ .value = .{ .func_type_slice = dyn_runner_run } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("summarize"), Dynamic{ .value = .{ .func_type_slice = dyn_runner_summarize } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("failures"), Dynamic.initInt(0)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("tries"), Dynamic.initInt(0)) catch {};
    return d;
}

fn dyn_finder_find(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const list = std.ArrayList(Dynamic).empty;
    _ = alloc;
    return Dynamic{ .value = .{ .list_type = .{ .items = list } } };
}

pub fn DocTestFinder() Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("find"), Dynamic{ .value = .{ .func_type_slice = dyn_finder_find } }) catch {};
    return d;
}

fn dyn_testmod(alloc: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return makeTestResults(alloc, 0, 0);
}

fn dyn_run_docstring_examples(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len > 1) run_docstring_examples(a[0], a[1]);
    return Dynamic.initNone();
}

fn dyn_Example(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const src = if (a.len > 0) a[0] else Dynamic.initStr("");
    const w = if (a.len > 1) a[1] else Dynamic.initStr("");
    return Example(src, w);
}

fn dyn_DocTest(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    const ex = if (a.len > 0) a[0] else Dynamic.initList(.empty);
    const gl = if (a.len > 1) a[1] else Dynamic.initDict(std.heap.c_allocator);
    const nm = if (a.len > 2) a[2] else Dynamic.initStr("<doctest>");
    return DocTest(ex, gl, nm);
}

fn dyn_DocTestRunner_ctor(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return DocTestRunner();
}

fn dyn_DocTestFinder_ctor(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    return DocTestFinder();
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "testmod")) return Dynamic{ .value = .{ .func_type_slice = dyn_testmod } };
    if (std.mem.eql(u8, attr, "run_docstring_examples")) return Dynamic{ .value = .{ .func_type_slice = dyn_run_docstring_examples } };
    if (std.mem.eql(u8, attr, "DocTestRunner")) return Dynamic{ .value = .{ .func_type_slice = dyn_DocTestRunner_ctor } };
    if (std.mem.eql(u8, attr, "DocTestFinder")) return Dynamic{ .value = .{ .func_type_slice = dyn_DocTestFinder_ctor } };
    if (std.mem.eql(u8, attr, "DocTest")) return Dynamic{ .value = .{ .func_type_slice = dyn_DocTest } };
    if (std.mem.eql(u8, attr, "Example")) return Dynamic{ .value = .{ .func_type_slice = dyn_Example } };
    if (std.mem.eql(u8, attr, "DONT_ACCEPT_TRUE_FOR_1")) return Dynamic.initInt(DONT_ACCEPT_TRUE_FOR_1);
    if (std.mem.eql(u8, attr, "DONT_ACCEPT_BLANKLINE")) return Dynamic.initInt(DONT_ACCEPT_BLANKLINE);
    if (std.mem.eql(u8, attr, "NORMALIZE_WHITESPACE")) return Dynamic.initInt(NORMALIZE_WHITESPACE);
    if (std.mem.eql(u8, attr, "ELLIPSIS")) return Dynamic.initInt(ELLIPSIS);
    if (std.mem.eql(u8, attr, "SKIP")) return Dynamic.initInt(SKIP);
    if (std.mem.eql(u8, attr, "IGNORE_EXCEPTION_DETAIL")) return Dynamic.initInt(IGNORE_EXCEPTION_DETAIL);
    if (std.mem.eql(u8, attr, "REPORT_UDIFF")) return Dynamic.initInt(REPORT_UDIFF);
    if (std.mem.eql(u8, attr, "REPORT_CDIFF")) return Dynamic.initInt(REPORT_CDIFF);
    if (std.mem.eql(u8, attr, "REPORT_NDIFF")) return Dynamic.initInt(REPORT_NDIFF);
    if (std.mem.eql(u8, attr, "REPORT_ONLY_FIRST_FAILURE")) return Dynamic.initInt(REPORT_ONLY_FIRST_FAILURE);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
