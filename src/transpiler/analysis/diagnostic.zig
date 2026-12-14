const std = @import("std");
const ast = @import("../../core/ast.zig");

pub const Severity = enum { err, warn };

fn findLineSlice(source: []const u8, target_line: usize) ?[]const u8 {
    if (source.len == 0 or target_line == 0) return null;
    var cur_line: usize = 1;
    var start: usize = 0;
    var i: usize = 0;
    while (i < source.len) : (i += 1) {
        if (source[i] == '\n') {
            if (cur_line == target_line) {
                var end = i;
                if (end > start and source[end - 1] == '\r') end -= 1;
                return source[start..end];
            }
            cur_line += 1;
            start = i + 1;
        }
    }
    if (cur_line == target_line and start <= source.len) {
        var end = source.len;
        if (end > start and source[end - 1] == '\r') end -= 1;
        return source[start..end];
    }
    return null;
}

pub fn emit(
    file_path: []const u8,
    source: []const u8,
    span: ast.Span,
    sev: Severity,
    code: []const u8,
    msg: []const u8,
    help: ?[]const u8,
) void {
    const label = if (sev == .err) "error" else "warning";
    const fpath = if (file_path.len > 0) file_path else "<input>.py";
    const line = if (span.line > 0) span.line else 1;
    const col = if (span.col > 0) span.col else 1;

    std.debug.print("{s}[{s}]: {s}\n", .{ label, code, msg });
    std.debug.print(" --> {s}:{d}:{d}\n", .{ fpath, line, col });

    if (findLineSlice(source, line)) |line_text| {
        var num_buf: [32]u8 = undefined;
        const num_str = std.fmt.bufPrint(&num_buf, "{d}", .{line}) catch "?";
        var pad_buf: [32]u8 = undefined;
        const pad_len = @min(num_str.len, pad_buf.len);
        @memset(pad_buf[0..pad_len], ' ');
        const pad = pad_buf[0..pad_len];

        std.debug.print(" {s} |\n", .{pad});
        std.debug.print(" {s} | {s}\n", .{ num_str, line_text });
        std.debug.print(" {s} | ", .{pad});

        const caret_col = if (col > 0) col - 1 else 0;
        const max_col = @min(caret_col, line_text.len);
        for (line_text[0..max_col]) |ch| {
            std.debug.print("{c}", .{if (ch == '\t') @as(u8, '\t') else @as(u8, ' ')});
        }
        var caret_len: usize = 1;
        if (span.end > span.start) {
            caret_len = @min(span.end - span.start, @max(@as(usize, 1), line_text.len -| max_col));
            if (caret_len > 64) caret_len = 64;
        }
        var k: usize = 0;
        while (k < caret_len) : (k += 1) std.debug.print("^", .{});
        std.debug.print("\n", .{});
    }
    if (help) |h| {
        std.debug.print("   = help: {s}\n", .{h});
    }
}
