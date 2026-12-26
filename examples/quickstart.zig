const std = @import("std");
const pkl = @import("pkl");

const Config = struct {
    host: []const u8,
    port: u16,
    timeout: pkl.Duration,
    level: enum { debug, info, @"error" },
    tags: []const []const u8,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    var ev = try pkl.Evaluator.open(gpa, init.io, init.minimal.environ, .{});
    defer ev.deinit();

    const uri = try pkl.fileUri(gpa, init.io, "examples/config.pkl");
    defer gpa.free(uri);

    var decoded = ev.evaluateModule(pkl.uriSource(uri)) catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer decoded.deinit();

    var config = try pkl.typed.decode(Config, gpa, decoded.value);
    defer pkl.typed.free(gpa, &config);

    std.debug.print("{s}:{d} level={t} timeout={d}ms tags={d}\n", .{
        config.host, config.port, config.level, config.timeout.toUnit(.ms), config.tags.len,
    });
}
