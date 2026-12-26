const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const pkl = b.addModule("pkl", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const cli = b.addExecutable(.{
        .name = "pkl-gen-zig",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pkl", .module = pkl },
            },
        }),
    });
    b.installArtifact(cli);

    const example = b.addExecutable(.{
        .name = "quickstart",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/quickstart.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pkl", .module = pkl },
            },
        }),
    });
    const run_example = b.addRunArtifact(example);
    run_example.setCwd(b.path("."));
    const example_step = b.step("example", "Run examples/quickstart.zig");
    example_step.dependOn(&run_example.step);

    const greet_reader = b.addExecutable(.{
        .name = "greet-reader",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/external_reader.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pkl", .module = pkl },
            },
        }),
    });
    example_step.dependOn(&b.addInstallArtifact(greet_reader, .{}).step);

    // The tests let Pkl start the example reader, so they need its path.
    const test_options = b.addOptions();
    test_options.addOptionPath("greet_reader", greet_reader.getEmittedBin());
    const test_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addOptions("test_options", test_options);
    const run_tests = b.addRunArtifact(b.addTest(.{
        .root_module = test_module,
        .filters = b.option([]const []const u8, "test-filter", "Only run tests whose name contains this") orelse &.{},
    }));
    run_tests.setCwd(b.path("."));
    const test_step = b.step("test", "Run unit and integration tests. Needs pkl");
    test_step.dependOn(&run_tests.step);

    const bench = b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/main.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{
                .{ .name = "pkl", .module = b.createModule(.{
                    .root_source_file = b.path("src/root.zig"),
                    .target = target,
                    .optimize = .ReleaseFast,
                }) },
            },
        }),
    });
    const run_bench = b.addRunArtifact(bench);
    run_bench.setCwd(b.path("."));
    const bench_step = b.step("bench", "Time the bindings, always with ReleaseFast. See bench/README.md");
    bench_step.dependOn(&run_bench.step);
}
