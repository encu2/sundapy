const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn hasCtrlOrNul(s: []const u8) bool {
    for (s) |c| {
        if (c == '\r' or c == '\n' or c == 0) return true;
    }
    return false;
}

fn validHeaderName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (c <= 0x20 or c >= 0x7f or c == ':') return false;
    }
    return true;
}

pub fn Headers(headers_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    var list = Dynamic.initList(.empty);
    if (headers_arg.value == .list_type) {
        for (headers_arg.value.list_type.items.items) |item| {
            if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                if (!validHeaderName(toSlice(item.value.tuple_type.items[0])) or hasCtrlOrNul(toSlice(item.value.tuple_type.items[1]))) {
                    return error.ValueError;
                }
            }
        }
        list = headers_arg;
    }
    _ = d.setSubscript(Dynamic.initStr("_headers"), list);

    _ = d.setSubscript(Dynamic.initStr("add_header"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(al: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 3) return error.TypeError;
            const self_dict = args[0];
            const name = args[1];
            const val = args[2];
            if (!validHeaderName(toSlice(name)) or hasCtrlOrNul(toSlice(val))) return error.ValueError;
            var hl = self_dict.getSubscript(Dynamic.initStr("_headers"));
            if (hl.value == .list_type) {
                const pair = [_]Dynamic{ name, val };
                try hl.value.list_type.items.append(al, Dynamic.initTuple(al, &pair));
            }
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("get"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len < 2) return Dynamic.initNone();
            const self_dict = args[0];
            const name = toSlice(args[1]);
            const def_val = if (args.len > 2) args[2] else Dynamic.initNone();
            const hl = self_dict.getSubscript(Dynamic.initStr("_headers"));
            if (hl.value == .list_type) {
                for (hl.value.list_type.items.items) |item| {
                    if (item.value == .tuple_type and item.value.tuple_type.items.len >= 2) {
                        if (std.ascii.eqlIgnoreCase(toSlice(item.value.tuple_type.items[0]), name)) {
                            return item.value.tuple_type.items[1];
                        }
                    }
                }
            }
            return def_val;
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("items"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0) return args[0].getSubscript(Dynamic.initStr("_headers"));
            return Dynamic.initList(.empty);
        }
    }.f } });

    return d;
}

pub fn setup_testing_defaults(environ_arg: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var env = environ_arg;
    if (env.value != .dict_type) return env;

    _ = env.setSubscript(Dynamic.initStr("HTTP_HOST"), Dynamic.initStr("127.0.0.1"));
    _ = env.setSubscript(Dynamic.initStr("SERVER_NAME"), Dynamic.initStr("127.0.0.1"));
    _ = env.setSubscript(Dynamic.initStr("SERVER_PORT"), Dynamic.initStr("80"));
    _ = env.setSubscript(Dynamic.initStr("REMOTE_ADDR"), Dynamic.initStr("127.0.0.1"));
    _ = env.setSubscript(Dynamic.initStr("SCRIPT_NAME"), Dynamic.initStr(""));
    _ = env.setSubscript(Dynamic.initStr("PATH_INFO"), Dynamic.initStr("/"));
    _ = env.setSubscript(Dynamic.initStr("REQUEST_METHOD"), Dynamic.initStr("GET"));
    _ = env.setSubscript(Dynamic.initStr("SERVER_PROTOCOL"), Dynamic.initStr("HTTP/1.0"));

    const ver_pair = [_]Dynamic{ Dynamic.initInt(1), Dynamic.initInt(0) };
    _ = env.setSubscript(Dynamic.initStr("wsgi.version"), Dynamic.initTuple(alloc, &ver_pair));
    _ = env.setSubscript(Dynamic.initStr("wsgi.url_scheme"), Dynamic.initStr("http"));
    _ = env.setSubscript(Dynamic.initStr("wsgi.multithread"), Dynamic.initBool(false));
    _ = env.setSubscript(Dynamic.initStr("wsgi.multiprocess"), Dynamic.initBool(false));
    _ = env.setSubscript(Dynamic.initStr("wsgi.run_once"), Dynamic.initBool(false));

    var in_dict = Dynamic.initDict(alloc);
    _ = in_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = in_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = env.setSubscript(Dynamic.initStr("wsgi.input"), in_dict);

    var err_dict = Dynamic.initDict(alloc);
    _ = err_dict.setSubscript(Dynamic.initStr("buf"), Dynamic.initStr(""));
    _ = err_dict.setSubscript(Dynamic.initStr("pos"), Dynamic.initInt(0));
    _ = env.setSubscript(Dynamic.initStr("wsgi.errors"), err_dict);
    return env;
}

fn validator_fn(app: Dynamic) anyerror!Dynamic {
    return app;
}

pub fn make_server(host: Dynamic, port: Dynamic, app: Dynamic) anyerror!Dynamic {
    const alloc = std.heap.c_allocator;
    var d = Dynamic.initDict(alloc);
    _ = d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = d.setSubscript(Dynamic.initStr("host"), host);
    _ = d.setSubscript(Dynamic.initStr("port"), port);
    _ = d.setSubscript(Dynamic.initStr("application"), app);
    _ = d.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(true));

    _ = d.setSubscript(Dynamic.initStr("serve_forever"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Dynamic.initNone();
        }
    }.f } });

    _ = d.setSubscript(Dynamic.initStr("shutdown"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            if (args.len > 0 and args[0].value == .dict_type) {
                var self_dict = args[0];
                _ = self_dict.setSubscript(Dynamic.initStr("_running"), Dynamic.initBool(false));
            }
            return Dynamic.initNone();
        }
    }.f } });
    return d;
}

pub const headers = struct {
    pub fn Headers(arg: Dynamic) anyerror!Dynamic {
        return @import("wsgiref.zig").Headers(arg);
    }
    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "Headers")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("wsgiref.zig").Headers(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
        return Dynamic.initNone();
    }
};

pub const util = struct {
    pub fn setup_testing_defaults(env: Dynamic) anyerror!Dynamic {
        return @import("wsgiref.zig").setup_testing_defaults(env);
    }
    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "setup_testing_defaults")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("wsgiref.zig").setup_testing_defaults(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
        return Dynamic.initNone();
    }
};

pub const simple_server = struct {
    pub fn make_server(host: Dynamic, port: Dynamic, app: Dynamic) anyerror!Dynamic {
        return @import("wsgiref.zig").make_server(host, port, app);
    }
    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "make_server")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return @import("wsgiref.zig").make_server(if (a.len > 0) a[0] else Dynamic.initStr("127.0.0.1"), if (a.len > 1) a[1] else Dynamic.initInt(8000), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
        return Dynamic.initNone();
    }
};

pub const validator = struct {
    pub fn validator(app: Dynamic) anyerror!Dynamic {
        return validator_fn(app);
    }
    pub fn builtin_getattr(attr: []const u8) Dynamic {
        if (std.mem.eql(u8, attr, "validator")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return validator_fn(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
        return Dynamic.initNone();
    }
};

const sync = @import("datatype/dynamic/sync.zig");
var cache_lock: sync.Mutex = .{};
var simple_server_dict: ?Dynamic = null;
var headers_mod_dict: ?Dynamic = null;
var util_mod_dict: ?Dynamic = null;
var validator_mod_dict: ?Dynamic = null;

pub fn get_simple_server_module() Dynamic {
    cache_lock.lock();
    defer cache_lock.unlock();
    if (simple_server_dict) |d| return d;
    var d = Dynamic.initDict(std.heap.c_allocator);
    _ = d.setSubscript(Dynamic.initStr("make_server"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return make_server(if (a.len > 0) a[0] else Dynamic.initStr("127.0.0.1"), if (a.len > 1) a[1] else Dynamic.initInt(8000), if (a.len > 2) a[2] else Dynamic.initNone());
        }
    }.f } });
    simple_server_dict = d;
    return d;
}

pub fn get_headers_module() Dynamic {
    cache_lock.lock();
    defer cache_lock.unlock();
    if (headers_mod_dict) |d| return d;
    var d = Dynamic.initDict(std.heap.c_allocator);
    _ = d.setSubscript(Dynamic.initStr("Headers"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return Headers(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } });
    headers_mod_dict = d;
    return d;
}

pub fn get_util_module() Dynamic {
    cache_lock.lock();
    defer cache_lock.unlock();
    if (util_mod_dict) |d| return d;
    var d = Dynamic.initDict(std.heap.c_allocator);
    _ = d.setSubscript(Dynamic.initStr("setup_testing_defaults"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return setup_testing_defaults(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } });
    util_mod_dict = d;
    return d;
}

pub fn get_validator_module() Dynamic {
    cache_lock.lock();
    defer cache_lock.unlock();
    if (validator_mod_dict) |d| return d;
    var d = Dynamic.initDict(std.heap.c_allocator);
    _ = d.setSubscript(Dynamic.initStr("validator"), Dynamic{ .value = .{ .func_type_slice = struct {
        fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
            return validator_fn(if (a.len > 0) a[0] else Dynamic.initNone());
        }
    }.f } });
    validator_mod_dict = d;
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "make_server")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return make_server(if (a.len > 0) a[0] else Dynamic.initStr("127.0.0.1"), if (a.len > 1) a[1] else Dynamic.initInt(8000), if (a.len > 2) a[2] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "Headers")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Headers(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "setup_testing_defaults")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return setup_testing_defaults(if (a.len > 0) a[0] else Dynamic.initNone()); } }.f } };
    if (std.mem.eql(u8, attr, "validator")) return get_validator_module();
    if (std.mem.eql(u8, attr, "simple_server")) return get_simple_server_module();
    if (std.mem.eql(u8, attr, "headers")) return get_headers_module();
    if (std.mem.eql(u8, attr, "util")) return get_util_module();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
