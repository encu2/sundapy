const std = @import("std");
const dynamic = @import("dynamic.zig");
const Dynamic = dynamic.Dynamic;
const DynType = dynamic.DynType;
    pub fn getDynamicItem(self: Dynamic, index: Dynamic) !Dynamic {
        return @import("dynamic_item.zig").getDynamicItem(self, index);
    }
    pub fn getDynamicSlice(self: Dynamic, start: Dynamic, stop: Dynamic, step: Dynamic) !Dynamic {
        return @import("dynamic_item.zig").getDynamicSlice(self, start, stop, step);
    }
    pub fn setDynamicItem(self: Dynamic, index: Dynamic, value: Dynamic) !void {
        return @import("dynamic_item.zig").setDynamicItem(self, index, value);
    }
    pub fn delDynamicItem(self: anytype, index: Dynamic) !void {
        return @import("dynamic_item.zig").delDynamicItem(self, index);
    }
    pub fn dict_delete(self: anytype, key: Dynamic) !void {
        return @import("dynamic_item.zig").delDynamicItem(self, key);
    }
    pub fn list_delete(self: anytype, idx: Dynamic) !void {
        return @import("dynamic_item.zig").delDynamicItem(self, idx);
    }
    pub inline fn setSubscript(self: Dynamic, key: anytype, val: anytype) void {
        const k = if (@TypeOf(key) == Dynamic) key else Dynamic.fromAny(key);
        const v = if (@TypeOf(val) == Dynamic) val else Dynamic.fromAny(val);
        _ = @import("dynamic_item.zig").setDynamicItem(self, k, v) catch {};
    }
    pub inline fn getSubscript(self: Dynamic, key: anytype) Dynamic {
        const k = if (@TypeOf(key) == Dynamic) key else Dynamic.fromAny(key);
        return self.getDynamicItem(k) catch Dynamic.initNone();
    }
    pub inline fn dictSet(self: Dynamic, key: Dynamic, val: Dynamic) !void {
        return @import("dynamic_item.zig").setDynamicItem(self, key, val);
    }
    pub inline fn dictGet(self: Dynamic, key: Dynamic) !?Dynamic {
        if (self.value == .dict_type) {
            return self.value.dict_type.get(key);
        }
        return null;
    }

