const std = @import("std");
const builtin = @import("builtin");
const leek = @import("leek");
const stdx = leek.stdx;
const tui = leek.tui;
const compositor = @import("compositor.zig");

const App = struct {
    tty: leek.termy.Tty,
    input: leek.termy.Input,
    termy_buffer: [1024]u8,
    tui: tui.Tui,
    running: bool,
    compositor: compositor.Compositor,
    events: std.ArrayList(leek.termy.event.Event),
    c: struct{x: u16 = 0, y: u16 = 0},

    pub fn init(self: *App, io: std.Io) !void {
        self.tty = .init(io, try leek.termy.sysOut(), &self.termy_buffer, try leek.termy.sysIn());

        self.tui = try .init(&self.tty, std.heap.c_allocator);
        self.input = .init(&self.tty);
        self.running = true;
        self.compositor = try .init(leek.allocator, .fromTui(self.tui.size), .{
            .width = 2,
            .height = 2,
        });
        self.c = .{};
        try self.tui.cursor.hide();
        self.events = .empty;
    }

    pub fn deinit(self: *App) void {
        self.tui.deinit();
        self.compositor.deinit();
        self.events.deinit(leek.allocator);
        self.tui.cursor.show() catch {};
    }

    pub fn update(self: *App) !void {
        std.debug.print("{}, {}\n", .{self.c.x, self.c.y});
        if(self.events.pop())|event|{
            switch (event) {
                .Key => |key| {
                    switch (key.code) {
                        .Esc => {
                            self.running = false;
                        },
                        .Char => |ch|{
                            if(ch == 's'){
                                try self.compositor.horizontalSplit(try self.compositor.find(self.c.x, self.c.y));
                            }else if(ch == 'v'){
                                try self.compositor.verticalSplit(try self.compositor.find(self.c.x, self.c.y));
                            }
                        },
                        else => {},
                    }
                },
                .Mouse => |m|{
                    self.c.x = m.column-1;
                    self.c.y = m.row-1;
                },
                .Resize => |s| {
                    try self.tui.resize(.{ .x = 0, .y = 0, .width = s.columns, .height = s.rows });
                },
                else => {},
            }
        }

    }

    pub fn render(self: *App) !void {
        for (try self.compositor.getRects()) |rect| {
            const block: tui.widget.Block = .{
                .style = .Ascii,
                .bg = .{ .Rgb = .{
                    .b = 8,
                    .g = 8,
                    .r = 8,
                } },
                .fg = if(rect.contains(self.c.x, self.c.y)) .Red else .Reset,
                .positions = .{
                    .Left = true,
                    .Top = true,
                },
            };
            try self.tui.render(block, rect.toTui());
        }

        try self.tui.draw(.{.x = self.c.x+1, .y = self.c.y+1});
    }

    pub fn run(self: *App) !void {
        while (self.running) {
            if (self.input.poll(.fromMilliseconds(0)) catch |err| { stdx.err = "Failed to poll event"; return err; }) {
                stdx.err = "Failed to read event";
                try self.events.append(leek.allocator, try self.input.read());
                stdx.err = null;
            }
            try self.update();
            try self.render();
        }
    }
};

pub fn main(init: std.process.Init) !void {
    var app: App = undefined;
    app.init(init.io) catch {
        if (stdx.err) |e| {
            std.debug.print("Leek Error: {s}\n", .{e});
        }
        if (builtin.mode == .debug) {
            std.debug.dumpCurrentStackTrace(.{});
        }
        std.process.exit(1);
    };

    app.run() catch {
        app.deinit();
        if (stdx.err) |e| {
            std.debug.print("Leek Error: {s}\n", .{e});
        }

        if (builtin.mode == .debug) {
            std.debug.dumpCurrentStackTrace(.{});
        }
        std.process.exit(1);
    };

    app.deinit();
    if (builtin.mode == .debug) {
        const leaked = leek.dbg.deinit();
        if (leaked != 0) {
            std.debug.print("{} allocations leaked!\n", .{leaked});
            std.process.exit(1);
        }
    }
}
