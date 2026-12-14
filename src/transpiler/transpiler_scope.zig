const std = @import("std");
const Transpiler = @import("transpiler.zig").Transpiler;

pub fn isBuiltinShadowed(self: *const Transpiler, name: []const u8) bool {
    if (self.scoped_aliases.contains(name)) return true;
    if (self.current_declared_vars) |dv| {
        if (dv.contains(name)) return true;
    }
    if (self.module_globals) |mg| {
        if (mg.contains(name)) return true;
    }
    if (self.classes.contains(name)) return true;
    if (self.type_aliases.contains(name)) return true;
    if (self.strict_funcs) |sf| {
        if (sf.contains(name)) return true;
    }
    if (self.module_aliases.contains(name)) return true;
    if (self.fn_local_imports.contains(name)) return true;
    if (self.module_scope_imports.contains(name)) return true;
    return false;
}

pub fn isTypeParam(type_params: ?[]const u8, python_type: []const u8) bool {
    const tp = type_params orelse return false;
    var it = std.mem.splitScalar(u8, tp, ',');
    while (it.next()) |raw_part| {
        var part = std.mem.trim(u8, raw_part, " \t\r\n");
        if (std.mem.indexOfScalar(u8, part, ':')) |c_idx| {
            part = std.mem.trim(u8, part[0..c_idx], " \t");
        }
        if (std.mem.indexOfScalar(u8, part, '=')) |e_idx| {
            part = std.mem.trim(u8, part[0..e_idx], " \t");
        }
        while (part.len > 0 and part[0] == '*') part = part[1..];
        part = std.mem.trim(u8, part, " \t");
        if (part.len > 0 and std.mem.eql(u8, part, python_type)) return true;
    }
    return false;
}

pub fn mapTypeCtx(self: *const Transpiler, type_params: ?[]const u8, python_type: []const u8) []const u8 {
    if (isTypeParam(type_params, python_type)) return "Dynamic";
    if (self.type_aliases.contains(python_type)) return "Dynamic";
    return Transpiler.mapType(python_type);
}

pub fn mapStrictType(python_type: []const u8) []const u8 {
    const t = std.mem.trim(u8, python_type, " \t");
    if (std.mem.startsWith(u8, t, "TypeGuard[") or std.mem.startsWith(u8, t, "typing.TypeGuard[") or
        std.mem.startsWith(u8, t, "TypeIs[") or std.mem.startsWith(u8, t, "typing.TypeIs["))
        return "bool";
    if (std.mem.eql(u8, t, "Sentinel") or std.mem.eql(u8, t, "typing.Sentinel"))
        return "*const u8";
    if (std.mem.startsWith(u8, t, "list[") and std.mem.endsWith(u8, t, "]")) {
        const inner = std.mem.trim(u8, t[5 .. t.len - 1], " \t");
        if (std.mem.eql(u8, inner, "i64") or std.mem.eql(u8, inner, "int")) return "[]i64";
        if (std.mem.eql(u8, inner, "f64") or std.mem.eql(u8, inner, "float")) return "[]f64";
        if (std.mem.eql(u8, inner, "i32")) return "[]i32";
        if (std.mem.eql(u8, inner, "i16")) return "[]i16";
        if (std.mem.eql(u8, inner, "i8")) return "[]i8";
        if (std.mem.eql(u8, inner, "u32")) return "[]u32";
        if (std.mem.eql(u8, inner, "u16")) return "[]u16";
        if (std.mem.eql(u8, inner, "u64")) return "[]u64";
        if (std.mem.eql(u8, inner, "u8")) return "[]u8";
        if (std.mem.eql(u8, inner, "f32")) return "[]f32";
        if (std.mem.eql(u8, inner, "bool")) return "[]bool";
        if (std.mem.eql(u8, inner, "str")) return "[][]const u8";
    }
    return Transpiler.mapType(t);
}

pub fn hasTypeParamRef(type_params: ?[]const u8, d: anytype) bool {
    if (type_params == null) return false;
    for (d.params.items) |p| {
        if (p.type_ann) |ta| {
            if (isTypeParam(type_params, ta)) return true;
        }
    }
    if (d.return_type) |rt| {
        if (isTypeParam(type_params, rt)) return true;
    }
    return false;
}

pub fn findNextSuperOwner(self: *const Transpiler, method_name: []const u8) ?[]const u8 {
    if (self.current_class_mro.len < 2 or self.current_method_owner.len == 0) return null;
    var past_owner = false;
    for (self.current_class_mro) |cls_name| {
        if (!past_owner) {
            if (std.mem.eql(u8, cls_name, self.current_method_owner)) past_owner = true;
            continue;
        }
        const node = self.class_asts.get(cls_name) orelse continue;
        for (node.class_stmt.methods.items) |m| {
            if (m.* == .def_stmt and std.mem.eql(u8, m.def_stmt.name, method_name)) {
                return cls_name;
            }
        }
    }
    return null;
}
