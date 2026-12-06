const std = @import("std");

const CHILDREN_SIZE = 4;
const Piece = struct {
    source: enum(u1) {
        original,
        additional,
    } = .additional,
    start: usize = 0,
    end: usize = 0,
};

const Summary = struct {
    byte_size: usize = 0,
};

const Internal = struct {
    children: [CHILDREN_SIZE]*Node = undefined,
    size: u8 = 0,
};

const Node = struct {
    parent: ?*Node = null,
    sum: Summary = .{},
    idx: usize = 0,
    node: union(enum) {
        piece: Piece,
        internal: Internal,
    },

    pub fn deinit(self: *Node, allocator: std.mem.Allocator) void {
        switch (self.node) {
            .internal => |*inter| {
                for (inter.children[0..inter.size]) |child| {
                    child.deinit(allocator);
                }
            },
            else => {},
        }
        allocator.destroy(self);
    }

    fn debugPrint(
        self: *const Node,
        original: []const u8,
        additional: []const u8,
        depth: usize,
        is_last: bool,
    ) void {
        for (0..depth) |_| {
            std.debug.print("    ", .{});
        }

        if (depth != 0) {
            std.debug.print("{s}", .{
                if (is_last) "└── " else "├── ",
            });
        }

        switch (self.node) {
            .piece => |piece| {
                const source = switch (piece.source) {
                    .original => original,
                    .additional => additional,
                };

                const text = source[piece.start..piece.end];

                std.debug.print(
                    "Piece [source={s}] start={d} end={d} bytes={d} idx={d}\n",
                    .{
                        @tagName(piece.source),
                        piece.start,
                        piece.end,
                        piece.end - piece.start,
                        self.idx,
                    },
                );

                for (0..depth + 1) |_| {
                    std.debug.print("    ", .{});
                }

                std.debug.print("└── \"{s}\"\n", .{text});
            },

            .internal => |internal| {
                std.debug.print(
                    "Internal [{d}/{d}] bytes={d} idx={d}\n",
                    .{
                        internal.size,
                        CHILDREN_SIZE,
                        self.sum.byte_size,
                        self.idx,
                    },
                );

                for (internal.children[0..internal.size], 0..) |child, i| {
                    child.debugPrint(
                        original,
                        additional,
                        depth + 1,
                        i == internal.size - 1,
                    );
                }
            },
        }
    }
};

/// A slice into a piece, the data here is not Owned and can become invalid after deletions in the tree
pub const Slice = struct {
    start: usize,
    end: usize,
    pos: usize,
    parent: *PieceTree,

    /// Gets the next chunk in a slice
    pub fn nextChunk(self: *Slice) ?[]const u8 {
        if (self.pos >= self.end) return null;

        const info = self.parent.getChunkOf(self.pos);
        const piece = info.piece;
        const idx = piece.start + info.pos;

        const size = @min(self.end - self.pos, piece.end - idx);
        self.pos += size;

        return if (piece.source == .original)
            self.parent.original[idx .. idx + size]
        else
            self.parent.additional.items[idx .. idx + size];
    }

    /// Turns a slice into an owned string 
    pub fn toStr(self: *const Slice, allocator: std.mem.Allocator) ![]u8 {
        var save = self.*;
        save.pos = self.start;

        const result = try allocator.alloc(u8, save.end - save.start);
        errdefer allocator.free(result);

        var offset: usize = 0;

        while (save.nextChunk()) |chunk| {
            @memcpy(result[offset..][0..chunk.len], chunk);
            offset += chunk.len;
        }

        return result;
    }
};

/// Turns a string into piece making for fast insertions and deletions
pub const PieceTree = struct {
    allocator: std.mem.Allocator,
    original: []const u8,
    lines: std.ArrayList(usize),
    additional: std.ArrayList(u8),
    root: *Node,
    alloc: usize = 0,

    /// Creates an empty PieceTree
    pub fn init(allocator: std.mem.Allocator) !PieceTree {
        return fromStr(allocator, "");
    }

    /// Creates a PieceTree from a string
    /// The string will now be owned by the PieceTree 
    pub fn fromStr(allocator: std.mem.Allocator, str: []const u8) !PieceTree {
        const root = try allocator.create(Node);
        root.* = .{
            .node = .{
                .internal = .{
                    .size = 1,
                },
            },
            .sum = .{
                .byte_size = str.len,
            },
        };

        const piece = try allocator.create(Node);
        piece.* = .{
            .node = .{
                .piece = .{
                    .source = .original,
                    .end = str.len,
                },
            },
            .sum = .{
                .byte_size = str.len,
            },
            .parent = root,
        };

        root.node.internal.children[0] = piece;
        var a = std.ArrayList(usize).empty;
        try a.append(allocator, 0);
        return .{
            .allocator = allocator,
            .original = str,
            .additional = .empty,
            .lines = a,
            .root = root,
            .alloc = @sizeOf(Node) * 2,
        };
    }

    pub fn deinit(self: *PieceTree) void {
        self.root.deinit(self.allocator);
        self.allocator.free(self.original);
        self.additional.deinit(self.allocator);
        self.lines.deinit(self.allocator);
    }

    /// Returns the byte length of the string 
    pub inline fn len(self: *PieceTree) usize {
        return self.root.sum.byte_size;
    }

    /// Turns a line into a byte index 
    pub inline fn lineToIdx(self: *PieceTree, line: usize) !usize {
        if (line > self.lines.items.len) return error.InvalidLine;
        return self.lines.items[line];
    }

    /// Finds what line an index is in 
    pub fn idxToLine(self: *PieceTree, idx: usize) !usize {
        if (idx > self.root.sum.byte_size) return error.InvalidIndex;
        var lo: usize = 0;
        var hi: usize = self.lines.items.len;

        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.lines.items[mid] <= idx) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        return self.lines.items[lo - 1];
    }

    /// Creates a slice from two points in the string 
    pub fn slice(self: *PieceTree, start: usize, end: usize) !Slice {
        if (start > end) return error.InvalidRange;
        if (start > self.root.sum.byte_size or end > self.root.sum.byte_size) return error.InvalidIndex;
        return .{
            .start = start,
            .end = end,
            .pos = start,
            .parent = self,
        };
    }

    /// Gets the chunk an index belongs to
    pub fn getChunkOf(self: *PieceTree, pos: usize) struct {
        piece: Piece,
        pos: usize,
    } {
        var cur = self.root;
        var remaining = pos;
        while (true) {
            switch (cur.node) {
                .internal => |*inter| {
                    for (inter.children[0..inter.size]) |child| {
                        if (child.sum.byte_size > remaining) {
                            cur = child;
                            break;
                        }
                        remaining -= child.sum.byte_size;
                    }
                },
                else => break,
            }
        }
        return .{ .pos = remaining, .piece = cur.node.piece };
    }
   
    /// Compacts the tree into one piece
    pub fn compactToOriginal(self: *PieceTree) !void {
        var x: usize = 0;
        const tmp_str = try self.allocator.alloc(u8, self.root.sum.byte_size);
        addto(self.additional.items, self.original, self.root, tmp_str, &x);
        self.root.deinit(self.allocator);
        self.allocator.free(self.original);
        self.additional.deinit(self.allocator);

        const root = try self.allocator.create(Node);
        root.* = .{
            .node = .{
                .internal = .{
                    .size = 1,
                },
            },
            .sum = .{
                .byte_size = tmp_str.len,
            },
        };

        const piece = try self.allocator.create(Node);
        piece.* = .{
            .node = .{
                .piece = .{
                    .source = .original,
                    .end = tmp_str.len,
                },
            },
            .sum = .{
                .byte_size = tmp_str.len,
            },
            .parent = root,
        };
        root.node.internal.children[0] = piece;
        self.root = root;
        self.original = tmp_str;
        self.additional = .empty;
        self.alloc = @sizeOf(Node) * 2;
    }

    /// Deletes a range in the tree
    pub fn delete(self: *PieceTree, start: usize, end: usize) !void {
        if (start > end) return error.InvalidRange;
        if (start > self.root.sum.byte_size or end > self.root.sum.byte_size) return error.InvalidIndex;
        try self.remLines(start, end);

        _ = try self.deleteNode(self.root, start, end);
        const MIN_THRESHOLD: usize = 1024 * 1024;
        const RATIO: f64 = 0.05;

        const overhead = self.alloc + self.additional.capacity;
        const document_size = self.root.sum.byte_size;
        const threshold = @max(
            MIN_THRESHOLD,
            @as(usize, @intFromFloat(
                @as(f64, @floatFromInt(document_size)) * RATIO,
            )),
        );

        if (overhead >= threshold) try self.compactToOriginal();
    }

    /// Insert a string into the tree
    pub fn insert(self: *PieceTree, idx: usize, str: []const u8) !void {
        if (idx > self.root.sum.byte_size) return error.InvalidIndex;
        var l = try self.lineInString(idx, str);
        try self.addLines(idx, str.len, &l);

        var cur = self.root;
        var remaining = idx;

        while (true) {
            switch (cur.node) {
                .internal => |*inter| {
                    cur.sum.byte_size += str.len;
                    for (inter.children[0..inter.size]) |child| {
                        if (child.sum.byte_size >= remaining) {
                            cur = child;
                            break;
                        }
                        remaining -= child.sum.byte_size;
                    }
                },
                else => break,
            }
        }
        const start = self.additional.items.len;
        try self.additional.appendSlice(self.allocator, str);
        const end = self.additional.items.len;

        const piece = &cur.node.piece;
        var p = cur.parent orelse unreachable;
        var parent = &p.node.internal;
        p.sum.byte_size -= str.len;

        if (remaining == 0) {
            if (parent.size + 1 > CHILDREN_SIZE) {
                p.sum.byte_size += str.len;
                try self.splitNode(p, @divTrunc(parent.size, 2));
                p = cur.parent orelse unreachable;
                parent = &p.node.internal;
            }
            std.mem.copyBackwards(*Node, parent.children[cur.idx + 2 .. parent.size + 1], parent.children[cur.idx + 1 .. parent.size]);
            for (parent.children[cur.idx + 2 .. parent.size + 1], cur.idx + 2..) |child, i| {
                child.idx = @intCast(i);
            }
            const new = try self.allocator.create(Node);
            new.* = .{ .node = .{ .piece = .{
                .source = .additional,
                .start = start,
                .end = end,
            } }, .sum = .{ .byte_size = str.len }, .idx = cur.idx, .parent = p };
            self.alloc += @sizeOf(Node);
            parent.children[cur.idx] = new;
            parent.children[cur.idx + 1] = cur;
            cur.idx += 1;
            parent.size += 1;
        } else if (remaining + piece.start == piece.end) {
            if (parent.size + 1 > CHILDREN_SIZE) {
                p.sum.byte_size += str.len;
                try self.splitNode(p, @divTrunc(parent.size, 2));
                p = cur.parent orelse unreachable;
                parent = &p.node.internal;
            }
            std.mem.copyBackwards(*Node, parent.children[cur.idx + 2 .. parent.size + 1], parent.children[cur.idx + 1 .. parent.size]);
            for (parent.children[cur.idx + 2 .. parent.size + 1], cur.idx + 2..) |child, i| {
                child.idx = @intCast(i);
            }
            const new = try self.allocator.create(Node);
            self.alloc += @sizeOf(Node);
            new.* = .{ .node = .{ .piece = .{
                .source = .additional,
                .start = start,
                .end = end,
            } }, .sum = .{ .byte_size = str.len }, .idx = cur.idx + 1, .parent = p };
            parent.children[cur.idx + 1] = new;
            parent.size += 1;
        } else {
            if (parent.size + 2 > CHILDREN_SIZE) {
                p.sum.byte_size += str.len;
                try self.splitNode(p, @divTrunc(parent.size, 2));
                p = cur.parent orelse unreachable;
                parent = &p.node.internal;
            }
            std.mem.copyBackwards(*Node, parent.children[cur.idx + 3 .. parent.size + 2], parent.children[cur.idx + 1 .. parent.size]);
            for (parent.children[cur.idx + 3 .. parent.size + 2], cur.idx + 3..) |child, i| {
                child.idx = @intCast(i);
            }
            const new = try self.allocator.create(Node);
            const post = try self.allocator.create(Node);
            post.* = cur.*;
            post.idx += 2;
            post.node.piece.start = piece.start + remaining;
            piece.end = piece.start + remaining;

            cur.sum.byte_size = piece.end - piece.start;
            post.sum.byte_size = post.node.piece.end - post.node.piece.start;
            new.* = .{ .node = .{ .piece = .{
                .source = .additional,
                .start = start,
                .end = end,
            } }, .sum = .{ .byte_size = str.len }, .idx = cur.idx + 1, .parent = p };
            self.alloc += @sizeOf(Node) * 2;
            parent.children[cur.idx + 1] = new;
            parent.children[cur.idx + 2] = post;
            parent.size += 2;
        }
        p.sum.byte_size += str.len;
        const MIN_THRESHOLD: usize = 1024 * 1024;
        const RATIO: f64 = 0.05;

        const overhead = self.alloc + self.additional.capacity;
        const document_size = self.root.sum.byte_size;
        const threshold = @max(
            MIN_THRESHOLD,
            @as(usize, @intFromFloat(
                @as(f64, @floatFromInt(document_size)) * RATIO,
            )),
        );

        if (overhead >= threshold) try self.compactToOriginal();
    }

    fn addLines(self: *PieceTree, idx: usize, ilen: usize, lines: *std.ArrayList(usize)) !void {
        var lo: usize = 0;
        var hi: usize = self.lines.items.len;

        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.lines.items[mid] <= idx) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }

        try self.lines.insertSlice(self.allocator, lo, lines.items);
        for (self.lines.items[lo + lines.items.len ..]) |*l| {
            l.* += ilen;
        }
        lines.deinit(self.allocator);
    }

    fn lineInString(self: *PieceTree, idx: usize, str: []const u8) !std.ArrayList(usize) {
        var a: std.ArrayList(usize) = .empty;
        var p: usize = 0;
        //hi\nhey\r\np
        while (p < str.len) {
            if (str[p] == '\n') {
                try a.append(self.allocator, idx + p + 1);
            } else if (str[p] == '\r') {
                if (p + 1 < str.len and str[p + 1] == '\n')
                    p += 1;
                try a.append(self.allocator, idx + p + 1);
            }
            p += 1;
        }
        return a;
    }

    fn addto(additional: []const u8, original: []const u8, node: *Node, str: []u8, pos: *usize) void {
        switch (node.node) {
            .internal => |*inter| {
                for (inter.children[0..inter.size]) |child| {
                    addto(additional, original, child, str, pos);
                }
            },
            .piece => |*p| {
                const size = (p.end - p.start);
                switch (p.source) {
                    .additional => @memcpy(str[pos.* .. pos.* + size], additional[p.start..p.end]),
                    .original => @memcpy(str[pos.* .. pos.* + size], original[p.start..p.end]),
                }
                pos.* += size;
            },
        }
    }

    fn splitNode(self: *PieceTree, node: *Node, at: u8) !void {
        const internal = &node.node.internal;
        const one = try self.allocator.create(Node);
        one.* = .{
            .node = .{
                .internal = .{
                    .size = at,
                },
            },
            .idx = 0,
            .parent = node,
        };

        const two = try self.allocator.create(Node);
        two.* = .{
            .node = .{
                .internal = .{
                    .size = internal.size - at,
                },
            },
            .idx = 1,
            .parent = node,
        };

        self.alloc += @sizeOf(Node) * 2;
        @memcpy(one.node.internal.children[0..at], internal.children[0..at]);
        @memcpy(two.node.internal.children[0 .. internal.size - at], internal.children[at..internal.size]);
        internal.children[0] = one;
        internal.children[1] = two;
        for (one.node.internal.children[0..at], 0..at) |child, i| {
            child.idx = i;
            child.parent = one;
            one.sum.byte_size += child.sum.byte_size;
        }

        for (two.node.internal.children[0 .. internal.size - at], 0..internal.size - at) |child, i| {
            child.idx = i;
            child.parent = two;
            two.sum.byte_size += child.sum.byte_size;
        }
        internal.size = 2;
    }

    fn deleteNode(self: *PieceTree, node: *Node, start: usize, end: usize) !usize {
        switch (node.node) {
            .internal => |*inter| {
                var total_removed: usize = 0;
                var child_start: usize = 0;
                var i: usize = 0;
                while (i < inter.size) {
                    const child = inter.children[i];
                    const child_end = child_start + child.sum.byte_size;

                    const overlap_start = @max(start, child_start);
                    const overlap_end = @min(end, child_end);

                    if (overlap_start < overlap_end) {
                        const removed = try self.deleteNode(
                            child,
                            overlap_start - child_start,
                            overlap_end - child_start,
                        );

                        total_removed += removed;
                    }

                    child_start = child_end;
                    i += 1;
                }
                node.sum.byte_size -= total_removed;
                return total_removed;
            },

            .piece => |*piece| {
                const old_start = piece.start;
                const old_end = piece.end;
                const piece_len = old_end - old_start;

                std.debug.assert(start <= end);
                std.debug.assert(end <= piece_len);

                if (start == end) return 0;

                if (start == 0) {
                    // Delete prefix (or entire piece).
                    piece.start = old_start + end;
                    node.sum.byte_size = piece_len - end;
                } else if (end == piece_len) {
                    // Delete suffix.
                    piece.end = old_start + start;
                    node.sum.byte_size = start;
                } else {
                    // Delete middle: preserve prefix and suffix.
                    var p = node.parent orelse unreachable;
                    var parent = &p.node.internal;

                    if (parent.size + 1 > CHILDREN_SIZE) {
                        try self.splitNode(p, @divTrunc(parent.size, 2));
                        p = node.parent orelse unreachable;
                        parent = &p.node.internal;
                        p.sum.byte_size -= end - start;
                    }

                    std.mem.copyBackwards(
                        *Node,
                        parent.children[node.idx + 2 .. parent.size + 1],
                        parent.children[node.idx + 1 .. parent.size],
                    );

                    for (parent.children[node.idx + 2 .. parent.size + 1], node.idx + 2..) |child, i| {
                        child.idx = @intCast(i);
                    }

                    const new = try self.allocator.create(Node);
                    new.* = .{
                        .node = .{
                            .piece = .{
                                .source = piece.source,
                                .start = old_start + end,
                                .end = old_end,
                            },
                        },
                        .sum = .{
                            .byte_size = piece_len - end,
                        },
                        .idx = node.idx + 1,
                        .parent = p,
                    };

                    piece.end = old_start + start;
                    node.sum.byte_size = start;

                    self.alloc += @sizeOf(Node);
                    parent.children[node.idx + 1] = new;
                    parent.size += 1;
                }

                return end - start;
            },
        }
    }

    fn remLines(self: *PieceTree, start: usize, end: usize) !void {
        if (start >= end) return;

        var lo: usize = 0;
        var hi: usize = self.lines.items.len;

        // Find first line >= start.
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;

            if (self.lines.items[mid] < start) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }

        const range_start = lo;

        // Find first line >= end.
        hi = self.lines.items.len;

        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;

            if (self.lines.items[mid] < end) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }

        const range_end = lo;

        // Remove affected line starts.
        try self.lines.replaceRange(
            self.allocator,
            range_start,
            range_end - range_start,
            &.{},
        );

        // Shift remaining offsets.
        for (self.lines.items[range_start..]) |*line| {
            line.* -= end - start;
        }
    }
};
