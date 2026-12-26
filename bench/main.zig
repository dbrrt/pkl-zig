const std = @import("std");
const pkl = @import("pkl");
const t = pkl.typed;

const Small = struct { name: []u8, replicas: i64, enabled: bool, ratio: f64, tags: [][]u8 };
const Item = struct { id: i64, name: []u8, enabled: bool, ratio: f64, tags: [][]u8 };
const Large = struct { items: []Item };

fn load(comptime T: type, ev: *pkl.Evaluator, gpa: std.mem.Allocator, uri: []const u8) !T {
    var decoded = try ev.evaluateModule(.{ .uri = uri });
    defer decoded.deinit();
    return t.decode(T, gpa, decoded.value);
}

fn checkSmall(ev: *pkl.Evaluator, gpa: std.mem.Allocator, uri: []const u8) !void {
    var small = try load(Small, ev, gpa, uri);
    defer t.free(gpa, &small);
    if (small.replicas != 3 or small.tags.len != 3) return error.WrongResult;
}

fn checkLarge(ev: *pkl.Evaluator, gpa: std.mem.Allocator, uri: []const u8) !void {
    var large = try load(Large, ev, gpa, uri);
    defer t.free(gpa, &large);
    var sum: i64 = 0;
    for (large.items) |item| sum += item.id + @as(i64, @intCast(item.name.len + item.tags[1].len)) + @intFromBool(item.enabled);
    if (sum != 50138894) return error.WrongResult;
}

const Timer = struct {
    io: std.Io,
    start: std.Io.Timestamp,
    fn begin(io: std.Io) Timer {
        return .{ .io = io, .start = .now(io, .awake) };
    }
    fn ms(self: Timer) f64 {
        return @as(f64, @floatFromInt(self.start.durationTo(.now(self.io, .awake)).nanoseconds)) / 1e6;
    }
};

/// CPU time of this process, without its `pkl` child.
fn cpuMs() f64 {
    const usage = std.posix.getrusage(std.posix.rusage.SELF);
    const sec: f64 = @floatFromInt(usage.utime.sec + usage.stime.sec);
    const usec: f64 = @floatFromInt(usage.utime.usec + usage.stime.usec);
    return sec * 1e3 + usec / 1e3;
}

fn report(name: []const u8, workload: []const u8, samples: []f64) void {
    std.mem.sort(f64, samples, {}, std.sort.asc(f64));
    std.debug.print("{s},{s},{d:.3}\n", .{ name, workload, samples[samples.len / 2] });
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const io = init.io;
    const env = init.minimal.environ;
    const small = try pkl.fileUri(gpa, io, "bench/data/small.pkl");
    const large = try pkl.fileUri(gpa, io, "bench/data/large.pkl");

    var start: [15]f64 = undefined;
    for (&start) |*sample| {
        const timer: Timer = .begin(io);
        var ev = try pkl.Evaluator.open(gpa, io, env, .{});
        try checkSmall(&ev, gpa, small);
        ev.deinit();
        sample.* = timer.ms();
    }
    report("pkl-zig", "start", &start);

    {
        var ev = try pkl.Evaluator.open(gpa, io, env, .{});
        defer ev.deinit();
        for (0..500) |_| try checkSmall(&ev, gpa, small);
        var trip: [1000]f64 = undefined;
        for (&trip) |*sample| {
            const timer: Timer = .begin(io);
            try checkSmall(&ev, gpa, small);
            sample.* = timer.ms();
        }
        report("pkl-zig", "roundtrip", &trip);
    }

    var ev = try pkl.Evaluator.open(gpa, io, env, .{});
    defer ev.deinit();
    for (0..5) |_| try checkLarge(&ev, gpa, large);
    var big: [20]f64 = undefined;
    const cpu = cpuMs();
    for (&big) |*sample| {
        const timer: Timer = .begin(io);
        try checkLarge(&ev, gpa, large);
        sample.* = timer.ms();
    }
    const used = (cpuMs() - cpu) / big.len;
    report("pkl-zig", "large", &big);
    std.debug.print("pkl-zig,large-cpu,{d:.3}\n", .{used});
}
