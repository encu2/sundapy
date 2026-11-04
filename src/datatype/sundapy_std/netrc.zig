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
        var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
        var current_machine: ?[]const u8 = null;
        var current_entry = AuthEntry{};
        var in_default = false;

        while (it.next()) |token| {
            if (std.mem.startsWith(u8, token, "#")) {
                // skip comment line if it occurs
                continue;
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
                current_machine = it.next();
            } else if (std.mem.eql(u8, token, "default")) {
                if (current_machine) |m| {
                    self.hosts.put(m, current_entry) catch {};
                    current_entry = AuthEntry{};
                    current_machine = null;
                }
                in_default = true;
            } else if (std.mem.eql(u8, token, "login")) {
                if (it.next()) |val| {
                    current_entry.login = self.alloc.dupe(u8, val) catch val;
                }
            } else if (std.mem.eql(u8, token, "account")) {
                if (it.next()) |val| {
                    current_entry.account = self.alloc.dupe(u8, val) catch val;
                }
            } else if (std.mem.eql(u8, token, "password")) {
                if (it.next()) |val| {
                    current_entry.password = self.alloc.dupe(u8, val) catch val;
                }
            } else if (std.mem.eql(u8, token, "macdef")) {
                _ = it.next(); // name of macro
                // Skip macro lines until empty line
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

var last_netrc: ?*NetrcParser = null;

fn dyn_authenticators(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0) {
        var parser: *NetrcParser = undefined;
        var host_arg: Dynamic = undefined;

        if (args[0].value == .dict_type) {
            if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |ptr_dyn| {
                if (ptr_dyn.value == .py_obj_type and ptr_dyn.value.py_obj_type != null) {
                    parser = @ptrCast(@alignCast(ptr_dyn.value.py_obj_type));
                    host_arg = if (args.len > 1) args[1] else Dynamic.initStr("");
                } else if (last_netrc) |ln| {
                    parser = ln;
                    host_arg = args[0];
                } else return Dynamic.initNone();
            } else if (last_netrc) |ln| {
                parser = ln;
                host_arg = args[0];
            } else return Dynamic.initNone();
        } else if (last_netrc) |ln| {
            parser = ln;
            host_arg = args[0];
        } else {
            return Dynamic.initNone();
        }

        const host = toSlice(host_arg);
        if (parser.authenticators(host)) |entry| {
            return entry.toTuple(alloc);
        }
    }
    return Dynamic.initNone();
}

pub fn makeNetrc(alloc: std.mem.Allocator, file_path: ?[]const u8) Dynamic {
    const ptr = alloc.create(NetrcParser) catch return Dynamic.initNone();
    ptr.* = NetrcParser.init(alloc);
    last_netrc = ptr;

    var content: []const u8 = "";
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();

    if (file_path) |p| {
        content = dir.readFileAlloc(io, p, alloc, @enumFromInt(4 * 1024 * 1024)) catch "";
    } else {
        if (std.c.getenv("HOME")) |home_raw| {
            const home = std.mem.span(home_raw);
            if (home.len > 0) {
                const default_path = std.fmt.allocPrint(alloc, "{s}/.netrc", .{home}) catch "";
                if (default_path.len > 0) {
                    content = dir.readFileAlloc(io, default_path, alloc, @enumFromInt(4 * 1024 * 1024)) catch "";
                }
            }
        }
    }

    if (content.len > 0) {
        ptr.parse(content);
    }

    var d = Dynamic.initDict(alloc);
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
