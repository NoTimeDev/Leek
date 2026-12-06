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

    pub fn init(self: *App, io: std.Io) !void {
        self.tty = .init(io, try leek.termy.sysOut(), &self.termy_buffer, try leek.termy.sysIn());

        self.tui = try .init(&self.tty, leek.allocator);
        self.input = .init(&self.tty);
        self.running = true;
        self.compositor = try .init(leek.allocator, .fromTui(self.tui.size), .{
            .width = 1,
            .height = 1,
        });
        try self.compositor.horizontalSplit(0);
        try self.compositor.verticalSplit(1);
        try self.compositor.horizontalSplit(2);
    }

    pub fn deinit(self: *App) void {
        self.tui.deinit();
        self.compositor.deinit();
    }

    pub fn update(self: *App, event: ?leek.termy.event.Event) !void {
        if (event) |ev| {
            switch (ev) {
                .Key => |key| {
                    switch (key.code) {
                        .Esc => {
                            self.running = false;
                        },
                        else => {},
                    }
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
                .style = .Rounded,
                .bg = .{ .Rgb = .{
                    .b = 8,
                    .g = 8,
                    .r = 8,
                } },
                .positions = .ALL,
            };
            try self.tui.render(block, rect.toTui());
        }

        try self.tui.draw();
    }

    pub fn run(self: *App) !void {
        while (self.running) {
            if (self.input.poll(.fromMilliseconds(0)) catch |err| {
                stdx.err = "Failed to poll event";
                return err;
            }) {
                const ev = self.input.read() catch |err| {
                    stdx.err = "Failed to read event";
                    return err;
                };
                try self.update(ev);
            } else {
                try self.update(null);
            }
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
