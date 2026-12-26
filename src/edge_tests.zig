//! Edge cases that need a real `pkl`. Uses `PKL_EXECUTABLE`, or `pkl` on `PATH`.

const std = @import("std");
const pkl = @import("root.zig");
const greet_reader = @import("test_options").greet_reader;
const generated = @import("testdata/schema.pkl.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn open(options: pkl.Options) !pkl.Evaluator {
    return pkl.Evaluator.open(gpa, testing.io, testing.environ, options);
}

fn expectDiagnostic(text: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, text, needle) != null) return;
    std.debug.print("expected \"{s}\" in:\n{s}\n", .{ needle, text });
    return error.TestExpectedDiagnostic;
}

const Project = struct {
    tmp: testing.TmpDir,
    path: [:0]u8,

    fn init(files: []const struct { []const u8, []const u8 }) !Project {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        for (files) |file| {
            if (std.fs.path.dirname(file[0])) |dir| try tmp.dir.createDirPath(testing.io, dir);
            try tmp.dir.writeFile(testing.io, .{ .sub_path = file[0], .data = file[1] });
        }
        return .{ .tmp = tmp, .path = try tmp.dir.realPathFileAlloc(testing.io, ".", gpa) };
    }

    fn deinit(self: *Project) void {
        gpa.free(self.path);
        self.tmp.cleanup();
    }

    fn uri(self: Project, name: []const u8) ![]u8 {
        const path = try std.fs.path.join(gpa, &.{ self.path, name });
        defer gpa.free(path);
        return pkl.fileUri(gpa, testing.io, path);
    }
};

const empty_deps = "{\"schemaVersion\": 1, \"resolvedDependencies\": {}}";

test "results larger than the pipe buffer" {
    var ev = try open(.{});
    defer ev.deinit();
    var text = try ev.evaluateExpression(pkl.textSource("x = \"0123456789\".repeat(100000)"), "x");
    defer text.deinit();
    try testing.expectEqual(@as(usize, 1_000_000), text.value.string.len);

    var list = try ev.evaluateExpression(pkl.textSource("x = IntSeq(1, 70000).toList()"), "x");
    defer list.deinit();
    try testing.expectEqual(@as(usize, 70_000), list.value.list.len);
    try testing.expectEqual(@as(i64, 70_000), list.value.list[69_999].int);
}

test "module text larger than the pipe buffer" {
    var ev = try open(.{});
    defer ev.deinit();
    const text = "x = \"" ++ "y" ** 300_000 ++ "\".length";
    var decoded = try ev.evaluateExpression(pkl.textSource(text), "x");
    defer decoded.deinit();
    try testing.expectEqual(@as(i64, 300_000), decoded.value.int);
}

test "extreme scalars" {
    var ev = try open(.{});
    defer ev.deinit();
    var decoded = try ev.evaluateModule(pkl.textSource(
        \\import "pkl:math"
        \\max = math.maxInt
        \\min = math.minInt
        \\nan = NaN
        \\inf = -Infinity
        \\negativeZero = -0.0
        \\empty = ""
        \\unicode = "héllo 🐦 \u{0}"
        \\none = null
    ));
    defer decoded.deinit();
    const v = decoded.value;
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), v.get("max").?.int);
    try testing.expectEqual(@as(i64, std.math.minInt(i64)), v.get("min").?.int);
    try testing.expect(std.math.isNan(v.get("nan").?.float));
    try testing.expect(std.math.isNegativeInf(v.get("inf").?.float));
    try testing.expect(std.math.signbit(v.get("negativeZero").?.float));
    try testing.expectEqualStrings("", v.get("empty").?.string);
    try testing.expectEqualStrings("héllo 🐦 \x00", v.get("unicode").?.string);
    try testing.expect(v.get("none").? == .null);
    try testing.expectEqual(null, v.get("absent"));
}

test "a dynamic object keeps properties, entries and elements apart" {
    var ev = try open(.{});
    defer ev.deinit();
    var decoded = try ev.evaluateExpression(pkl.textSource("x { a = 1; [\"k\"] = 2; 3; 4 }"), "x");
    defer decoded.deinit();
    var copy = try decoded.value.clone(gpa);
    defer copy.deinit(gpa);
    const object = copy.object;
    try testing.expectEqual(@as(i64, 1), object.get("a").?.int);
    try testing.expectEqualStrings("k", object.entries[0].key.string);
    try testing.expectEqual(@as(i64, 4), object.elements[1].int);
}

test "types without a data form" {
    var ev = try open(.{});
    defer ev.deinit();
    var refs = try ev.evaluateModule(pkl.textSource(
        \\r = Regex("a+")
        \\c = String
        \\s = IntSeq(3, 1).step(-1)
        \\b = Bytes(0, 255)
    ));
    defer refs.deinit();
    try testing.expectEqualStrings("a+", refs.value.get("r").?.regex);
    try testing.expectEqualStrings("String", refs.value.get("c").?.class_ref.name);
    try testing.expectEqual(@as(i64, -1), refs.value.get("s").?.int_seq.step);
    try testing.expectEqualSlices(u8, &.{ 0, 255 }, refs.value.get("b").?.bytes);

    const function = ev.evaluateExpression(pkl.textSource("f = (x) -> x"), "f");
    try testing.expectError(error.Binding, function);
    try expectDiagnostic(ev.diagnostic(), "function");
}

test "a missing executable reports why" {
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    try testing.expectError(error.Binding, open(.{
        .command = "/nonexistent/pkl",
        .open_diagnostic = &message,
    }));
    try expectDiagnostic(message.items, "/nonexistent/pkl");
}

test "an executable that is not pkl is an error" {
    try testing.expectError(error.Binding, open(.{ .command = "true" }));
}

test "a timeout closes that evaluator only" {
    var manager = try pkl.Manager.open(gpa, testing.io, testing.environ, .{});
    defer manager.deinit();
    var ev = try manager.evaluator(.{ .timeout_seconds = 1 });
    defer ev.deinit();
    var other = try manager.evaluator(.{});
    defer other.deinit();
    const slow = "function f(n) = if (n < 2) n else f(n - 1) + f(n - 2)\nx = f(80)";
    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource(slow), "x"));
    try expectDiagnostic(ev.diagnostic(), "timed out");
    try testing.expectError(error.Closed, ev.evaluateExpression(pkl.textSource("x = 1"), "x"));
    var decoded = try other.evaluateExpression(pkl.textSource("x = 1"), "x");
    defer decoded.deinit();
    try testing.expectEqual(@as(i64, 1), decoded.value.int);
}

test "a closed evaluator refuses work and closes twice" {
    var ev = try open(.{});
    defer ev.deinit();
    ev.close();
    ev.close();
    try testing.expectError(error.Closed, ev.evaluateModule(pkl.textSource("x = 1")));
}

test "evaluators of one manager are independent" {
    var manager = try pkl.Manager.open(gpa, testing.io, testing.environ, .{});
    defer manager.deinit();
    var a = try manager.evaluator(.{ .properties = &.{.{ .name = "who", .value = "a" }} });
    defer a.deinit();
    var b = try manager.evaluator(.{ .properties = &.{.{ .name = "who", .value = "b" }} });
    defer b.deinit();
    const source = pkl.textSource("x = read(\"prop:who\")");
    {
        var from_a = try a.evaluateExpression(source, "x");
        defer from_a.deinit();
        try testing.expectEqualStrings("a", from_a.value.string);
    }
    a.close();
    var from_b = try b.evaluateExpression(source, "x");
    defer from_b.deinit();
    try testing.expectEqualStrings("b", from_b.value.string);
}

test "env can be replaced, or hidden" {
    var ev = try open(.{ .env = &.{.{ .name = "ONLY", .value = "this" }} });
    defer ev.deinit();
    var decoded = try ev.evaluateModule(pkl.textSource("a = read(\"env:ONLY\")\nb = read?(\"env:PATH\")"));
    defer decoded.deinit();
    try testing.expectEqualStrings("this", decoded.value.get("a").?.string);
    try testing.expect(decoded.value.get("b").? == .null);
}

test "allowed resources are enforced" {
    var ev = try open(.{ .allowed_resources = &.{"prop:"} });
    defer ev.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource("x = read(\"env:PATH\")"), "x"));
    try expectDiagnostic(ev.diagnostic(), "allowed");
}

const Memory = struct {
    traces: usize = 0,
    warnings: usize = 0,

    fn trace(context: ?*anyopaque, message: []const u8, _: []const u8) void {
        const self: *Memory = @ptrCast(@alignCast(context.?));
        if (std.mem.indexOf(u8, message, "hello") != null) self.traces += 1;
    }
    fn warn(context: ?*anyopaque, _: []const u8, _: []const u8) void {
        const self: *Memory = @ptrCast(@alignCast(context.?));
        self.warnings += 1;
    }
    fn read(_: ?*anyopaque, uri: []const u8, alloc: std.mem.Allocator) anyerror![]u8 {
        if (std.mem.endsWith(u8, uri, "broken")) return error.VaultIsSealed;
        if (std.mem.endsWith(u8, uri, "empty")) return alloc.alloc(u8, 0);
        return std.fmt.allocPrint(alloc, "from = \"{s}\"", .{uri});
    }
    fn list(_: ?*anyopaque, _: []const u8, alloc: std.mem.Allocator) anyerror![]pkl.PathElement {
        const out = try alloc.alloc(pkl.PathElement, 2);
        out[0] = .{ .name = try alloc.dupe(u8, "a.pkl"), .is_directory = false };
        out[1] = .{ .name = try alloc.dupe(u8, "b.pkl"), .is_directory = false };
        return out;
    }
};

test "logger receives trace and warnings" {
    var memory: Memory = .{};
    var ev = try open(.{ .logger = .{ .context = &memory, .trace = Memory.trace, .warn = Memory.warn } });
    defer ev.deinit();
    var decoded = try ev.evaluateModule(pkl.textSource(
        \\@Deprecated { message = "old" }
        \\function old() = 1
        \\x = trace("hello")
        \\y = old()
    ));
    defer decoded.deinit();
    try testing.expectEqual(@as(usize, 1), memory.traces);
    try testing.expectEqual(@as(usize, 1), memory.warnings);
}

test "module reader serves imports and globs" {
    var ev = try open(.{
        .allowed_modules = &.{ "mem:", "pkl:", "repl:" },
        .module_readers = &.{.{
            .scheme = "mem",
            .has_hierarchical_uris = true,
            .is_globbable = true,
            .is_local = true,
            .read = Memory.read,
            .list = Memory.list,
        }},
    });
    defer ev.deinit();
    var one = ev.evaluateExpression(pkl.textSource("import \"mem:/dir/a.pkl\" as m\nx = m.from"), "x") catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer one.deinit();
    try testing.expectEqualStrings("mem:/dir/a.pkl", one.value.string);

    var many = ev.evaluateExpression(pkl.textSource("x = import*(\"mem:/dir/*.pkl\").length"), "x") catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer many.deinit();
    try testing.expectEqual(@as(i64, 2), many.value.int);
}

test "a failing reader reports its error name, and an empty resource is valid" {
    var ev = try open(.{
        .allowed_resources = &.{"mem:"},
        .resource_readers = &.{.{
            .scheme = "mem",
            .has_hierarchical_uris = false,
            .is_globbable = false,
            .read = Memory.read,
        }},
    });
    defer ev.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource("x = read(\"mem:broken\")"), "x"));
    try expectDiagnostic(ev.diagnostic(), "VaultIsSealed");
    var decoded = try ev.evaluateExpression(pkl.textSource("x = read(\"mem:empty\").text"), "x");
    defer decoded.deinit();
    try testing.expectEqualStrings("", decoded.value.string);
}

test "project paths are relative to the project" {
    var project = try Project.init(&.{
        .{ "PklProject", "amends \"pkl:Project\"\nevaluatorSettings { modulePath { \"lib\" }; noCache = true }" },
        .{ "PklProject.deps.json", empty_deps },
        .{ "lib/m.pkl", "v = 1" },
    });
    defer project.deinit();
    var ev = try pkl.Evaluator.openProject(gpa, testing.io, testing.environ, project.path, .{});
    defer ev.deinit();
    var decoded = try ev.evaluateExpression(pkl.uriSource("modulepath:/m.pkl"), "v");
    defer decoded.deinit();
    try testing.expectEqual(@as(i64, 1), decoded.value.int);
}

test "project settings restrict evaluation" {
    var project = try Project.init(&.{
        .{ "PklProject", "amends \"pkl:Project\"\nevaluatorSettings { allowedResources { \"prop:\" } }" },
        .{ "PklProject.deps.json", empty_deps },
    });
    defer project.deinit();
    var ev = try pkl.Evaluator.openProject(gpa, testing.io, testing.environ, project.path, .{});
    defer ev.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource("x = read(\"env:PATH\")"), "x"));
}

test "local project dependencies resolve" {
    var project = try Project.init(&.{
        .{ "app/PklProject", "amends \"pkl:Project\"\ndependencies { [\"birds\"] = import(\"../birds/PklProject\") }" },
        .{
            "app/PklProject.deps.json",
            \\{"schemaVersion": 1, "resolvedDependencies": {
            \\  "package://example.com/birds@1": {"type": "local", "uri": "projectpackage://example.com/birds@1.0.0", "path": "../birds"}
            \\}}
        },
        .{ "app/main.pkl", "import \"@birds/bird.pkl\"\nname = bird.name" },
        .{
            "birds/PklProject",
            \\amends "pkl:Project"
            \\package {
            \\  name = "birds"
            \\  baseUri = "package://example.com/birds"
            \\  version = "1.0.0"
            \\  packageZipUrl = "https://example.com/birds.zip"
            \\}
        },
        .{ "birds/PklProject.deps.json", empty_deps },
        .{ "birds/bird.pkl", "name = \"canary\"" },
    });
    defer project.deinit();
    const dir = try std.fs.path.join(gpa, &.{ project.path, "app" });
    defer gpa.free(dir);
    const uri = try project.uri("app/main.pkl");
    defer gpa.free(uri);
    var ev = try pkl.Evaluator.openProject(gpa, testing.io, testing.environ, dir, .{});
    defer ev.deinit();
    var decoded = ev.evaluateExpression(pkl.uriSource(uri), "name") catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer decoded.deinit();
    try testing.expectEqualStrings("canary", decoded.value.string);
}

test "a broken or missing PklProject fails to open" {
    var project = try Project.init(&.{
        .{ "PklProject", "amends \"pkl:Project\"\nevaluatorSettings { timeout = \"soon\" }" },
    });
    defer project.deinit();
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    const options = pkl.Options{ .open_diagnostic = &message };
    try testing.expectError(
        error.Evaluation,
        pkl.Evaluator.openProject(gpa, testing.io, testing.environ, project.path, options),
    );
    try expectDiagnostic(message.items, "Duration");
    message.clearRetainingCapacity();
    try testing.expectError(
        error.Binding,
        pkl.Evaluator.openProject(gpa, testing.io, testing.environ, "/nonexistent", options),
    );
    try expectDiagnostic(message.items, "project directory");
}

test "generated code matches the checked-in file" {
    var diag: std.ArrayList(u8) = .empty;
    defer diag.deinit(gpa);
    var file = try pkl.generate(gpa, testing.io, testing.environ, "src/testdata/schema.pkl", .{
        .import_name = "../root.zig",
    }, &diag);
    defer file.deinit();
    try testing.expectEqualStrings("schema.pkl.zig", file.filename);
    try testing.expectEqualStrings(@embedFile("testdata/schema.pkl.zig"), file.contents);
}

fn loadGenerated(alloc: std.mem.Allocator, decoded: pkl.Value) !void {
    var schema = try generated.SchemaModule.fromValue(alloc, decoded);
    schema.deinit(alloc);
}

test "generated code decodes its own module" {
    const uri = try pkl.fileUri(gpa, testing.io, "src/testdata/schema.pkl");
    defer gpa.free(uri);
    var ev = try open(.{});
    defer ev.deinit();
    var decoded = try ev.evaluateModule(pkl.uriSource(uri));
    var schema = blk: {
        defer decoded.deinit();
        try testing.checkAllAllocationFailures(gpa, loadGenerated, .{decoded.value});
        break :blk try generated.SchemaModule.fromValue(gpa, decoded.value);
    };
    defer schema.deinit(gpa);

    // `decoded` is gone here, so everything below must be a copy.
    try testing.expectEqual(.low, schema.level);
    try testing.expectEqualStrings("y", schema.nested[0][1]);
    try testing.expectEqual(@as(usize, 0), schema.nested[1].len);
    try testing.expectEqual(.@"b-c", schema.modes[0]);
    try testing.expectEqual(null, schema.maybeMode);
    try testing.expectEqual(null, schema.maybeInts[1]);
    try testing.expectEqualSlices(i64, &.{ 1, 2 }, schema.byName.get("k").?);
    try testing.expectEqual(.y, schema.choices.first);
    try testing.expectEqual(.z, schema.choices.second);
    try testing.expectEqualStrings("Rex", schema.dogs[0].name);
    try testing.expectEqualStrings("Bit", schema.dogs[0].puppies[0].name);
    try testing.expectEqualStrings("soon", schema.custom.text);
    try testing.expectEqual(@as(i64, 7), schema.foreign.v);
    try testing.expectEqual(@as(i64, 3), schema.foreign.part.size);
    try testing.expectEqual(@as(i64, 9), schema.clash.ticks);
    try testing.expectEqualStrings("changed", schema.whole.setting);
    try testing.expectEqual(@as(i64, 3), schema.chain.next.?.next.?.value);
    try testing.expectEqual(null, schema.chain.next.?.next.?.next);
    try testing.expectEqual(@as(i64, 4), schema.chain.children[0].value);
    try testing.expectEqual(@as(i64, 5), schema.chain.link.?.target.?.value);
    try testing.expectEqual(null, schema.chain.link.?.ends.?.second.?.target);
    try testing.expectEqualStrings("", schema.withEmpty);
    try testing.expectEqualStrings("a+", schema.pattern.regex);
    try testing.expectEqualSlices(u8, &.{ 0, 255 }, schema.raw);
    try testing.expectEqual(@as(i64, 255), schema.u8);
    try testing.expectEqualStrings("keyword", schema.@"error");
    try testing.expectEqual(@as(i64, 1), schema.@"with space");
}

test "generate reports a module that does not compile" {
    var project = try Project.init(&.{.{ "bad.pkl", "x: Nope = 1" }});
    defer project.deinit();
    const path = try std.fs.path.join(gpa, &.{ project.path, "bad.pkl" });
    defer gpa.free(path);
    var diag: std.ArrayList(u8) = .empty;
    defer diag.deinit(gpa);
    try testing.expectError(error.Evaluation, pkl.generate(gpa, testing.io, testing.environ, path, .{}, &diag));
    try expectDiagnostic(diag.items, "Nope");
}

const Port = struct {
    number: u16,

    pub fn fromValue(alloc: std.mem.Allocator, decoded: pkl.Value) pkl.typed.Error!Port {
        const number = try pkl.typed.decode(u16, alloc, decoded);
        if (number < 1024) return error.TypeMismatch;
        return .{ .number = number };
    }
};

test "decode uses a hand-written fromValue at any depth" {
    var ev = try open(.{});
    defer ev.deinit();
    var decoded = try ev.evaluateModule(pkl.textSource("ports = List(8080, 9090)\nlow = List(80)"));
    defer decoded.deinit();
    const ports = try pkl.typed.decode([]Port, gpa, decoded.value.get("ports").?);
    defer gpa.free(ports);
    try testing.expectEqual(@as(u16, 9090), ports[1].number);
    try testing.expectError(error.TypeMismatch, pkl.typed.decode([]Port, gpa, decoded.value.get("low").?));
}

test "output files, bytes and value" {
    var ev = try open(.{});
    defer ev.deinit();
    const source = pkl.textSource(
        \\output {
        \\  value = 42
        \\  text = "héllo"
        \\  files {
        \\    ["a.txt"] { text = "hello" }
        \\    ["dir/b.bin"] { bytes = Bytes(0, 255) }
        \\  }
        \\}
    );
    var files = try ev.evaluateOutputFiles(source);
    defer files.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), files.items.len);
    try testing.expectEqualStrings("hello", files.get("a.txt").?);
    try testing.expectEqualSlices(u8, &.{ 0, 255 }, files.get("dir/b.bin").?);

    const bytes = try ev.evaluateOutputBytes(source);
    defer gpa.free(bytes);
    try testing.expectEqualStrings("héllo", bytes);

    var output = try ev.evaluateOutputValue(source);
    defer output.deinit();
    try testing.expectEqual(@as(i64, 42), output.value.int);

    var none = try ev.evaluateOutputFiles(pkl.textSource("x = 1"));
    defer none.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), none.items.len);
}

fn capture(context: ?*anyopaque, message: []const u8, _: []const u8) void {
    const lines: *usize = @ptrCast(@alignCast(context.?));
    lines.* = std.mem.count(u8, message, "\n");
}

test "trace mode pretty prints over several lines" {
    for ([_]pkl.TraceMode{ .compact, .pretty }) |mode| {
        var lines: usize = 0;
        var ev = try open(.{ .trace_mode = mode, .logger = .{ .context = &lines, .trace = capture } });
        defer ev.deinit();
        var decoded = try ev.evaluateModule(pkl.textSource("x = trace(new Dynamic { a = 1; b = 2 })"));
        decoded.deinit();
        try testing.expectEqual(mode == .pretty, lines > 1);
    }
}

test "external readers serve resources and modules" {
    const reader = [_]pkl.ExternalReader{.{ .scheme = "greet", .executable = greet_reader }};
    var ev = try open(.{
        .allowed_modules = &.{ "greet:", "pkl:", "repl:" },
        .allowed_resources = &.{"greet:"},
        .external_module_readers = &reader,
        .external_resource_readers = &reader,
    });
    defer ev.deinit();
    var decoded = ev.evaluateModule(pkl.textSource(
        \\import "greet:canary" as bird
        \\module_ = bird.name
        \\resource = read("greet:Zig").text
    )) catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer decoded.deinit();
    try testing.expectEqualStrings("canary", decoded.value.get("module_").?.string);
    try testing.expectEqualStrings("Hello, Zig!", decoded.value.get("resource").?.string);

    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource("x = read(\"greet:nobody\")"), "x"));
    try expectDiagnostic(ev.diagnostic(), "NobodyToGreet");
}

test "a missing external reader fails the evaluation only" {
    var ev = try open(.{
        .allowed_resources = &.{"greet:"},
        .external_resource_readers = &.{.{ .scheme = "greet", .executable = "/nonexistent/reader", .arguments = &.{"-v"} }},
    });
    defer ev.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateExpression(pkl.textSource("x = read(\"greet:a\")"), "x"));
    var decoded = try ev.evaluateExpression(pkl.textSource("x = 1"), "x");
    decoded.deinit();
}

/// Answers each request with a small Pkl module that quotes the request.
const HttpServer = struct {
    server: std.Io.net.Server,
    thread: std.Thread,
    stopping: std.atomic.Value(bool) = .init(false),

    fn start(self: *HttpServer) !u16 {
        const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
        self.* = .{ .server = try address.listen(testing.io, .{}), .thread = undefined };
        errdefer self.server.deinit(testing.io);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self.server.socket.address.getPort();
    }

    fn finish(self: *HttpServer) void {
        self.stopping.store(true, .release);
        // Wake `accept`.
        if (self.server.socket.address.connect(testing.io, .{ .mode = .stream })) |stream| stream.close(testing.io) else |_| {}
        self.thread.join();
        self.server.deinit(testing.io);
    }

    fn run(self: *HttpServer) void {
        while (!self.stopping.load(.acquire)) respond(&self.server) catch {};
    }

    fn respond(server: *std.Io.net.Server) !void {
        const stream = try server.accept(testing.io);
        defer stream.close(testing.io);
        var in_buf: [4096]u8 = undefined;
        var out_buf: [512]u8 = undefined;
        var in = stream.reader(testing.io, &in_buf);
        var out = stream.writer(testing.io, &out_buf);
        const line = std.mem.trimEnd(u8, try in.interface.takeDelimiterInclusive('\n'), "\r\n");
        var body_buf: [256]u8 = undefined;
        const body = try std.fmt.bufPrint(&body_buf, "request = \"{s}\"", .{line});
        while (std.mem.trimEnd(u8, try in.interface.takeDelimiterInclusive('\n'), "\r\n").len > 0) {}
        try out.interface.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
        try out.interface.flush();
    }
};

fn expectRequest(options: pkl.Options, uri: []const u8, expected: []const u8) !void {
    var ev = try open(options);
    defer ev.deinit();
    var decoded = ev.evaluateExpression(pkl.uriSource(uri), "request") catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer decoded.deinit();
    try testing.expectEqualStrings(expected, decoded.value.string);
}

test "http rewrites and proxy" {
    var server: HttpServer = undefined;
    const port = try server.start();
    defer server.finish();
    var buf: [2][64]u8 = undefined;
    const mirror = try std.fmt.bufPrint(&buf[0], "http://127.0.0.1:{d}/mirror/", .{port});
    const proxy = try std.fmt.bufPrint(&buf[1], "http://127.0.0.1:{d}", .{port});
    const allowed = &[_][]const u8{ "http:", "https:", "pkl:", "repl:" };

    try expectRequest(.{
        .allowed_modules = allowed,
        .http = .{ .rewrites = &.{.{ .name = "https://pkl.invalid/", .value = mirror }} },
    }, "https://pkl.invalid/a.pkl", "GET /mirror/a.pkl HTTP/1.1");
    try expectRequest(.{
        .allowed_modules = allowed,
        .http = .{ .proxy = .{ .address = proxy, .no_proxy = &.{"direct.invalid"} } },
    }, "http://pkl.invalid/b.pkl", "GET http://pkl.invalid/b.pkl HTTP/1.1");
}

test "invalid certificates are rejected" {
    var ev = open(.{ .http = .{ .ca_certificates = "not a certificate" } }) catch return;
    defer ev.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateModule(pkl.uriSource("https://pkl.invalid/a.pkl")));
}

test "project http, trace and external reader settings apply" {
    var server: HttpServer = undefined;
    const port = try server.start();
    defer server.finish();
    const executable = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, greet_reader, gpa);
    defer gpa.free(executable);
    const text = try std.fmt.allocPrint(gpa,
        \\amends "pkl:Project"
        \\evaluatorSettings {{
        \\  allowedModules {{ "https:"; "http:"; "pkl:"; "repl:"; "greet:" }}
        \\  allowedResources {{ "greet:" }}
        \\  traceMode = "pretty"
        \\  http {{
        \\    proxy {{ noProxy {{ "127.0.0.1" }} }}
        \\    rewrites {{ ["https://pkl.invalid/"] = "http://127.0.0.1:{d}/" }}
        \\  }}
        \\  externalModuleReaders {{ ["greet"] {{ executable = "{s}" }} }}
        \\  externalResourceReaders {{ ["greet"] {{ executable = "{s}"; arguments {{ "unused" }} }} }}
        \\}}
    , .{ port, executable, executable });
    defer gpa.free(text);
    var project = try Project.init(&.{ .{ "PklProject", text }, .{ "PklProject.deps.json", empty_deps } });
    defer project.deinit();

    var lines: usize = 0;
    var ev = try pkl.Evaluator.openProject(gpa, testing.io, testing.environ, project.path, .{
        .logger = .{ .context = &lines, .trace = capture },
    });
    defer ev.deinit();
    var decoded = ev.evaluateModule(pkl.textSource(
        \\import "https://pkl.invalid/c.pkl" as remote
        \\import "greet:canary" as bird
        \\a = remote.request
        \\b = bird.name
        \\c = read("greet:Zig").text
        \\d = trace(new Dynamic { x = 1; y = 2 })
    )) catch |err| {
        std.debug.print("{s}\n", .{ev.diagnostic()});
        return err;
    };
    defer decoded.deinit();
    try testing.expectEqualStrings("GET /c.pkl HTTP/1.1", decoded.value.get("a").?.string);
    try testing.expectEqualStrings("canary", decoded.value.get("b").?.string);
    try testing.expectEqualStrings("Hello, Zig!", decoded.value.get("c").?.string);
    try testing.expect(lines > 1);
}

test "root_dir confines file modules" {
    var project = try Project.init(&.{ .{ "in/a.pkl", "x = 1" }, .{ "b.pkl", "x = 2" } });
    defer project.deinit();
    const root = try std.fs.path.join(gpa, &.{ project.path, "in" });
    defer gpa.free(root);
    var ev = try open(.{ .root_dir = root });
    defer ev.deinit();
    const inside = try project.uri("in/a.pkl");
    defer gpa.free(inside);
    const outside = try project.uri("b.pkl");
    defer gpa.free(outside);
    var decoded = try ev.evaluateModule(pkl.uriSource(inside));
    decoded.deinit();
    try testing.expectError(error.Evaluation, ev.evaluateModule(pkl.uriSource(outside)));
}
