const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

const MAX_XML_DEPTH: usize = 256;

fn elem_get(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    if (a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const attrib = s.get(Dynamic.initStr("attrib")) orelse return if (a.len > 2) a[2] else Dynamic.initNone();
    if (attrib.value == .dict_type) {
        if (attrib.value.dict_type.get(a[1])) |v| return v;
    }
    return if (a.len > 2) a[2] else Dynamic.initNone();
}

fn elem_find(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    if (a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const target_tag = toSlice(a[1]);
    const children_dyn = s.get(Dynamic.initStr("_children")) orelse return Dynamic.initNone();
    if (children_dyn.value == .list_type) {
        for (children_dyn.value.list_type.items.items) |child| {
            if (child.value == .dict_type) {
                const child_tag = toSlice(child.value.dict_type.get(Dynamic.initStr("tag")) orelse Dynamic.initStr(""));
                if (std.mem.eql(u8, target_tag, "*") or std.mem.eql(u8, target_tag, child_tag)) {
                    return child;
                }
            }
        }
    }
    return Dynamic.initNone();
}

fn elem_findall(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    if (a[0].value != .dict_type) return error.TypeError;
    const s = a[0].value.dict_type;
    const target_tag = toSlice(a[1]);
    const children_dyn = s.get(Dynamic.initStr("_children")) orelse return Dynamic.initList(.empty);
    var res = std.ArrayList(Dynamic).empty;
    if (children_dyn.value == .list_type) {
        for (children_dyn.value.list_type.items.items) |child| {
            if (child.value == .dict_type) {
                const child_tag = toSlice(child.value.dict_type.get(Dynamic.initStr("tag")) orelse Dynamic.initStr(""));
                if (std.mem.eql(u8, target_tag, "*") or std.mem.eql(u8, target_tag, child_tag)) {
                    try res.append(alloc, child);
                }
            }
        }
    }
    return Dynamic.initList(res);
}

pub fn Element(tag_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const tag = toSlice(Dynamic.fromAny(tag_arg));
    var d = Dynamic.initDict(alloc);
    d.setSubscript(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    d.setSubscript(Dynamic.initStr("tag"), Dynamic.initStr(alloc.dupe(u8, tag) catch tag));
    d.setSubscript(Dynamic.initStr("text"), Dynamic.initStr(""));
    d.setSubscript(Dynamic.initStr("attrib"), Dynamic.initDict(alloc));
    d.setSubscript(Dynamic.initStr("_children"), Dynamic.initList(.empty));
    d.setSubscript(Dynamic.initStr("get"), Dynamic{ .value = .{ .func_type_slice = elem_get } });
    d.setSubscript(Dynamic.initStr("find"), Dynamic{ .value = .{ .func_type_slice = elem_find } });
    d.setSubscript(Dynamic.initStr("findall"), Dynamic{ .value = .{ .func_type_slice = elem_findall } });
    return d;
}

pub fn SubElement(parent_arg: anytype, tag_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const child = Element(tag_arg);
    const parent = Dynamic.fromAny(parent_arg);
    if (parent.value == .dict_type) {
        if (parent.value.dict_type.get(Dynamic.initStr("_children"))) |children_dyn| {
            if (children_dyn.value == .list_type) {
                var l = children_dyn.value.list_type;
                l.items.append(alloc, child) catch {};
                parent.value.dict_type.put(Dynamic.initStr("_children"), Dynamic{ .value = .{ .list_type = l } }) catch {};
            }
        }
    }
    return child;
}

fn parseAttributes(alloc: std.mem.Allocator, attr_str: []const u8, attrib_dict: *Dynamic) void {
    var i: usize = 0;
    while (i < attr_str.len) {
        while (i < attr_str.len and (attr_str[i] == ' ' or attr_str[i] == '\t' or attr_str[i] == '\r' or attr_str[i] == '\n')) : (i += 1) {}
        if (i >= attr_str.len) break;
        const k_start = i;
        while (i < attr_str.len and attr_str[i] != '=' and attr_str[i] != ' ' and attr_str[i] != '>') : (i += 1) {}
        const k_name = attr_str[k_start..i];
        while (i < attr_str.len and attr_str[i] != '=') : (i += 1) {}
        if (i < attr_str.len and attr_str[i] == '=') i += 1;
        while (i < attr_str.len and (attr_str[i] == ' ' or attr_str[i] == '\t')) : (i += 1) {}
        var val: []const u8 = "";
        if (i < attr_str.len and (attr_str[i] == '"' or attr_str[i] == '\'')) {
            const quote = attr_str[i];
            i += 1;
            const v_start = i;
            while (i < attr_str.len and attr_str[i] != quote) : (i += 1) {}
            val = attr_str[v_start..i];
            if (i < attr_str.len and attr_str[i] == quote) i += 1;
        }
        attrib_dict.setSubscript(Dynamic.initStr(alloc.dupe(u8, k_name) catch k_name), Dynamic.initStr(alloc.dupe(u8, val) catch val));
    }
}

fn findCloseTag(haystack: []const u8, tag_name: []const u8, last: bool) ?usize {
    if (tag_name.len == 0) return null;
    var i: usize = 0;
    var found: ?usize = null;
    while (std.mem.indexOfPos(u8, haystack, i, "</")) |pos| {
        const name_start = pos + 2;
        if (haystack.len - name_start > tag_name.len and
            std.mem.eql(u8, haystack[name_start .. name_start + tag_name.len], tag_name) and
            haystack[name_start + tag_name.len] == '>')
        {
            if (!last) return pos;
            found = pos;
        }
        i = name_start;
    }
    return found;
}

fn appendXmlEscaped(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8, is_attr: bool) void {
    for (s) |c| {
        switch (c) {
            '&' => out.appendSlice(alloc, "&amp;") catch {},
            '<' => out.appendSlice(alloc, "&lt;") catch {},
            '>' => out.appendSlice(alloc, "&gt;") catch {},
            '"' => if (is_attr) out.appendSlice(alloc, "&quot;") catch {} else out.append(alloc, '"') catch {},
            else => out.append(alloc, c) catch {},
        }
    }
}

fn parseNode(alloc: std.mem.Allocator, xml_text: []const u8, depth: usize) ?Dynamic {
    if (depth >= MAX_XML_DEPTH) return null;
    if (xml_text.len == 0 or xml_text[0] != '<') return null;
    const close_gt = std.mem.indexOfScalar(u8, xml_text, '>') orelse return null;
    const tag_header = xml_text[1..close_gt];
    var tag_name: []const u8 = tag_header;
    var attr_part: []const u8 = "";
    if (std.mem.indexOfScalar(u8, tag_header, ' ')) |sp| {
        tag_name = tag_header[0..sp];
        attr_part = tag_header[sp + 1 ..];
    }
    const is_self_closing = std.mem.endsWith(u8, tag_name, "/") or std.mem.endsWith(u8, attr_part, "/");
    if (std.mem.endsWith(u8, tag_name, "/")) tag_name = tag_name[0 .. tag_name.len - 1];
    if (std.mem.endsWith(u8, attr_part, "/")) attr_part = attr_part[0 .. attr_part.len - 1];

    var elem = Element(Dynamic.initStr(alloc.dupe(u8, tag_name) catch tag_name));
    var attrib_d = elem.value.dict_type.get(Dynamic.initStr("attrib")).?;
    parseAttributes(alloc, attr_part, &attrib_d);
    elem.setSubscript(Dynamic.initStr("attrib"), attrib_d);

    if (is_self_closing) return elem;

    const close_pos = findCloseTag(xml_text[close_gt + 1 ..], tag_name, true) orelse return elem;
    const inner_content = xml_text[close_gt + 1 .. close_gt + 1 + close_pos];

    var children_list = std.ArrayList(Dynamic).empty;
    var cursor: usize = 0;
    var first_text: []const u8 = "";

    while (cursor < inner_content.len) {
        if (std.mem.indexOfScalar(u8, inner_content[cursor..], '<')) |rel_start| {
            const start = cursor + rel_start;
            if (cursor == 0 and rel_start > 0) {
                first_text = inner_content[0..start];
            }
            if (start + 1 >= inner_content.len or inner_content[start + 1] == '/') break;
            const child_close_gt = std.mem.indexOfScalar(u8, inner_content[start..], '>') orelse break;
            const c_header = inner_content[start + 1 .. start + child_close_gt];
            var c_name = c_header;
            if (std.mem.indexOfScalar(u8, c_header, ' ')) |sp| c_name = c_header[0..sp];
            if (std.mem.endsWith(u8, c_name, "/")) c_name = c_name[0 .. c_name.len - 1];

            const c_close_len = 3 + c_name.len;
            const c_end_rel = findCloseTag(inner_content[start..], c_name, false);
            const child_len = if (c_end_rel) |er| er + c_close_len else child_close_gt + 1;
            const child_chunk = inner_content[start .. start + child_len];
            if (parseNode(alloc, child_chunk, depth + 1)) |child_node| {
                children_list.append(alloc, child_node) catch {};
            }
            cursor = start + child_len;
        } else {
            if (cursor == 0) first_text = inner_content;
            break;
        }
    }

    if (children_list.items.len == 0) {
        elem.setSubscript(Dynamic.initStr("text"), Dynamic.initStr(alloc.dupe(u8, inner_content) catch inner_content));
    } else {
        elem.setSubscript(Dynamic.initStr("text"), Dynamic.initStr(alloc.dupe(u8, first_text) catch first_text));
        elem.setSubscript(Dynamic.initStr("_children"), Dynamic.initList(children_list));
    }
    return elem;
}

fn containsIgnoreCase(haystack: []const u8, needle_lower: []const u8) bool {
    if (needle_lower.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle_lower.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle_lower.len], needle_lower)) return true;
    }
    return false;
}

fn parseXmlChecked(raw: []const u8) !Dynamic {
    if (containsIgnoreCase(raw, "<!doctype") or
        containsIgnoreCase(raw, "<!entity"))
    {
        return error.XmlParseError;
    }
    const alloc = std.heap.c_allocator;
    var trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.startsWith(u8, trimmed, "<?xml")) {
        if (std.mem.indexOf(u8, trimmed, "?>")) |pi_end| {
            trimmed = std.mem.trim(u8, trimmed[pi_end + 2 ..], " \t\r\n");
        }
    }
    return parseNode(alloc, trimmed, 0) orelse Element(Dynamic.initStr("root"));
}

pub fn fromstring(text_arg: anytype) Dynamic {
    const raw = toSlice(Dynamic.fromAny(text_arg));
    return parseXmlChecked(raw) catch Element(Dynamic.initStr("root"));
}

fn serializeNode(alloc: std.mem.Allocator, elem: Dynamic, out: *std.ArrayList(u8), depth: usize) void {
    if (depth >= MAX_XML_DEPTH or elem.value != .dict_type) return;
    const tag = toSlice(elem.getSubscript(Dynamic.initStr("tag")));
    const text = toSlice(elem.getSubscript(Dynamic.initStr("text")));
    out.append(alloc, '<') catch {};
    out.appendSlice(alloc, tag) catch {};
    if (elem.value.dict_type.get(Dynamic.initStr("attrib"))) |attrib_dyn| {
        if (attrib_dyn.value == .dict_type) {
            attrib_dyn.value.dict_type.lock();
            defer attrib_dyn.value.dict_type.unlock();
            var it = attrib_dyn.value.dict_type.map.iterator();
            while (it.next()) |entry| {
                out.append(alloc, ' ') catch {};
                out.appendSlice(alloc, toSlice(entry.value_ptr.key)) catch {};
                out.appendSlice(alloc, "=\"") catch {};
                appendXmlEscaped(alloc, out, toSlice(entry.value_ptr.value), true);
                out.append(alloc, '"') catch {};
            }
        }
    }
    out.append(alloc, '>') catch {};
    appendXmlEscaped(alloc, out, text, false);
    if (elem.value.dict_type.get(Dynamic.initStr("_children"))) |children_dyn| {
        if (children_dyn.value == .list_type) {
            for (children_dyn.value.list_type.items.items) |child| {
                serializeNode(alloc, child, out, depth + 1);
            }
        }
    }
    out.appendSlice(alloc, "</") catch {};
    out.appendSlice(alloc, tag) catch {};
    out.append(alloc, '>') catch {};
}

pub fn tostring(elem_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const elem = Dynamic.fromAny(elem_arg);
    var out = std.ArrayList(u8).empty;
    serializeNode(alloc, elem, &out, 0);
    return Dynamic.initStr(out.toOwnedSlice(alloc) catch "");
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "Element")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return Element(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "SubElement")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return SubElement(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "fromstring")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return parseXmlChecked(toSlice(a[0])); } }.f } };
    if (std.mem.eql(u8, attr, "tostring")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 1) return error.TypeError; return tostring(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
