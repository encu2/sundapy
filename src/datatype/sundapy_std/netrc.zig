const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const NetrcParseError = error.NetrcParseError;

pub const AuthEntry = struct {
    login: []const u8 = "",
    account: []const u8 = "",
    password: []const u8 = "",

    pub fn toTuple(self: AuthEntry, alloc: std.mem.Allocator) Dynamic {
        const items = alloc.alloc(Dynamic, 3) catch return Dynamic.initNone();
        items[0] = Dynamic.initStr(self.login);
        items[1] = if (self.account.len > 0) Dynamic.initStr(self.account) else Dynamic.initNone();
        items[2] = Dynamic.initStr(self.password);
        return Dynamic{ .value = .{ .tuple_type = .{ .items = items, .allocator = alloc } } };
    }
};

pub const NetrcParser = struct {
    hosts: std.StringHashMap(AuthEntry),
    macros: std.StringHashMap(std.ArrayList([]const u8)),
    default_auth: ?AuthEntry = null,
    alloc: std.mem.Allocator,

    pub fn init(alloc: std.mem.Allocator) NetrcParser {
        return .{
            .hosts = std.StringHashMap(AuthEntry).init(alloc),
            .macros = std.StringHashMap(std.ArrayList([]const u8)).init(alloc),
            .alloc = alloc,
        };
    }

    pub fn parse(self: *NetrcParser, text: []const u8) void {
        var current_machine: ?[]const u8 = null;
        var current_entry = AuthEntry{};
        var in_default = false;
        var in_macdef = false;
        var expect_val: enum { none, machine, login, account, password, macdef_name } = .none;

        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw_line| {
            const line_cr = if (raw_line.len > 0 and raw_line[raw_line.len - 1] == '\r') raw_line[0 .. raw_line.len - 1] else raw_line;
            if (in_macdef) {
                if (std.mem.trim(u8, line_cr, " \t").len == 0) in_macdef = false;
                continue;
            }
            const comment_stripped = if (std.mem.indexOfScalar(u8, line_cr, '#')) |cpos| line_cr[0..cpos] else line_cr;
            var it = std.mem.tokenizeAny(u8, comment_stripped, " \t");
            while (it.next()) |token| {
                switch (expect_val) {
                    .machine => {
                        expect_val = .none;
                        current_machine = self.alloc.dupe(u8, token) catch null;
                        continue;
                    },
                    .login => {
                        expect_val = .none;
                        current_entry.login = self.alloc.dupe(u8, token) catch token;
                        continue;
                    },
                    .account => {
                        expect_val = .none;
                        current_entry.account = self.alloc.dupe(u8, token) catch token;
                        continue;
                    },
                    .password => {
                        expect_val = .none;
                        current_entry.password = self.alloc.dupe(u8, token) catch token;
                        continue;
                    },
                    .macdef_name => {
                        expect_val = .none;
                        in_macdef = true;
                        break;
                    },
                    .none => {},
                }
                if (std.mem.eql(u8, token, "machine")) {
                    if (current_machine) |m| {
                        self.hosts.put(m, current_entry) catch {};
                        current_entry = AuthEntry{};
                    } else if (in_default) {
                        self.default_auth = current_entry;
                        current_entry = AuthEntry{};
                        in_default = false;
                    }
                    expect_val = .machine;
                } else if (std.mem.eql(u8, token, "default")) {
                    if (current_machine) |m| {
                        self.hosts.put(m, current_entry) catch {};
                        current_entry = AuthEntry{};
                        current_machine = null;
                    } else if (in_default) {
                        self.default_auth = current_entry;
                        current_entry = AuthEntry{};
                    }
                    in_default = true;
                } else if (std.mem.eql(u8, token, "login")) {
                    expect_val = .login;
                } else if (std.mem.eql(u8, token, "account")) {
                    expect_val = .account;
                } else if (std.mem.eql(u8, token, "password")) {
                    expect_val = .password;
                } else if (std.mem.eql(u8, token, "macdef")) {
                    expect_val = .macdef_name;
                }
            }
        }
        if (current_machine) |m| {
            self.hosts.put(m, current_entry) catch {};
        } else if (in_default) {
            self.default_auth = current_entry;
        }
    }

    pub fn authenticators(self: *NetrcParser, host: []const u8) ?AuthEntry {
        if (self.hosts.get(host)) |entry| {
            return entry;
        }
        return self.default_auth;
    }
};

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

fn dyn_authenticators(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return error.TypeError;
    const ptr_dyn = (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) orelse return Dynamic.initNone();
    if (ptr_dyn.value != .py_obj_type or ptr_dyn.value.py_obj_type == null) return Dynamic.initNone();
    const parser: *NetrcParser = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type.?));
    const host = toSlice(args[1]);
    if (parser.authenticators(host)) |entry| {
        return entry.toTuple(alloc);
    }
    return Dynamic.initNone();
}

pub fn makeNetrc(alloc: std.mem.Allocator, file_path: ?[]const u8) Dynamic {
    const ptr = alloc.create(NetrcParser) catch return Dynamic.initNone();
    ptr.* = NetrcParser.init(alloc);

    var content_opt: ?[]u8 = null;
    defer if (content_opt) |c| alloc.free(c);
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();

    if (file_path) |p| {
        if (p.len > 0 and std.mem.indexOfScalar(u8, p, 0) == null) {
            content_opt = dir.readFileAlloc(io, p, alloc, @enumFromInt(4 * 1024 * 1024)) catch null;
        }
    } else {
        if (std.c.getenv("HOME")) |home_raw| {
            const home = std.mem.span(home_raw);
            if (home.len > 0) {
                const default_path = std.fmt.allocPrint(alloc, "{s}/.netrc", .{home}) catch "";
                defer if (default_path.len > 0) alloc.free(default_path);
                if (default_path.len > 0) {
                    content_opt = dir.readFileAlloc(io, default_path, alloc, @enumFromInt(4 * 1024 * 1024)) catch null;
                }
            }
        }
    }

    if (content_opt) |c| {
        if (c.len > 0) ptr.parse(c);
    }

    var d = Dynamic.initDict(alloc);
    _ = d.setDynamicItem(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true)) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("authenticators"), Dynamic{ .value = .{ .func_type_slice = dyn_authenticators } }) catch {};
    _ = d.setDynamicItem(Dynamic.initStr("_ptr"), Dynamic.initObject(ptr)) catch {};
    return d;
}

pub fn netrc(file_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const d = Dynamic.fromAny(file_arg);
    const p: ?[]const u8 = switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => null,
    };
    return makeNetrc(alloc, p);
}

fn dyn_netrc_ctor(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const p: ?[]const u8 = if (args.len > 0 and args[0].value != .none_type) toSlice(args[0]) else null;
    return makeNetrc(alloc, p);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "netrc")) return Dynamic{ .value = .{ .func_type_slice = dyn_netrc_ctor } };
    if (std.mem.eql(u8, attr, "NetrcParseError")) return Dynamic.initStr("NetrcParseError");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
