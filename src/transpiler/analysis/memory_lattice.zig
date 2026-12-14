const std = @import("std");
const ast = @import("../../core/ast.zig");

// ============================================================================
// Abstract State Lattice & AST Classifiers for Pre-Transpile Memory Verifier
// ============================================================================

pub const Lifecycle = enum { uninit, alive, maybe_moved, moved, maybe_freed, freed };
pub const ResKind = enum { none, raw_alloc, gpu_alloc, file_handle, socket_handle };

pub const VarTrack = struct {
    life: Lifecycle = .alive,
    kind: ResKind = .none,
    region: usize = 0,
    declared_region: usize = 0,
    is_copy: bool = false,
    is_str: bool = false,
    deferred: bool = false,
    escaped: bool = false,
    maybe_leaked: bool = false,
    alias_id: u32 = 0,
    borrowed_imm: usize = 0,
    borrowed_mut: bool = false,
    alloc_span: ast.Span = .{},
};

pub fn hasOtherLiveAlias(env: *const Env, skip_name: []const u8, alias_id: u32) bool {
    if (alias_id == 0) return false;
    var it = env.iterator();
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key_ptr.*, skip_name)) continue;
        const v = e.value_ptr.*;
        if (v.alias_id == alias_id and (v.life == .alive or v.life == .maybe_freed)) return true;
    }
    return false;
}

pub fn setAliasLife(env: *Env, alias_id: u32, life: Lifecycle) void {
    if (alias_id == 0) return;
    var it = env.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.alias_id == alias_id) e.value_ptr.life = life;
    }
}

pub fn setAliasDeferred(env: *Env, alias_id: u32) void {
    if (alias_id == 0) return;
    var it = env.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.alias_id == alias_id) e.value_ptr.deferred = true;
    }
}

pub fn setAliasEscaped(env: *Env, alias_id: u32) void {
    if (alias_id == 0) return;
    var it = env.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.alias_id == alias_id) e.value_ptr.escaped = true;
    }
}

pub fn isWildcardPattern(pat: *const ast.Node) bool {
    return pat.* == .identifier and std.mem.eql(u8, pat.identifier.name, "_");
}

pub const Env = std.StringHashMap(VarTrack);

pub fn isCopyType(raw: []const u8) bool {
    const t = std.mem.trim(u8, raw, " \t");
    if (std.mem.eql(u8, t, "int") or std.mem.eql(u8, t, "float") or std.mem.eql(u8, t, "bool") or
        std.mem.eql(u8, t, "f32") or std.mem.eql(u8, t, "f64") or std.mem.eql(u8, t, "void") or
        std.mem.eql(u8, t, "None")) return true;
    if (t.len >= 2 and (t[0] == 'i' or t[0] == 'u')) {
        for (t[1..]) |c| if (c < '0' or c > '9') return false;
        return true;
    }
    return false;
}

pub fn isStrType(raw: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, raw, " \t"), "str");
}

pub fn isArenaCtx(node: *const ast.Node) bool {
    if (node.* != .call or node.call.callee.* != .identifier) return false;
    const nm = node.call.callee.identifier.name;
    return std.mem.eql(u8, nm, "arena") or std.mem.eql(u8, nm, "fixed_arena") or std.mem.eql(u8, nm, "py_scope");
}

pub fn isRawAllocator(k: ResKind) bool {
    return k == .raw_alloc or k == .gpu_alloc;
}

pub fn classifyModCall(target: *const ast.Node, method: []const u8) ResKind {
    if (target.* != .identifier) return .none;
    const mod = target.identifier.name;
    if (std.mem.eql(u8, mod, "gpu") and
        (std.mem.eql(u8, method, "alloc") or std.mem.eql(u8, method, "alloc_pinned") or std.mem.eql(u8, method, "alloc_dtype")))
    {
        return .gpu_alloc;
    }
    if (std.mem.eql(u8, mod, "ffi") and (std.mem.eql(u8, method, "alloc") or std.mem.eql(u8, method, "malloc"))) return .raw_alloc;
    if (std.mem.eql(u8, mod, "socket") and std.mem.eql(u8, method, "socket")) return .socket_handle;
    if (std.mem.eql(u8, mod, "mmap") and std.mem.eql(u8, method, "mmap")) return .raw_alloc;
    return .none;
}

pub fn classifyAlloc(node: *const ast.Node) ResKind {
    return switch (node.*) {
        .call => |c| if (c.callee.* == .identifier) blk: {
            const nm = c.callee.identifier.name;
            if (std.mem.eql(u8, nm, "malloc") or std.mem.eql(u8, nm, "calloc") or std.mem.eql(u8, nm, "realloc")) break :blk .raw_alloc;
            if (std.mem.eql(u8, nm, "open")) break :blk .file_handle;
            if (c.args.items.len == 1 and (std.mem.eql(u8, nm, "int") or std.mem.eql(u8, nm, "i64") or std.mem.eql(u8, nm, "u64"))) break :blk classifyAlloc(c.args.items[0]);
            break :blk .none;
        } else if (c.callee.* == .getattr) classifyModCall(c.callee.getattr.target, c.callee.getattr.attr) else .none,
        .method_call => |m| classifyModCall(m.target, m.method),
        else => .none,
    };
}

fn isPositiveLiteral(node: *const ast.Node) bool {
    return switch (node.*) {
        .number => |v| v > 0.0,
        .integer => |s| (std.fmt.parseInt(i128, s, 0) catch 0) > 0,
        .float => |s| (std.fmt.parseFloat(f64, s) catch 0.0) > 0.0,
        else => false,
    };
}

pub fn evalConstNeg(node: *const ast.Node) bool {
    return switch (node.*) {
        .unary => |u| std.mem.eql(u8, u.op, "-") and isPositiveLiteral(u.right),
        .number => |v| v < 0.0,
        .integer => |s| (std.fmt.parseInt(i128, s, 0) catch 0) < 0,
        else => false,
    };
}

pub fn hasNegativeAllocSize(node: *const ast.Node, args: []const *ast.Node) bool {
    switch (node.*) {
        .call => |c| {
            if (c.callee.* == .identifier) {
                const nm = c.callee.identifier.name;
                if (std.mem.eql(u8, nm, "malloc")) return args.len > 0 and evalConstNeg(args[0]);
                if (std.mem.eql(u8, nm, "calloc")) return (args.len > 0 and evalConstNeg(args[0])) or (args.len > 1 and evalConstNeg(args[1]));
                if (std.mem.eql(u8, nm, "realloc")) return args.len > 1 and evalConstNeg(args[1]);
                return false;
            }
            if (c.callee.* == .getattr) return modCallHasNegativeSize(c.callee.getattr.target, c.callee.getattr.attr, args);
            return false;
        },
        .method_call => |m| return modCallHasNegativeSize(m.target, m.method, args),
        else => return false,
    }
}

fn modCallHasNegativeSize(target: *const ast.Node, method: []const u8, args: []const *ast.Node) bool {
    if (target.* != .identifier) return false;
    const mod = target.identifier.name;
    // Python mmap.mmap(fileno, length): fileno == -1 denotes anonymous memory mapping!
    if (std.mem.eql(u8, mod, "mmap") and std.mem.eql(u8, method, "mmap")) {
        return args.len > 1 and evalConstNeg(args[1]);
    }
    if (std.mem.eql(u8, mod, "gpu") and
        (std.mem.eql(u8, method, "alloc") or std.mem.eql(u8, method, "alloc_pinned") or std.mem.eql(u8, method, "alloc_dtype")))
    {
        return args.len > 0 and evalConstNeg(args[0]);
    }
    if (std.mem.eql(u8, mod, "ffi") and (std.mem.eql(u8, method, "alloc") or std.mem.eql(u8, method, "malloc"))) {
        return args.len > 0 and evalConstNeg(args[0]);
    }
    return false;
}

pub fn joinLife(a: Lifecycle, b: Lifecycle) Lifecycle {
    if (a == b) return a;
    if (a == .uninit or b == .uninit) return .uninit;
    if (a == .freed or b == .freed or a == .maybe_freed or b == .maybe_freed) {
        if (a == .moved or b == .moved or a == .maybe_moved or b == .maybe_moved) return .maybe_moved;
        return .maybe_freed;
    }
    if (a == .moved or b == .moved or a == .maybe_moved or b == .maybe_moved) return .maybe_moved;
    return .alive;
}

fn mergeTrack(acc: *VarTrack, ov: VarTrack) void {
    acc.life = joinLife(acc.life, ov.life);
    acc.deferred = acc.deferred and ov.deferred;
    acc.escaped = acc.escaped and ov.escaped;
    acc.maybe_leaked = acc.maybe_leaked or ov.maybe_leaked;
    acc.region = @max(acc.region, ov.region);
    acc.borrowed_mut = acc.borrowed_mut or ov.borrowed_mut;
    acc.borrowed_imm = @max(acc.borrowed_imm, ov.borrowed_imm);
    if (acc.kind == .none) acc.kind = ov.kind;
    if (acc.alias_id == 0) acc.alias_id = ov.alias_id;
    if (acc.alloc_span.line == 0) acc.alloc_span = ov.alloc_span;
}

pub fn isTrackLiveLeak(v: VarTrack) bool {
    if (v.kind == .none or v.deferred or v.escaped) return false;
    return v.life == .alive or v.life == .maybe_freed or v.maybe_leaked;
}

pub fn joinEnvs(allocator: std.mem.Allocator, base: *Env, branches: []const Env) !void {
    if (branches.len == 0) return;
    var it = base.iterator();
    while (it.next()) |e| {
        const name = e.key_ptr.*;
        var acc = branches[0].get(name) orelse e.value_ptr.*;
        for (branches[1..]) |br| {
            const ov = br.get(name) orelse e.value_ptr.*;
            mergeTrack(&acc, ov);
        }
        e.value_ptr.* = acc;
    }
    // Preserve variables introduced inside branches (Python function-scope semantics).
    var new_keys: std.ArrayList([]const u8) = .empty;
    defer new_keys.deinit(allocator);
    var seen_new = std.StringHashMap(void).init(allocator);
    defer seen_new.deinit();
    for (branches) |br| {
        var bit = br.iterator();
        while (bit.next()) |e| {
            const k = e.key_ptr.*;
            if (!base.contains(k) and !seen_new.contains(k)) {
                try seen_new.put(k, {});
                try new_keys.append(allocator, k);
            }
        }
    }
    for (new_keys.items) |k| {
        var acc: ?VarTrack = null;
        var count: usize = 0;
        var any_leak = false;
        for (branches) |br| {
            if (br.get(k)) |ov| {
                count += 1;
                if (isTrackLiveLeak(ov)) any_leak = true;
                if (acc == null) acc = ov else mergeTrack(&acc.?, ov);
            }
        }
        if (acc) |*a| {
            if (count < branches.len) {
                a.life = .uninit;
                a.maybe_leaked = any_leak;
                a.deferred = false;
                a.escaped = false;
            }
            try base.put(k, a.*);
        }
    }
}

pub fn markEscaped(node: *const ast.Node, env: *Env) void {
    switch (node.*) {
        .identifier => |id| {
            if (env.getPtr(id.name)) |v| {
                v.escaped = true;
                if (v.alias_id != 0) setAliasEscaped(env, v.alias_id);
            }
        },
        .tuple_expr, .list_expr => |l| for (l.items.items) |it| markEscaped(it, env),
        .dict_expr => |d| for (d.values.items) |val| markEscaped(val, env),
        .ternary_expr => |t| {
            markEscaped(t.true_expr, env);
            markEscaped(t.false_expr, env);
        },
        .starred => |s| markEscaped(s.value, env),
        else => {},
    }
}

pub fn exprRegion(node: *const ast.Node, env: *const Env, cur_region: usize) usize {
    return switch (node.*) {
        .identifier => |id| if (env.get(id.name)) |v| (if (v.is_copy) 0 else v.region) else 0,
        .tuple_expr, .list_expr => |l| blk: {
            var r: usize = 0;
            for (l.items.items) |it| r = @max(r, exprRegion(it, env, cur_region));
            break :blk r;
        },
        .fstring, .dict_expr, .list_comp, .dict_comp, .set_comp => cur_region,
        .binary => |b| @max(exprRegion(b.left, env, cur_region), exprRegion(b.right, env, cur_region)),
        else => 0,
    };
}

pub fn callsSelf(node: *const ast.Node, fn_name: []const u8) bool {
    return switch (node.*) {
        .call => |c| (c.callee.* == .identifier and std.mem.eql(u8, c.callee.identifier.name, fn_name)),
        .binary => |b| callsSelf(b.left, fn_name) or callsSelf(b.right, fn_name),
        .unary => |u| callsSelf(u.right, fn_name),
        .assign => |a| callsSelf(a.value, fn_name),
        else => false,
    };
}

test "joinLife lattice is monotone and captures partial moves/frees/uninit" {
    try std.testing.expectEqual(Lifecycle.alive, joinLife(.alive, .alive));
    try std.testing.expectEqual(Lifecycle.moved, joinLife(.moved, .moved));
    try std.testing.expectEqual(Lifecycle.maybe_moved, joinLife(.alive, .moved));
    try std.testing.expectEqual(Lifecycle.maybe_moved, joinLife(.moved, .alive));
    try std.testing.expectEqual(Lifecycle.maybe_freed, joinLife(.alive, .freed));
    try std.testing.expectEqual(Lifecycle.freed, joinLife(.freed, .freed));
    try std.testing.expectEqual(Lifecycle.uninit, joinLife(.alive, .uninit));
    try std.testing.expectEqual(Lifecycle.uninit, joinLife(.uninit, .freed));

    var base = Env.init(std.testing.allocator);
    defer base.deinit();
    var b1 = Env.init(std.testing.allocator);
    defer b1.deinit();
    var b2 = Env.init(std.testing.allocator);
    defer b2.deinit();
    try b1.put("x", .{ .life = .alive, .kind = .gpu_alloc, .alias_id = 1 });
    try b1.put("y", .{ .life = .alive, .is_copy = true });
    try b2.put("y", .{ .life = .alive, .is_copy = true });
    const pair = [_]Env{ b1, b2 };
    try joinEnvs(std.testing.allocator, &base, &pair);
    const x = base.get("x").?;
    try std.testing.expectEqual(Lifecycle.uninit, x.life);
    try std.testing.expect(x.maybe_leaked);
    try std.testing.expectEqual(Lifecycle.alive, base.get("y").?.life);
}
