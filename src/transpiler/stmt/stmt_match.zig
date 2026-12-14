const std = @import("std");
const ast = @import("../../core/ast.zig");
const Transpiler = @import("../transpiler.zig").Transpiler;
const pat = @import("stmt_match_pattern.zig");

fn patCanFail(p: *ast.Node) bool {
    return switch (p.*) {
        .identifier => |id| std.mem.eql(u8, id.name, "None") or std.mem.eql(u8, id.name, "True") or std.mem.eql(u8, id.name, "False"),
        else => true,
    };
}

fn stmtsDiverge(stmts: []const *ast.Node) bool {
    for (stmts) |s| {
        switch (s.*) {
            .return_stmt, .raise_stmt, .break_stmt, .continue_stmt => return true,
            .if_stmt => |ifs| if (ifs.else_branch) |eb| {
                var all = stmtsDiverge(ifs.then_branch.items) and stmtsDiverge(eb.items);
                for (ifs.elifs.items) |el| all = all and stmtsDiverge(el.then_branch.items);
                if (all) return true;
            },
            else => {},
        }
    }
    return false;
}

pub fn transpileMatchStmt(self: *Transpiler, m: anytype, declared_vars: *std.StringHashMap(bool), strict_funcs: *std.StringHashMap(bool)) anyerror!void {
    self.label_counter += 1;
    const mid = self.label_counter;
    const subj_var = try std.fmt.allocPrint(self.allocator, "_match_subj_{d}", .{mid});
    defer self.allocator.free(subj_var);
    const done_lbl = try std.fmt.allocPrint(self.allocator, "blk_match_{d}", .{mid});
    defer self.allocator.free(done_lbl);

    var needs_done_lbl = false;
    for (m.cases.items, 0..) |cb, idx| {
        const can_f = patCanFail(cb.pattern) or cb.guard != null;
        const b_div = stmtsDiverge(cb.body.items);
        if (!(!can_f and b_div and idx + 1 == m.cases.items.len) and !b_div) {
            needs_done_lbl = true;
            break;
        }
    }
    if (needs_done_lbl) {
        try self.emit("{s}: {{\n", .{done_lbl});
    } else {
        try self.emit("{{\n", .{});
    }
    self.indent_level += 1;
    try self.emitIndent();
    try self.emit("const {s} = ", .{subj_var});
    if (self.is_strict) try self.transpileExprStrict(m.subject) else try self.transpileExpr(m.subject);
    try self.emit(";\n", .{});
    try self.emitIndent();
    try self.emit("_ = if (false) {s} else {{}};\n", .{subj_var});

    for (m.cases.items, 0..) |case_branch, ci| {
        var stage_names: std.ArrayList([]const u8) = .empty;
        defer stage_names.deinit(self.allocator);
        try pat.collectUniquePatternNames(self.allocator, case_branch.pattern, case_branch.as_name, &stage_names);

        const predeclared_stage = !self.is_strict or (pat.hasOrPattern(case_branch.pattern) and stage_names.items.len > 0);
        const stage_prefix = try std.fmt.allocPrint(self.allocator, "_ms_{d}_{d}", .{ mid, ci });
        defer self.allocator.free(stage_prefix);
        const fail_lbl = try std.fmt.allocPrint(self.allocator, "blk_mc_{d}_{d}", .{ mid, ci });
        defer self.allocator.free(fail_lbl);

        const can_fail = patCanFail(case_branch.pattern) or case_branch.guard != null;
        const body_diverges = stmtsDiverge(case_branch.body.items);
        const unconditional_diverge = !can_fail and body_diverges and ci + 1 == m.cases.items.len;
        try self.emitIndent();
        if (unconditional_diverge) {
            try self.emit("{{\n", .{});
        } else {
            try self.emit("if ({s}: {{\n", .{fail_lbl});
        }
        self.indent_level += 1;

        if (predeclared_stage) {
            for (stage_names.items, 0..) |_, si| {
                try self.emitIndent();
                try self.emit("var {s}_{d}: Dynamic = undefined;\n", .{ stage_prefix, si });
            }
        }

        try pat.emitPatternCheck(self, subj_var, case_branch.pattern, fail_lbl, stage_names.items, stage_prefix, predeclared_stage);

        if (case_branch.as_name) |as_n| {
            if (!std.mem.eql(u8, as_n, "_")) {
                for (stage_names.items, 0..) |sn, si| {
                    if (std.mem.eql(u8, sn, as_n)) {
                        try self.emitIndent();
                        if (predeclared_stage) {
                            try self.emit("{s}_{d} = Dynamic.fromAny({s});\n", .{ stage_prefix, si, subj_var });
                        } else {
                            try self.emit("const {s}_{d} = {s};\n", .{ stage_prefix, si, subj_var });
                        }
                        break;
                    }
                }
            }
        }

        var local_bound: std.ArrayList([]const u8) = .empty;
        defer local_bound.deinit(self.allocator);
        for (stage_names.items, 0..) |sn, si| {
            const is_global = self.module_globals != null and self.module_globals.?.contains(sn);
            if (self.scoped_aliases.get(sn)) |alias| {
                try self.emitIndent();
                try self.emit("{s} = {s}_{d};\n", .{ alias, stage_prefix, si });
            } else if (declared_vars.contains(sn) or is_global) {
                const esc_n = try self.escapeKeyword(sn);
                defer self.allocator.free(esc_n);
                try self.emitIndent();
                try self.emit("{s} = {s}_{d};\n", .{ esc_n, stage_prefix, si });
            } else {
                const esc_n = try self.escapeKeyword(sn);
                defer self.allocator.free(esc_n);
                try declared_vars.put(sn, true);
                try local_bound.append(self.allocator, sn);
                try self.emitIndent();
                try self.emit("var {s} = {s}_{d};\n", .{ esc_n, stage_prefix, si });
                try self.emitIndent();
                try self.emit("_ = &{s};\n", .{esc_n});
            }
        }
        defer {
            for (local_bound.items) |lb| _ = declared_vars.remove(lb);
        }

        if (case_branch.guard) |guard| {
            try self.emitIndent();
            if (self.is_strict) {
                try self.emit("if (!(", .{});
                try self.transpileExprStrict(guard);
                try self.emit(")) break :{s} false;\n", .{fail_lbl});
            } else {
                try self.emit("if (!(", .{});
                try self.transpileExpr(guard);
                try self.emit(").toBool()) break :{s} false;\n", .{fail_lbl});
            }
        }

        for (case_branch.body.items) |stmt| {
            try self.transpileStmt(stmt, declared_vars, strict_funcs);
        }

        if (!body_diverges) {
            try self.emitIndent();
            try self.emit("break :{s} true;\n", .{fail_lbl});
        }
        self.indent_level -= 1;
        try self.emitIndent();
        if (unconditional_diverge) {
            try self.emit("}}\n", .{});
        } else if (body_diverges) {
            try self.emit("}}) {{}}\n", .{});
        } else {
            try self.emit("}}) break :{s};\n", .{done_lbl});
        }
    }

    self.indent_level -= 1;
    try self.emitIndent();
    try self.emit("}}\n", .{});
}
