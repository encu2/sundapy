const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Cmd = struct {
    alloc: std.mem.Allocator,
    prompt: []const u8 = "(Cmd) ",
    identchars: []const u8 = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_",
    lastcmd: []const u8 = "",
    intro: ?[]const u8 = null,
    dict_ref: ?Dynamic = null,

    pub fn init(alloc: std.mem.Allocator) Cmd {
        return .{
            .alloc = alloc,
            .prompt = "(Cmd) ",
            .identchars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_",
            .lastcmd = "",
            .intro = null,
            .dict_ref = null,
        };
    }

    pub fn precmd(self: *Cmd, line: []const u8) []const u8 {
        _ = self;
        return line;
    }

    pub fn postcmd(self: *Cmd, stop: bool, line: []const u8) bool {
        _ = self; _ = line;
        return stop;
    }

    pub fn default(self: *Cmd, line: []const u8) bool {
        _ = self;
        std.debug.print("*** Unknown syntax: {s}\n", .{line});
        return false;
    }

    pub fn emptyline(self: *Cmd) bool {
        if (self.lastcmd.len > 0) {
            return self.onecmd(self.lastcmd);
        }
        return false;
    }

    pub fn onecmd(self: *Cmd, raw_line: []const u8) bool {
        const line = std.mem.trim(u8, raw_line, " \t\r\n");
        if (line.len == 0) {
            return self.emptyline();
        }

        // Parse command name using identchars
        var cmd_end: usize = 0;
        while (cmd_end < line.len) : (cmd_end += 1) {
            if (std.mem.indexOfScalar(u8, self.identchars, line[cmd_end]) == null) {
                break;
            }
        }
        const cmd_name = line[0..cmd_end];
        const arg = std.mem.trimStart(u8, line[cmd_end..], " \t");
        self.lastcmd = self.alloc.dupe(u8, line) catch line;

        if (cmd_name.len == 0) {
            return self.default(line);
        }

        // Try looking up "do_" ++ cmd_name in dict_ref if available
        if (self.dict_ref) |d| {
            if (d.value == .dict_type) {
                const method_name = std.fmt.allocPrint(self.alloc, "do_{s}", .{cmd_name}) catch return false;
                defer self.alloc.free(method_name);
                if (d.dictGet(Dynamic.initStr(method_name)) catch null) |handler| {
                    if (handler.isFunction() or handler.value == .py_obj_type) {
                        var args = [_]Dynamic{Dynamic.initStr(arg)};
                        const res = handler.builtin_call(self.alloc, &args, null) catch Dynamic.initNone();
                        return res.toBool();
                    }
                }
            }
        }

        if (std.mem.eql(u8, cmd_name, "help")) {
            std.debug.print("Documented commands (type help <topic>):\n========================================\n", .{});
            return false;
        }

        return self.default(line);
    }

    pub fn cmdloop(self: *Cmd, intro_arg: ?[]const u8) void {
        const effective_intro = intro_arg orelse self.intro;
        if (effective_intro) |in| {
            std.debug.print("{s}\n", .{in});
        }

        var buf: [1024]u8 = undefined;
        var stop = false;

        while (!stop) {
            std.debug.print("{s}", .{self.prompt});
            var len: usize = 0;
            var eof = false;
            while (len < buf.len) {
                var ch: [1]u8 = undefined;
                const n = std.posix.read(0, &ch) catch |err| switch (err) {
                    error.WouldBlock => continue,
                    else => 0,
                };
                if (n == 0) {
                    eof = (len == 0);
                    break;
                }
                if (ch[0] == '\n') break;
                buf[len] = ch[0];
                len += 1;
            }
            if (eof) break;
            const proc_line = self.precmd(buf[0..len]);
            stop = self.onecmd(proc_line);
            stop = self.postcmd(stop, proc_line);
        }
    }
};

var last_cmd: ?*Cmd = null;

fn resolveCmd(args: []const Dynamic) ?*Cmd {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("_ptr")) catch null) |p| {
            if (p.value == .py_obj_type and p.value.py_obj_type != null) {
                return @ptrCast(@alignCast(p.value.py_obj_type));
            }
        }
    }
    return last_cmd;
}

fn dyn_cmdloop(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c = resolveCmd(args) orelse return Dynamic.initNone();
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    var intro: ?[]const u8 = null;
    if (args.len > offset and args[offset].value == .str_type) {
        intro = args[offset].value.str_type;
    }
    c.cmdloop(intro);
    return Dynamic.initNone();
}

fn dyn_onecmd(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c = resolveCmd(args) orelse return Dynamic.initBool(false);
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const line = if (args.len > offset and args[offset].value == .str_type) args[offset].value.str_type else "";
    return Dynamic.initBool(c.onecmd(line));
}

fn dyn_emptyline(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c = resolveCmd(args) orelse return Dynamic.initBool(false);
    return Dynamic.initBool(c.emptyline());
}

fn dyn_default(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const c = resolveCmd(args) orelse return Dynamic.initBool(false);
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    const line = if (args.len > offset and args[offset].value == .str_type) args[offset].value.str_type else "";
    return Dynamic.initBool(c.default(line));
}

fn dyn_precmd(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    return if (args.len > offset) args[offset] else Dynamic.initStr("");
}

fn dyn_postcmd(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    const offset: usize = if (args.len > 0 and args[0].value == .dict_type) 1 else 0;
    return if (args.len > offset) args[offset] else Dynamic.initBool(false);
}

pub fn createCmd() anyerror!Dynamic {
    const alloc = @import("datatype/arena.zig").alloc;
    const c = try alloc.create(Cmd);
    c.* = Cmd.init(alloc);
    last_cmd = c;

    var d = try Dynamic.tryInitDict(alloc);
    c.dict_ref = d;
    try d.dictSet(Dynamic.initStr("prompt"), Dynamic.initStr("(Cmd) "));
    try d.dictSet(Dynamic.initStr("identchars"), Dynamic.initStr("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"));
    try d.dictSet(Dynamic.initStr("lastcmd"), Dynamic.initStr(""));
    try d.dictSet(Dynamic.initStr("cmdloop"), Dynamic{ .value = .{ .func_type_slice = dyn_cmdloop } });
    try d.dictSet(Dynamic.initStr("onecmd"), Dynamic{ .value = .{ .func_type_slice = dyn_onecmd } });
    try d.dictSet(Dynamic.initStr("emptyline"), Dynamic{ .value = .{ .func_type_slice = dyn_emptyline } });
    try d.dictSet(Dynamic.initStr("default"), Dynamic{ .value = .{ .func_type_slice = dyn_default } });
    try d.dictSet(Dynamic.initStr("precmd"), Dynamic{ .value = .{ .func_type_slice = dyn_precmd } });
    try d.dictSet(Dynamic.initStr("postcmd"), Dynamic{ .value = .{ .func_type_slice = dyn_postcmd } });
    try d.dictSet(Dynamic.initStr("_ptr"), Dynamic.initObject(c));
    return d;
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Cmd")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return createCmd(); } }.f } };
    if (std.mem.eql(u8, attr, "PROMPT")) return Dynamic.initStr("(Cmd) ");
    if (std.mem.eql(u8, attr, "IDENTCHARS")) return Dynamic.initStr("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_");
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
