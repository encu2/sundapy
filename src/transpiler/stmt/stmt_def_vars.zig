const std = @import("std");
const ast = @import("../../core/ast.zig");

fn isClassInstantiation(node: *ast.Node) bool {
    switch (node.*) {
        .call => |c| {
            if (c.callee.* == .identifier) {
                const name = c.callee.identifier.name;
                return name.len > 0 and name[0] >= 'A' and name[0] <= 'Z';
            }
            return false;
        },
        else => return false,
    }
}

pub fn collectTargetVars(target: *ast.Node, vars: *std.StringHashMap(bool)) anyerror!void {
    switch (target.*) {
        .identifier => |id| try vars.put(id.name, true),
        .starred => |s| try collectTargetVars(s.value, vars),
        .list_expr, .tuple_expr => |lt| for (lt.items.items) |item| try collectTargetVars(item, vars),
        else => {},
    }
}

pub fn hasNestedClosures(node: *ast.Node) bool {
    switch (node.*) {
        .def_stmt, .lambda_expr, .class_stmt => return true,
        .compound_stmt => |cs| {
            for (cs.items.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .if_stmt => |ifs| {
            if (hasNestedClosures(ifs.condition)) return true;
            for (ifs.then_branch.items) |stmt| if (hasNestedClosures(stmt)) return true;
            for (ifs.elifs.items) |elif| {
                if (hasNestedClosures(elif.condition)) return true;
                for (elif.then_branch.items) |stmt| if (hasNestedClosures(stmt)) return true;
            }
            if (ifs.else_branch) |eb| for (eb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .while_stmt => |w| {
            if (hasNestedClosures(w.condition)) return true;
            for (w.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            if (w.else_body) |eb| for (eb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .for_stmt => |f| {
            if (hasNestedClosures(f.iterable)) return true;
            for (f.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            if (f.else_body) |eb| for (eb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .try_stmt => |t| {
            for (t.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            for (t.except_clauses.items) |c| for (c.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            if (t.except_branch) |eb| for (eb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            if (t.else_branch) |elb| for (elb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            if (t.finally_branch) |fb| for (fb.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .with_stmt => |w| {
            if (hasNestedClosures(w.context_expr)) return true;
            for (w.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            return false;
        },
        .assign => |a| return hasNestedClosures(a.value),
        .ann_decl => return false,
        .const_assign => |ca| return hasNestedClosures(ca.value),
        .tuple_assign => |ta| return hasNestedClosures(ta.value),
        .chained_assign => |ca| return hasNestedClosures(ca.value),
        .return_stmt => |r| if (r.value) |v| return hasNestedClosures(v) else return false,
        .call => |c| {
            if (hasNestedClosures(c.callee)) return true;
            for (c.args.items) |arg| if (hasNestedClosures(arg)) return true;
            for (c.kwargs.items) |kw| if (hasNestedClosures(kw.value)) return true;
            return false;
        },
        .method_call => |m| {
            if (hasNestedClosures(m.target)) return true;
            for (m.args.items) |arg| if (hasNestedClosures(arg)) return true;
            for (m.kwargs.items) |kw| if (hasNestedClosures(kw.value)) return true;
            return false;
        },
        .binary => |b| return hasNestedClosures(b.left) or hasNestedClosures(b.right),
        .unary => |u| return hasNestedClosures(u.right),
        .list_expr, .tuple_expr => |l| {
            for (l.items.items) |item| if (hasNestedClosures(item)) return true;
            return false;
        },
        .dict_expr => |d| {
            for (d.keys.items) |key| if (hasNestedClosures(key)) return true;
            for (d.values.items) |val| if (hasNestedClosures(val)) return true;
            return false;
        },
        .ternary_expr => |t| return hasNestedClosures(t.condition) or hasNestedClosures(t.true_expr) or hasNestedClosures(t.false_expr),
        .subscript => |s| return hasNestedClosures(s.target) or hasNestedClosures(s.index),
        .starred => |st| return hasNestedClosures(st.value),
        .match_stmt => |m| {
            if (hasNestedClosures(m.subject)) return true;
            for (m.cases.items) |case| {
                if (case.guard) |g| if (hasNestedClosures(g)) return true;
                for (case.body.items) |stmt| if (hasNestedClosures(stmt)) return true;
            }
            return false;
        },
        else => return false,
    }
}

pub fn collectVars(node: *ast.Node, vars: *std.StringHashMap(bool)) anyerror!void {
    switch (node.*) {
        .assign => |a| {
            if (!isClassInstantiation(a.value)) {
                try vars.put(a.target, true);
            }
            try collectVars(a.value, vars);
        },
        .const_assign => |ca| {
            try vars.put(ca.target, true);
            try collectVars(ca.value, vars);
        },
        .tuple_assign => |ta| {
            for (ta.targets.items) |tgt| try collectTargetVars(tgt, vars);
            try collectVars(ta.value, vars);
        },
        .chained_assign => |ca| {
            for (ca.targets.items) |tgt| try collectTargetVars(tgt, vars);
            try collectVars(ca.value, vars);
        },
        .compound_stmt => |cs| for (cs.items.items) |stmt| try collectVars(stmt, vars),
        .def_stmt => |d| try vars.put(d.name, true),
        .class_stmt => |c| try vars.put(c.name, true),
        .type_alias => |ta| try vars.put(ta.name, true),
        .ann_decl => |ad| try vars.put(ad.target, true),
        .assign_expr => |ae| {
            if (ae.target.* == .identifier) try vars.put(ae.target.identifier.name, true);
            try collectVars(ae.value, vars);
        },
        .for_stmt => |f| {
            const iter_str_raw = std.mem.trim(u8, f.iterator, " ");
            var has_comma = false;
            for (iter_str_raw) |c| {
                if (c == ',') { has_comma = true; break; }
            }
            if (has_comma) {
                var it_decl = std.mem.splitSequence(u8, iter_str_raw, ",");
                while (it_decl.next()) |item_raw| {
                    const clean_item = std.mem.trim(u8, item_raw, " ()[]\t\r\n");
                    if (clean_item.len > 0) try vars.put(clean_item, true);
                }
            } else {
                try vars.put(iter_str_raw, true);
            }
            for (f.body.items) |stmt| try collectVars(stmt, vars);
            if (f.else_body) |eb| for (eb.items) |stmt| try collectVars(stmt, vars);
        },
        .if_stmt => |ifs| {
            try collectVars(ifs.condition, vars);
            for (ifs.then_branch.items) |stmt| try collectVars(stmt, vars);
            for (ifs.elifs.items) |elif| {
                try collectVars(elif.condition, vars);
                for (elif.then_branch.items) |stmt| try collectVars(stmt, vars);
            }
            if (ifs.else_branch) |eb| for (eb.items) |stmt| try collectVars(stmt, vars);
        },
        .while_stmt => |w| {
            try collectVars(w.condition, vars);
            for (w.body.items) |stmt| try collectVars(stmt, vars);
            if (w.else_body) |eb| for (eb.items) |stmt| try collectVars(stmt, vars);
        },
        .with_stmt => |w| {
            try collectVars(w.context_expr, vars);
            if (w.as_name) |name| {
                if (std.mem.indexOfScalar(u8, name, '.') == null) {
                    try vars.put(name, true);
                }
            }
            for (w.body.items) |stmt| try collectVars(stmt, vars);
        },
        .try_stmt => |t| {
            for (t.body.items) |stmt| try collectVars(stmt, vars);
            for (t.except_clauses.items) |c| {
                if (c.except_as) |as_name| try vars.put(as_name, true);
                for (c.body.items) |stmt| try collectVars(stmt, vars);
            }
            if (t.except_as) |as_name| try vars.put(as_name, true);
            if (t.except_branch) |eb| for (eb.items) |stmt| try collectVars(stmt, vars);
            if (t.else_branch) |elb| for (elb.items) |stmt| try collectVars(stmt, vars);
            if (t.finally_branch) |fb| for (fb.items) |stmt| try collectVars(stmt, vars);
        },
        .match_stmt => |m| {
            try collectVars(m.subject, vars);
            for (m.cases.items) |case| {
                try @import("stmt_match_pattern.zig").collectPatternVars(case.pattern, vars);
                if (case.as_name) |an| {
                    if (!std.mem.eql(u8, an, "_")) try vars.put(an, true);
                }
                if (case.guard) |g| try collectVars(g, vars);
                for (case.body.items) |stmt| try collectVars(stmt, vars);
            }
        },
        .slice_assign => |sa| {
            try collectVars(sa.target, vars);
            if (sa.start) |s| try collectVars(s, vars);
            if (sa.stop) |s| try collectVars(s, vars);
            if (sa.step) |s| try collectVars(s, vars);
            try collectVars(sa.value, vars);
        },
        .subscript_assign => |sa| {
            try collectVars(sa.target, vars);
            try collectVars(sa.index, vars);
            try collectVars(sa.value, vars);
        },
        .setattr => |sa| {
            try collectVars(sa.target, vars);
            try collectVars(sa.value, vars);
        },
        .assert_stmt => |as| {
            try collectVars(as.condition, vars);
            if (as.message) |msg| try collectVars(msg, vars);
        },
        .del_stmt => |d| try collectVars(d.target, vars),
        .list_expr, .tuple_expr => |l| for (l.items.items) |item| try collectVars(item, vars),
        .dict_expr => |d| {
            for (d.keys.items) |key| try collectVars(key, vars);
            for (d.values.items) |val| try collectVars(val, vars);
        },
        .binary => |b| {
            try collectVars(b.left, vars);
            try collectVars(b.right, vars);
        },
        .unary => |u| try collectVars(u.right, vars),
        .call => |c| {
            try collectVars(c.callee, vars);
            for (c.args.items) |arg| try collectVars(arg, vars);
            for (c.kwargs.items) |kw| try collectVars(kw.value, vars);
        },
        .method_call => |m| {
            try collectVars(m.target, vars);
            for (m.args.items) |arg| try collectVars(arg, vars);
            for (m.kwargs.items) |kw| try collectVars(kw.value, vars);
        },
        .return_stmt => |r| if (r.value) |v| try collectVars(v, vars),
        .ternary_expr => |t| {
            try collectVars(t.condition, vars);
            try collectVars(t.true_expr, vars);
            try collectVars(t.false_expr, vars);
        },
        .subscript => |s| {
            try collectVars(s.target, vars);
            try collectVars(s.index, vars);
        },
        .starred => |st| try collectVars(st.value, vars),
        .lambda_expr => |l| try collectVars(l.body, vars),
        else => {},
    }
}
