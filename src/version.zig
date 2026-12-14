const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");

pub const version_string: []const u8 = build_options.version;

pub const Info = struct {
    raw: []const u8,
    major: u32,
    minor: u32,
    patch: u32,
    prerelease: ?[]const u8,

    pub fn isRelease(self: Info) bool {
        return self.prerelease == null;
    }

    pub fn channel(self: Info) []const u8 {
        return self.prerelease orelse "release";
    }
};

fn parseNumericPart(part: []const u8) ?u32 {
    if (part.len == 0) return null;
    if (part.len > 1 and part[0] == '0') return null;
    var val: u32 = 0;
    for (part) |c| {
        if (c < '0' or c > '9') return null;
        val = std.math.mul(u32, val, 10) catch return null;
        val = std.math.add(u32, val, @as(u32, c - '0')) catch return null;
    }
    return val;
}

fn isValidPrerelease(pre: []const u8) bool {
    if (pre.len == 0) return false;
    var it = std.mem.splitScalar(u8, pre, '.');
    while (it.next()) |ident| {
        if (ident.len == 0) return false;
        var all_digits = true;
        for (ident) |c| {
            const is_digit = c >= '0' and c <= '9';
            const is_alpha = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
            if (!is_digit and !is_alpha and c != '-') return false;
            if (!is_digit) all_digits = false;
        }
        if (all_digits and ident.len > 1 and ident[0] == '0') return false;
    }
    return true;
}

/// Parse standard SemVer (`MAJOR.MINOR.PATCH` or `MAJOR.MINOR.PATCH-prerelease`).
/// Versions without `-` represent stable releases (`isRelease() == true`).
pub fn parseSemVer(raw: []const u8) ?Info {
    if (raw.len == 0) return null;
    const dash_idx = std.mem.indexOfScalar(u8, raw, '-');
    const core = if (dash_idx) |i| raw[0..i] else raw;
    const pre: ?[]const u8 = if (dash_idx) |i| raw[i + 1 ..] else null;

    if (pre) |p| {
        if (!isValidPrerelease(p)) return null;
    }

    var it = std.mem.splitScalar(u8, core, '.');
    const maj_s = it.next() orelse return null;
    const min_s = it.next() orelse return null;
    const pat_s = it.next() orelse return null;
    if (it.next() != null) return null;

    return .{
        .raw = raw,
        .major = parseNumericPart(maj_s) orelse return null,
        .minor = parseNumericPart(min_s) orelse return null,
        .patch = parseNumericPart(pat_s) orelse return null,
        .prerelease = pre,
    };
}

pub fn writeStdout(bytes: []const u8) void {
    var sent: usize = 0;
    while (sent < bytes.len) {
        if (comptime builtin.os.tag == .linux) {
            const rc: isize = @bitCast(std.os.linux.write(1, bytes[sent..].ptr, bytes.len - sent));
            if (rc > 0) {
                sent += @intCast(rc);
            } else if (rc == -4) {
                continue;
            } else break;
        } else if (comptime builtin.os.tag == .windows) {
            const w = std.os.windows;
            var iosb: w.IO_STATUS_BLOCK = undefined;
            const chunk: w.ULONG = @intCast(@min(bytes.len - sent, std.math.maxInt(w.ULONG)));
            if (w.ntdll.NtWriteFile(w.peb().ProcessParameters.hStdOutput, null, null, null, &iosb, bytes[sent..].ptr, chunk, null, null) != .SUCCESS or iosb.Information == 0) break;
            sent += iosb.Information;
        } else if (comptime builtin.link_libc) {
            const rc = std.c.write(1, bytes[sent..].ptr, bytes.len - sent);
            if (rc > 0) {
                sent += @intCast(rc);
            } else if (rc < 0 and std.posix.errno(rc) == .INTR) {
                continue;
            } else break;
        } else {
            std.debug.print("{s}", .{bytes[sent..]});
            break;
        }
    }
}

pub fn formatVersionLine(buf: []u8, tool_name: []const u8, ver: []const u8) []const u8 {
    const channel = if (parseSemVer(ver)) |info| info.channel() else "unknown";
    return std.fmt.bufPrint(buf, "{s} {s} ({s}) [zig {s} | {s}-{s}]\n", .{
        tool_name,
        ver,
        channel,
        builtin.zig_version_string,
        @tagName(builtin.cpu.arch),
        @tagName(builtin.os.tag),
    }) catch ver;
}

pub fn printVersion(tool_name: []const u8) void {
    var buf: [256]u8 = undefined;
    writeStdout(formatVersionLine(&buf, tool_name, version_string));
}

test "parseSemVer handles release, alpha, beta, rc, and rejects invalid" {
    const r = parseSemVer("0.0.3").?;
    try std.testing.expectEqual(@as(u32, 0), r.major);
    try std.testing.expectEqual(@as(u32, 0), r.minor);
    try std.testing.expectEqual(@as(u32, 3), r.patch);
    try std.testing.expect(r.isRelease());
    try std.testing.expectEqualStrings("release", r.channel());

    const a = parseSemVer("1.9.4-alpha").?;
    try std.testing.expectEqual(@as(u32, 1), a.major);
    try std.testing.expectEqual(@as(u32, 9), a.minor);
    try std.testing.expectEqual(@as(u32, 4), a.patch);
    try std.testing.expect(!a.isRelease());
    try std.testing.expectEqualStrings("alpha", a.channel());

    const b = parseSemVer("2.2.7-beta").?;
    try std.testing.expect(!b.isRelease());
    try std.testing.expectEqualStrings("beta", b.channel());

    const rc = parseSemVer("2.2.7-rc.1").?;
    try std.testing.expect(!rc.isRelease());
    try std.testing.expectEqualStrings("rc.1", rc.channel());

    try std.testing.expect(parseSemVer("") == null);
    try std.testing.expect(parseSemVer("0.1") == null);
    try std.testing.expect(parseSemVer("v0.1.0") == null);
    try std.testing.expect(parseSemVer("01.2.3") == null);
    try std.testing.expect(parseSemVer("1.2.3-") == null);
    try std.testing.expect(parseSemVer("1.2.3-alpha..1") == null);
    try std.testing.expect(parseSemVer("1.2.3.4") == null);
}

test "current build_options version is valid SemVer" {
    try std.testing.expect(parseSemVer(version_string) != null);
    var buf: [256]u8 = undefined;
    const line = formatVersionLine(&buf, "sundapy", "0.0.3");
    try std.testing.expect(std.mem.startsWith(u8, line, "sundapy 0.0.3 (release) [zig "));
    const alpha_line = formatVersionLine(&buf, "sundafetch", "1.9.4-alpha");
    try std.testing.expect(std.mem.startsWith(u8, alpha_line, "sundafetch 1.9.4-alpha (alpha) [zig "));
}
