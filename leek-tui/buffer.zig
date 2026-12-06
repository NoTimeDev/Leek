const termy = @import("root.zig").termy;
const root = @import("root.zig");
const std = @import("std");
const stdx = @import("root.zig").stdx;
const width = stdx.unicode.width;

pub const Modifier = packed struct(u16) {
    Bold: bool = false,
    Dim: bool = false,
    Italic: bool = false,
    Underline: bool = false,
    DoubleUnderline: bool = false,
    UnderCurled: bool = false,
    UnderDotted: bool = false,
    UnderDashed: bool = false,
    CrossedOut: bool = false,
    _: u7 = 0,
};

pub const CompactStr = extern struct {
    data: extern union {
        ptr: [*]const u8,
        inline_bytes: [8]u8,
    },
    size: usize,
    pub fn stack(sym: []const u8) CompactStr {
        var str: CompactStr = undefined;
        str.size = sym.len;
        @memcpy(str.data.inline_bytes[0..sym.len], sym);
        return str;
    }

    pub fn heap(sym: []const u8, allocator: std.mem.Allocator) !CompactStr {
        const copy = try allocator.dupe(u8, sym);
        return .{
            .data = .{
                .ptr = copy.ptr,
            },
            .size = sym.len,
        };
    }

    pub fn init(sym: []const u8, allocator: std.mem.Allocator) !CompactStr {
        if (sym.len <= 8) {
            return stack(sym);
        }
        return heap(sym, allocator);
    }

    pub fn deinit(self: *CompactStr, allocator: std.mem.Allocator) void {
        if (self.size > 8) {
            allocator.free(self.data.ptr[0..self.size]);
        }
    }

    pub fn slice(self: *const CompactStr) []const u8 {
        if (self.size > 8) {
            return self.data.ptr[0..self.size];
        }
        return self.data.inline_bytes[0..self.size];
    }
};

comptime {
    std.debug.assert(@sizeOf(CompactStr) == @sizeOf([]const u8));
}

pub const Cell = struct {
    /// A grapheme cluster
    symbol: CompactStr,
    width: u2,
    bg: termy.Style.Color,
    fg: termy.Style.Color,
    uc: termy.Style.Color,
    mod: Modifier,

    pub fn empty() Cell {
        return .{
            .symbol = .stack(" "),
            .width = 1,
            .bg = .Reset,
            .fg = .Reset,
            .uc = .Reset,
            .mod = .{},
        };
    }

    pub fn eq(self: *const Cell, other: *const Cell) bool {
        return std.mem.eql(u8, self.symbol.slice(), other.symbol.slice()) and
            std.meta.eql(self.bg, other.bg) and
            std.meta.eql(self.fg, other.fg) and
            std.meta.eql(self.uc, other.uc) and
            self.mod == other.mod;
    }

    //----I Love Chaining----

    ///Allocator must be used in Buffer, and in previous setSymbol calls
    pub fn setSymbol(self: *Cell, sym: []const u8, allocator: std.mem.Allocator) *Cell {
        if (!std.mem.eql(u8, self.symbol.slice(), sym)) {
            self.symbol.deinit(allocator);
            self.symbol = CompactStr.init(sym, allocator) catch CompactStr.stack(" ");
            self.width = width.graphemeWidth(sym, false) catch 1;
        }
        return self;
    }

    ///Allocator must be used in Buffer, and in previous setSymbol calls
    pub fn setSymbolFromChar(self: *Cell, ch: u21, allocator: std.mem.Allocator) *Cell {
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(ch, &buf) catch {
            self.symbol.deinit(allocator);
            self.symbol = .stack(" ");
            return self;
        };
        return self.setSymbol(buf[0..len], allocator);
    }

    pub fn deinit(self: *Cell, allocator: std.mem.Allocator) void {
        self.symbol.deinit(allocator);
    }

    pub fn setBg(self: *Cell, bg: termy.Style.Color) *Cell {
        self.bg = bg;
        return self;
    }

    pub fn setUc(self: *Cell, uc: termy.Style.Color) *Cell {
        self.uc = uc;
        return self;
    }

    pub fn setFg(self: *Cell, fg: termy.Style.Color) *Cell {
        self.fg = fg;
        return self;
    }

    pub fn setMod(self: *Cell, mod: Modifier) *Cell {
        self.mod = mod;
        return self;
    }
};

pub const Buffer = struct {
    allocator: std.mem.Allocator,
    cells: std.ArrayList(Cell),
    size: root.Rect,

    pub fn init(allocator: std.mem.Allocator, size: root.Rect) !Buffer {
        var cells: std.ArrayList(Cell) = .empty;
        cells.appendNTimes(allocator, .empty(), size.width * size.height) catch |err| {
            stdx.err = "Failed to init buffer";
            return err;
        };
        return .{
            .allocator = allocator,
            .size = size,
            .cells = cells,
        };
    }

    /// clears a buffer
    pub inline fn clear(self: *Buffer) void {
        for (self.cells.items) |*cell| {
            cell.symbol.deinit(self.allocator);
            cell.* = .empty();
        }
    }

    /// Resizes the buffer
    pub fn resize(self: *Buffer, size: root.Rect) !void {
        const area = size.width * size.height;
        stdx.err = "Failed to resize internal buffer";
        if (self.cells.items.len > area) {
            for (self.cells.items[area..]) |*cell| {
                cell.deinit(self.allocator);
            }
            try self.cells.shrinkAndFreePrecise(self.allocator, area);
        } else if (self.cells.items.len < area) {
            try self.cells.appendNTimes(self.allocator, .empty(), area - self.cells.items.len);
        }
        self.size = size;
        stdx.err = null;
        self.clear();
    }

    /// This trusts the programmer, anything outside the bounds of the array is undefined behaviour
    pub inline fn get(self: *Buffer, x: u16, y: u16) *Cell {
        return &self.cells.items[x + (y * self.size.width)];
    }

    pub const Diff = struct {
        x: u16,
        y: u16,
        continuation: bool = false,
        cell: *const Cell,
    };

    /// Returns the cells that need to be drawn
    pub fn diffs(self: *const Buffer, allocator: std.mem.Allocator, other: *const Buffer) !std.ArrayList(Diff) {
        var difs: std.ArrayList(Diff) = .empty;
        var idx: usize = 0;
        var invalidate: usize = 0;
        var continuation: usize = 0;

        while (idx < self.cells.items.len) {
            const cur = &self.cells.items[idx];
            const prev = &other.cells.items[idx];

            stdx.err = "Failed to get grapheme size";
            const cs = cur.symbol.slice();

            const cw = cur.width;
            const pw = prev.width;
            stdx.err = null;

            const is_continuation = continuation > 0;
            const changed = !cur.eq(prev);
            if (changed or invalidate > 0) {
                const x = idx % self.size.width;
                const y = idx / self.size.width;
                difs.append(allocator, .{
                    .x = @intCast(x + 1),
                    .y = @intCast(y + 1),
                    .continuation = is_continuation,
                    .cell = cur,
                }) catch |err| {
                    stdx.err = "Failed to diff";
                    return err;
                };
            }
            if (continuation > 0) {
                continuation -= 1;
            }

            if (!std.mem.eql(u8, cs, " ") and cw > 1) {
                continuation = cw - 1;
            }

            if (changed) {
                invalidate = @max(cw, pw) - 1;
            } else if (invalidate > 0) {
                invalidate -= 1;
            }
            idx += 1;
        }
        return difs;
    }
    pub fn deinit(self: *Buffer) void {
        for (self.cells.items) |*c| {
            c.deinit(self.allocator);
        }
        self.cells.deinit(self.allocator);
    }
};
