const std = @import("std");
const builtin = @import("builtin");
const leek = @import("leek");
const stdx = leek.stdx;
const tui = leek.tui;

const App = struct {
    tty: leek.termy.Tty,
    input: leek.termy.Input,
    termy_buffer: [1024]u8,
    tui: tui.Tui,
    running: bool,
    line: usize = 0,

    pub fn init(self: *App, io: std.Io) !void {
        self.tty = .init(io, try leek.termy.sysOut(), &self.termy_buffer, try leek.termy.sysIn());
        self.tui = try .init(&self.tty, leek.allocator);
        self.input = .init(&self.tty);
        self.running = true;
        self.line = 0;
    }

    pub fn deinit(self: *App) void {
        self.tui.deinit();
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
        const block: tui.widget.Block = .{
            .style = .Rounded,
            .bg = .{ .Rgb = .{
                .b = 8,
                .g = 8,
                .r = 8,
            } },
            .positions = .ALL,
        };
        try self.tui.render(block, self.tui.size);
        try self.tui.draw();
    }

    pub fn run(self: *App) !void {
        while (self.running) {
            try self.update(if (self.input.poll(.fromMilliseconds(20)) catch |err| {
                stdx.err = "Failed to poll event";
                return err;
            })
                self.input.read() catch |err| {
                    stdx.err = "Failed to read event";
                    return err;
                }
            else
                null);
            try self.render();
        }
    }
};

var initial_chunk: [stdx.piece.TEXT_SIZE]u8 = undefined;
pub fn main(init: std.process.Init) !void {
    leek.allocator = init.gpa;

    const allocator = init.gpa;

    var buffer = try stdx.piece.TBuffer.init(allocator);
    defer buffer.deinit(allocator);

    var prng = std.Random.DefaultPrng.init(0xDEADBEEF);
    const random = prng.random();

    const INITIAL_SIZE = 100 * 1024 * 1024;
    const INSERTIONS = 100_000;

    // Initialize with 100 MiB.
    @memset(&initial_chunk, 'A');

    var initialized: usize = 0;

    const start_1 = std.Io.Clock.now(.awake, init.io);
    while (initialized < INITIAL_SIZE) : (initialized += initial_chunk.len) {
        try buffer.insertBytes(allocator, 0, &initial_chunk);
    }
    const end_1 = std.Io.Clock.now(.awake, init.io);

    std.debug.print(
        "\nInitial size: {d} bytes\nTook(ms): {}\n",
        .{ buffer.root.summary.byte_size, start_1.durationTo(end_1).toMilliseconds() },
    );

    // Random insertions throughout the existing buffer.
    var bytes: [8]u8 = undefined;

    const start = std.Io.Clock.now(.awake, init.io);
    for (0..INSERTIONS) |_| {
        const current_size = buffer.root.summary.byte_size;
        const position = random.uintLessThan(usize, current_size + 1);
        const length = random.intRangeAtMost(usize, 1, 8);

        for (bytes[0..length]) |*byte| {
            byte.* = random.intRangeAtMost(u8, 32, 126);
        }

        try buffer.insertBytes(allocator, position, bytes[0..length]);
    }
    const end = std.Io.Clock.now(.awake, init.io);

    const elasped = start.durationTo(end);
    std.debug.print(
        "\nTest finished!\nFinal size: {d} bytes\nAllocted bytes: {d}\nTime(ms): {}\n",
        .{ buffer.root.summary.byte_size, buffer.allocnum, elasped.toMilliseconds() },
    );
}
