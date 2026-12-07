const std = @import("std");
const leek = @import("leek");
const stdx = leek.stdx;
const tui = leek.tui;

pub const Rect = struct {
    x: u16 = 0,
    y: u16 = 0,
    width: u16 = 0,
    height: u16 = 0,

    pub inline fn fromTui(rect: tui.Rect) Rect {
        return .{
            .width = rect.width,
            .height = rect.height,
            .x = rect.x,
            .y = rect.y,
        };
    }

    pub inline fn toTui(rect: Rect) tui.Rect {
        return .{
            .width = rect.width,
            .height = rect.height,
            .x = rect.x,
            .y = rect.y,
        };
    }

    pub inline fn contains(self: *const Rect, x: u16, y: u16) bool {
        return x >= self.x and x < self.x + self.width and
            y >= self.y and y < self.y + self.height;
    }
};

pub const Pane = struct {
    rect: Rect,
    idx: usize,
    id: usize,
    parent: ?*Layout = null,
    position: enum {
        Left,
        Right,
        None,
    } = .None,
    state: enum {
        Floating,
        Tiled,
        Hidden,
    } = .Tiled,
};

pub const Layout = union(enum) {
    horizontal: struct {
        top: *Layout,
        bottom: *Layout,
    },
    vertical: struct { left: *Layout, right: *Layout },
    pane: Pane,

    pub fn find(self: *Layout, x: u16, y: u16) usize{
        const MAX = std.math.maxInt(u64);
        switch (self.*) {
            .horizontal => |h|{
                const b = h.bottom.find(x, y);
                if(b != MAX) return b;
                return h.top.find(x, y);
            },
            .vertical => |v|{
                const b = v.left.find(x, y);
                if(b != MAX) return b;
                return v.right.find(x, y);
            },
            .pane => |p|{
                if(p.rect.contains(x, y)) return p.id;
                return MAX;
            }
        }
    }
    pub fn deinit(self: *Layout, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .horizontal => |h| {
                h.top.deinit(allocator);
                h.bottom.deinit(allocator);
            },
            .vertical => |v| {
                v.left.deinit(allocator);
                v.right.deinit(allocator);
            },
            else => {},
        }
        allocator.destroy(self);
    }
};

/// Decides the order in which things should be rendered
/// Manages panes
pub const Compositor = struct {
    allocator: std.mem.Allocator,
    root: *Layout,

    hidden: std.ArrayList(Rect) = .empty,
    floating: std.ArrayList(Rect) = .empty,
    tiled: std.ArrayList(Rect),

    panes: std.ArrayList(Rect) = .empty,
    size: Rect,
    min: Rect,
    ids: usize,

    pub fn init(allocator: std.mem.Allocator, size: Rect, min: Rect) !Compositor {
        const r = try allocator.create(Layout);
        r.* = .{ .pane = .{ .idx = 0, .id = 0, .rect = size } };

        if (min.height > size.height or min.width > size.width) return error.PaneSmallerThanMinimum;
        var a = std.ArrayList(Rect).empty;
        try a.append(allocator, r.pane.rect);
        return .{
            .allocator = allocator,
            .root = r,
            .size = size,
            .min = min,
            .ids = 0,
            .tiled = a,
        };
    }

    pub fn find(self: *Compositor, x: u16, y: u16) !usize{
        if(!self.size.contains(x, y)) return error.NoSuchPosition;
        return self.root.find(x, y);
    }

    pub fn horizontalSplit(self: *Compositor, id: usize) !void {
        if (!try self.splitHorizontal(self.root, id)) {
            return error.NoSuchFrame;
        }
    }

    pub fn verticalSplit(self: *Compositor, id: usize) !void {
        if (!try self.splitVertical(self.root, id)) {
            return error.NoSuchFrame;
        }
    }

    fn splitVertical(self: *Compositor, layout: *Layout, id: usize) !bool {
        switch (layout.*) {
            .horizontal => |h| {
                if (try self.splitVertical(h.top, id)) return true;
                return self.splitVertical(h.bottom, id);
            },
            .vertical => |v| {
                if (try self.splitVertical(v.left, id)) return true;
                return self.splitVertical(v.right, id);
            },
            .pane => |p| {
                if (p.state != .Tiled) return error.NonTiledPane;

                if (p.id != id) return false;
                const left_width = @divTrunc(p.rect.width, 2);

                const left = try self.allocator.create(Layout);
                const right = try self.allocator.create(Layout);

                left.* = layout.*;
                right.* = layout.*;
                if (left_width < self.min.width or left.pane.rect.width - left_width < self.min.width) return error.PaneSmallerThanMinimum;

                self.ids += 1;
                right.pane.id = self.ids;
                right.pane.idx = self.tiled.items.len;

                right.pane.rect.x += left_width;
                right.pane.rect.width = left.pane.rect.width - left_width;

                left.pane.rect.width = left_width;
                try self.tiled.append(self.allocator, right.pane.rect);

                self.tiled.items[left.pane.idx] = left.pane.rect;
                layout.* = .{ .vertical = .{
                    .left = left,
                    .right = right,
                } };
                return true;
            },
        }
    }
    fn splitHorizontal(self: *Compositor, layout: *Layout, id: usize) !bool {
        switch (layout.*) {
            .horizontal => |h| {
                if (try self.splitHorizontal(h.top, id)) return true;
                return self.splitHorizontal(h.bottom, id);
            },
            .vertical => |v| {
                if (try self.splitHorizontal(v.left, id)) return true;
                return self.splitHorizontal(v.right, id);
            },
            .pane => |p| {
                if (p.state != .Tiled) return error.NonTiledPane;

                if (p.id != id) return false;
                const top_height = @divTrunc(p.rect.height, 2);

                const top = try self.allocator.create(Layout);
                const bottom = try self.allocator.create(Layout);

                top.* = layout.*;
                bottom.* = layout.*;
                if (top_height < self.min.height or top.pane.rect.height - top_height < self.min.height) return error.PaneSmallerThanMinimum;

                self.ids += 1;
                bottom.pane.id = self.ids;
                bottom.pane.idx = self.tiled.items.len;

                bottom.pane.rect.y += top_height;
                bottom.pane.rect.height = top.pane.rect.height - top_height;

                top.pane.rect.height = top_height;
                try self.tiled.append(self.allocator, bottom.pane.rect);

                self.tiled.items[top.pane.idx] = top.pane.rect;
                layout.* = .{ .horizontal = .{
                    .top = top,
                    .bottom = bottom,
                } };
                return true;
            },
        }
    }

    pub fn deinit(self: *Compositor) void {
        self.root.deinit(self.allocator);
        self.tiled.deinit(self.allocator);
        self.floating.deinit(self.allocator);
        self.hidden.deinit(self.allocator);
        self.panes.deinit(self.allocator);
    }

    pub fn get(self: *Compositor, id: usize) !Rect {
        if (self.root.find(id)) |p| return p else return error.NoSuchPane;
    }

    pub fn getRects(self: *Compositor) ![]Rect {
        self.panes.clearRetainingCapacity();
        try self.panes.appendSlice(self.allocator, self.tiled.items);
        try self.panes.appendSlice(self.allocator, self.floating.items);
        return self.panes.items;
    }
};
