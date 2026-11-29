const std = @import("std");
const builtin = @import("builtin");

pub const TEXT_SIZE = 1024;
const INTERNAL_SIZE = 128;

const INTERNAL_SIZE_TYPE = u8;
const TEXT_SIZE_TYPE = u16;

const Leaf = struct {
    text: [TEXT_SIZE]u8 = undefined,
    size: TEXT_SIZE_TYPE = 0,
};

const Internal = struct {
    children: [INTERNAL_SIZE]*Node = undefined,
    size: INTERNAL_SIZE_TYPE = 0,
};

const Summary = struct {
    line_count: usize = 0,
    byte_size: usize = 0,
};

const ESIZE = @sizeOf(INTERNAL_SIZE_TYPE) + @sizeOf(?*Node) + @sizeOf(Summary);

const Node = struct {
    idx: INTERNAL_SIZE_TYPE = 0,
    parent: ?*Node = null, // This will always be an internal, but we need the metadata
    summary: Summary = .{},
    node: union(enum) {
        leaf: Leaf,
        internal: Internal,
    },

    pub fn debugPrint(
        self: *const Node,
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
            .leaf => |leaf| {
                std.debug.print(
                    "Leaf [{d}/{d}] bytes={d} lines={d} indx={d}\n",
                    .{
                        leaf.size,
                        TEXT_SIZE,
                        self.summary.byte_size,
                        self.summary.line_count,
                        self.idx,
                    },
                );

                for (0..depth + 1) |_| {
                    std.debug.print("    ", .{});
                }

                std.debug.print("└── \"{s}\"\n", .{
                    leaf.text[0..leaf.size],
                });
            },

            .internal => |internal| {
                std.debug.print(
                    "Internal [{d}/{d}] bytes={d} lines={d} indx={d}, size={d}\n",
                    .{ internal.size, INTERNAL_SIZE, self.summary.byte_size, self.summary.line_count, self.idx, internal.size },
                );

                for (internal.children[0..internal.size], 0..) |child, i| {
                    child.debugPrint(
                        depth + 1,
                        i == internal.size - 1,
                    );
                }
            },
        }
    }
};

pub const TBuffer = struct {
    root: *Node,
    allocnum: usize = 0,

    pub fn init(allocator: std.mem.Allocator) !TBuffer {
        const root = try allocator.create(Node);
        root.* = .{
            .node = .{
                .internal = .{
                    .size = 1,
                },
            },
        };

        const leaf = try allocator.create(Node);
        leaf.* = .{
            .parent = root,
            .node = .{
                .leaf = .{},
            },
        };

        root.node.internal.children[0] = leaf;
        return .{ .root = root };
    }

    pub fn deinit(self: *TBuffer, allocator: std.mem.Allocator) void {
        destroy_node(self.root, allocator);
    }

    inline fn findLeaf(node: *Node, idx: usize, bytes: []const u8) struct { n: *Node, r: usize } {
        var remaining = idx;
        var cur = node;
        while (true) {
            switch (cur.node) {
                .leaf => break,
                .internal => |*inter| {
                    cur.summary.byte_size += bytes.len;
                    for (inter.children[0..inter.size]) |child| {
                        if (child.summary.byte_size >= remaining) {
                            cur = child;
                            break;
                        }
                        remaining -= child.summary.byte_size;
                    }
                },
            }
        }
        return .{ .n = cur, .r = remaining };
    }
    pub fn insertBytes(self: *TBuffer, allocator: std.mem.Allocator, idx: usize, bytes: []const u8) !void {
        const l = TBuffer.findLeaf(self.root, idx, bytes);
        const cur = l.n;
        const remaining = l.r;
        const leaf: *Leaf = &cur.node.leaf;

        const original_parent = cur.parent orelse unreachable;
        if (leaf.size + bytes.len <= TEXT_SIZE) {
            std.mem.copyBackwards(u8, leaf.text[remaining + bytes.len .. leaf.size + bytes.len], leaf.text[remaining..leaf.size]);
            @memcpy(leaf.text[remaining .. remaining + bytes.len], bytes);
            leaf.size += @intCast(bytes.len);
            cur.summary.byte_size += bytes.len;
        } else {
            const parent = &original_parent.node.internal;
            var post_text: [TEXT_SIZE]u8 = undefined;
            const post_text_size: TEXT_SIZE_TYPE = leaf.size - @as(TEXT_SIZE_TYPE, @intCast(remaining));
            @memcpy(post_text[0..post_text_size], leaf.text[remaining..leaf.size]);

            const required_nodes = @divCeil(post_text_size + bytes.len, TEXT_SIZE);
            leaf.size -= post_text_size;
            cur.summary.byte_size -= post_text_size;
            if (parent.size + required_nodes <= INTERNAL_SIZE) {
                for (parent.children[cur.idx + 1 .. parent.size]) |child| {
                    child.idx += @intCast(required_nodes);
                }
                std.mem.copyBackwards(*Node, parent.children[cur.idx + required_nodes + 1 .. parent.size + required_nodes], parent.children[cur.idx + 1 .. parent.size]);
                if (required_nodes == 1) {
                    const new = try allocator.create(Node);
                    self.allocnum += @sizeOf(Node) - ESIZE;
                    new.* = .{
                        .node = .{ .leaf = .{
                            .size = post_text_size + @as(TEXT_SIZE_TYPE, @intCast(bytes.len)),
                        } },
                        .idx = cur.idx + 1,
                        .parent = original_parent,
                        .summary = .{
                            .byte_size = post_text_size + @as(TEXT_SIZE_TYPE, @intCast(bytes.len)),
                        },
                    };

                    @memcpy(new.node.leaf.text[0..bytes.len], bytes);
                    @memcpy(new.node.leaf.text[bytes.len .. bytes.len + post_text_size], post_text[0..post_text_size]);
                    parent.children[cur.idx + 1] = new;
                } else {
                    const new = try allocator.create(Node);
                    new.* = .{
                        .node = .{ .leaf = .{
                            .size = @intCast(bytes.len),
                        } },
                        .idx = cur.idx + 1,
                        .parent = original_parent,
                        .summary = .{
                            .byte_size = @intCast(bytes.len),
                        },
                    };

                    const post = try allocator.create(Node);
                    post.* = .{
                        .node = .{ .leaf = .{
                            .size = post_text_size,
                        } },
                        .idx = cur.idx + 2,
                        .parent = original_parent,
                        .summary = .{
                            .byte_size = post_text_size,
                        },
                    };
                    self.allocnum += @sizeOf(Node) - ESIZE;
                    self.allocnum += @sizeOf(Node) - ESIZE;

                    @memcpy(new.node.leaf.text[0..bytes.len], bytes);
                    @memcpy(post.node.leaf.text[0..post_text_size], post_text[0..post_text_size]);
                    parent.children[cur.idx + 1] = new;
                    parent.children[cur.idx + 2] = post;
                }
                parent.size += @intCast(required_nodes);
            } else {
                const node = try allocator.create(Node);
                node.* = .{
                    .node = .{ .internal = .{} },
                    .parent = original_parent,
                };
                self.allocnum += @sizeOf(Node) - ESIZE;
                const internal = &node.node.internal;
                if (required_nodes == 1) {
                    const new = try allocator.create(Node);
                    new.* = .{
                        .node = .{ .leaf = .{
                            .size = post_text_size + @as(TEXT_SIZE_TYPE, @intCast(bytes.len)),
                        } },
                        .summary = .{
                            .byte_size = post_text_size + @as(TEXT_SIZE_TYPE, @intCast(bytes.len)),
                        },
                    };
                    self.allocnum += @sizeOf(Node) - ESIZE;

                    @memcpy(new.node.leaf.text[0..bytes.len], bytes);
                    @memcpy(new.node.leaf.text[bytes.len .. bytes.len + post_text_size], post_text[0..post_text_size]);
                    const p = cur.idx;
                    const c = parent.children[cur.idx];

                    internal.children[0] = c;
                    c.parent = node;
                    c.idx = 0;

                    internal.children[1] = new;
                    new.parent = node;
                    new.idx = 1;
                    internal.size = 2;

                    node.summary.byte_size = c.summary.byte_size + new.summary.byte_size;
                    node.idx = p;
                    parent.children[p] = node;
                } else {
                    const new = try allocator.create(Node);
                    new.* = .{
                        .node = .{ .leaf = .{
                            .size = @intCast(bytes.len),
                        } },
                        .summary = .{
                            .byte_size = @intCast(bytes.len),
                        },
                    };

                    const post = try allocator.create(Node);
                    post.* = .{
                        .node = .{ .leaf = .{
                            .size = post_text_size,
                        } },
                        .summary = .{
                            .byte_size = post_text_size,
                        },
                    };
                    self.allocnum += @sizeOf(Node) - ESIZE;
                    self.allocnum += @sizeOf(Node) - ESIZE;

                    @memcpy(new.node.leaf.text[0..bytes.len], bytes);
                    @memcpy(post.node.leaf.text[0..post_text_size], post_text[0..post_text_size]);
                    const p = cur.idx;
                    const c = parent.children[cur.idx];

                    internal.children[0] = c;
                    c.parent = node;
                    c.idx = 0;

                    internal.children[1] = new;
                    new.parent = node;
                    new.idx = 1;

                    internal.children[2] = post;
                    post.parent = node;
                    post.idx = 2;
                    internal.size = 3;

                    node.summary.byte_size = c.summary.byte_size + new.summary.byte_size + post.summary.byte_size;

                    node.idx = p;
                    parent.children[p] = node;
                }
            }
        }
    }

    pub inline fn insertChar(self: *TBuffer, allocator: std.mem.Allocator, idx: usize, cp: u21) !void {
        if (idx > self.root.summary.byte_size) return error.InvalidOffset;

        var bytes: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(cp, &bytes);
        try self.insertBytes(allocator, idx, bytes[0..len]);
    }

    pub inline fn insertStr(self: *TBuffer, allocator: std.mem.Allocator, idx: usize, str: []const u8) !void {
        if (idx > self.root.summary.byte_size) return error.InvalidOffset;

        var view = (try std.unicode.Utf8View.init(str)).iterator();
        var pos = idx;
        while (view.nextCodepoint()) |cp| {
            var bytes: [4]u8 = undefined;
            const len = try std.unicode.utf8Encode(cp, &bytes);
            try self.insertBytes(allocator, pos, bytes[0..len]);
            pos += len;
        }
    }

    pub fn nodePrint(node: *Node) void {
        switch (node.node) {
            .leaf => |leaf| {
                std.debug.print("{s}", .{leaf.text[0..leaf.size]});
            },
            .internal => |inter| {
                for (inter.children[0..inter.size]) |child| {
                    nodePrint(child);
                }
            },
        }
    }

    fn destroy_node(self: *Node, allocator: std.mem.Allocator) void {
        switch (self.node) {
            .leaf => {},
            .internal => |*inter| {
                for (inter.children[0..inter.size]) |child| {
                    destroy_node(child, allocator);
                }
            },
        }
        allocator.destroy(self);
    }
};

// test "General Test"{
//     const allocator = std.testing.allocator;
//     var tree: TBuffer = try .init(allocator);
//     defer tree.deinit(allocator);

//     for(0..1000)|_|{
//         try tree.insertStr(allocator, 0, "abcdabcdabcd");
//         try tree.insertChar(allocator, tree.root.summary.byte_size, '\u{1F600}');
//     }
//     tree.root.debugPrint(0, false);
//     TBuffer.nodePrint(tree.root);
// }
