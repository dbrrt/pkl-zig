//! Custom module and resource readers, and the messages that serve them.
//!
//! The same readers can be given to an evaluator (`Options.module_readers`,
//! `Options.resource_readers`) or served by a separate program with
//! `serveExternal`, which Pkl starts through its external reader settings.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const msgpack = @import("msgpack.zig");

pub const PathElement = struct {
    name: []const u8,
    is_directory: bool,
};

pub const ResourceReader = struct {
    scheme: []const u8,
    has_hierarchical_uris: bool,
    is_globbable: bool,
    context: ?*anyopaque = null,
    /// Return resource bytes allocated with `gpa`. The caller frees them.
    read: *const fn (context: ?*anyopaque, uri: []const u8, gpa: Allocator) anyerror![]u8,
    /// Return elements allocated with `gpa`, including each `name`. The caller frees them.
    list: ?*const fn (context: ?*anyopaque, uri: []const u8, gpa: Allocator) anyerror![]PathElement = null,
};

pub const ModuleReader = struct {
    scheme: []const u8,
    has_hierarchical_uris: bool,
    is_globbable: bool,
    is_local: bool,
    context: ?*anyopaque = null,
    /// Return module source allocated with `gpa`. The caller frees it.
    read: *const fn (context: ?*anyopaque, uri: []const u8, gpa: Allocator) anyerror![]u8,
    /// Return elements allocated with `gpa`, including each `name`. The caller frees them.
    list: ?*const fn (context: ?*anyopaque, uri: []const u8, gpa: Allocator) anyerror![]PathElement = null,
};

pub const Readers = struct {
    modules: []const ModuleReader = &.{},
    resources: []const ResourceReader = &.{},
};

pub const Code = struct {
    pub const read_resource: i64 = 0x26;
    pub const read_module: i64 = 0x28;
    pub const list_resources: i64 = 0x2a;
    pub const list_modules: i64 = 0x2c;
    pub const initialize_module_reader: i64 = 0x2e;
    pub const initialize_resource_reader: i64 = 0x30;
    pub const close_external_process: i64 = 0x32;
};

/// The encoded response to a read or list request, or null when `code` is
/// another message or the request is malformed. A failing reader is not an
/// error here: its error name is the response. The caller frees the result.
pub fn answer(gpa: Allocator, readers: Readers, code: i64, request: msgpack.Value) Allocator.Error!?[]u8 {
    switch (code) {
        Code.read_resource, Code.read_module, Code.list_resources, Code.list_modules => {},
        else => return null,
    }
    const request_id = intField(request, "requestId") orelse return null;
    const evaluator_id = intField(request, "evaluatorId") orelse return null;
    const uri = stringField(request, "uri") orelse "";

    var enc = msgpack.Encoder.init(gpa);
    defer enc.deinit();
    try enc.array(2);
    try enc.int(code + 1); // each response code follows its request
    try enc.map(3);
    try enc.string("requestId");
    try enc.int(request_id);
    try enc.string("evaluatorId");
    try enc.int(evaluator_id);

    const scheme = uri[0 .. std.mem.indexOfScalar(u8, uri, ':') orelse uri.len];
    switch (code) {
        Code.read_resource, Code.read_module => {
            const is_module = code == Code.read_module;
            const result = if (is_module)
                readWith(findReader(ModuleReader, readers.modules, scheme), uri, gpa)
            else
                readWith(findReader(ResourceReader, readers.resources, scheme), uri, gpa);
            if (result) |contents| {
                defer gpa.free(contents);
                try enc.string("contents");
                if (is_module) try enc.string(contents) else try enc.binary(contents);
            } else |err| try putError(&enc, err);
        },
        else => {
            const result = if (code == Code.list_modules)
                listWith(findReader(ModuleReader, readers.modules, scheme), uri, gpa)
            else
                listWith(findReader(ResourceReader, readers.resources, scheme), uri, gpa);
            if (result) |elements| {
                defer {
                    for (elements) |element| gpa.free(element.name);
                    gpa.free(elements);
                }
                try enc.string("pathElements");
                try enc.array(elements.len);
                for (elements) |element| {
                    try enc.map(2);
                    try enc.string("name");
                    try enc.string(element.name);
                    try enc.string("isDirectory");
                    try enc.boolean(element.is_directory);
                }
            } else |err| try putError(&enc, err);
        },
    }
    return try enc.toOwnedSlice();
}

fn findReader(comptime R: type, items: []const R, scheme: []const u8) ?R {
    for (items) |item| if (std.mem.eql(u8, item.scheme, scheme)) return item;
    return null;
}

fn readWith(reader: anytype, uri: []const u8, gpa: Allocator) anyerror![]u8 {
    const found = reader orelse return error.NoReaderForScheme;
    return found.read(found.context, uri, gpa);
}

fn listWith(reader: anytype, uri: []const u8, gpa: Allocator) anyerror![]PathElement {
    const found = reader orelse return error.NoReaderForScheme;
    const list = found.list orelse return error.ReaderCannotList;
    return list(found.context, uri, gpa);
}

fn putError(enc: *msgpack.Encoder, err: anyerror) Allocator.Error!void {
    try enc.string("error");
    try enc.string(@errorName(err));
}

pub fn encodeModuleReader(enc: *msgpack.Encoder, reader: ModuleReader) Allocator.Error!void {
    try enc.map(4);
    try encodeCommon(enc, reader);
    try enc.string("isLocal");
    try enc.boolean(reader.is_local);
}

pub fn encodeResourceReader(enc: *msgpack.Encoder, reader: ResourceReader) Allocator.Error!void {
    try enc.map(3);
    try encodeCommon(enc, reader);
}

fn encodeCommon(enc: *msgpack.Encoder, reader: anytype) Allocator.Error!void {
    try enc.string("scheme");
    try enc.string(reader.scheme);
    try enc.string("hasHierarchicalUris");
    try enc.boolean(reader.has_hierarchical_uris);
    try enc.string("isGlobbable");
    try enc.boolean(reader.is_globbable);
}

/// Serve `readers` to the Pkl process that started this program as an external
/// reader. Returns when Pkl asks it to stop, or closes the input. Standard
/// output carries the protocol, so the program must not print to it.
pub fn serveExternal(gpa: Allocator, io: Io, readers: Readers) !void {
    var in_buf: [8192]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &in_buf);
    var out_buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &out_buf);
    return serve(gpa, readers, &stdin.interface, &stdout.interface);
}

fn serve(gpa: Allocator, readers: Readers, in: *Io.Reader, out: *Io.Writer) !void {
    while (true) {
        _ = in.peekByte() catch |err| switch (err) {
            error.EndOfStream => return,
            else => return err,
        };
        var message = try msgpack.decode(in, gpa);
        defer message.deinit(gpa);
        const code, const request = unpack(message) orelse return error.InvalidMessagePack;
        const response = switch (code) {
            Code.close_external_process => return,
            Code.initialize_module_reader, Code.initialize_resource_reader => try initialized(gpa, readers, code, request),
            else => try answer(gpa, readers, code, request),
        } orelse continue;
        defer gpa.free(response);
        try out.writeAll(response);
        try out.flush();
    }
}

fn initialized(gpa: Allocator, readers: Readers, code: i64, request: msgpack.Value) Allocator.Error!?[]u8 {
    const request_id = intField(request, "requestId") orelse return null;
    const scheme = stringField(request, "scheme") orelse "";
    var enc = msgpack.Encoder.init(gpa);
    defer enc.deinit();
    try enc.array(2);
    try enc.int(code + 1);
    try enc.map(2);
    try enc.string("requestId");
    try enc.int(request_id);
    try enc.string("spec");
    // A null spec tells Pkl that this program does not know the scheme.
    if (code == Code.initialize_module_reader) {
        if (findReader(ModuleReader, readers.modules, scheme)) |reader| try encodeModuleReader(&enc, reader) else try enc.nil();
    } else {
        if (findReader(ResourceReader, readers.resources, scheme)) |reader| try encodeResourceReader(&enc, reader) else try enc.nil();
    }
    return try enc.toOwnedSlice();
}

/// The code and body of a protocol message.
pub fn unpack(message: msgpack.Value) ?struct { i64, msgpack.Value } {
    if (message != .array or message.array.len != 2 or message.array[0] != .int) return null;
    return .{ message.array[0].int, message.array[1] };
}

pub fn intField(payload: msgpack.Value, key: []const u8) ?i64 {
    const field = payload.get(key) orelse return null;
    return if (field == .int) field.int else null;
}

pub fn stringField(payload: msgpack.Value, key: []const u8) ?[]const u8 {
    const field = payload.get(key) orelse return null;
    return if (field == .string) field.string else null;
}

fn testRead(_: ?*anyopaque, uri: []const u8, gpa: Allocator) anyerror![]u8 {
    return gpa.dupe(u8, uri);
}

fn serveOnce(gpa: Allocator, input: []const u8) ![]u8 {
    var in = Io.Reader.fixed(input);
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try serve(gpa, .{ .resources = &.{.{
        .scheme = "echo",
        .has_hierarchical_uris = false,
        .is_globbable = false,
        .read = testRead,
    }} }, &in, &out.writer);
    return out.toOwnedSlice();
}

test "an external reader answers, reports errors, and stops when told" {
    const gpa = std.testing.allocator;
    var enc = msgpack.Encoder.init(gpa);
    defer enc.deinit();
    for ([_][]const u8{ "echo", "nope" }) |scheme| {
        try enc.array(2);
        try enc.int(Code.initialize_resource_reader);
        try enc.map(2);
        try enc.string("requestId");
        try enc.int(1);
        try enc.string("scheme");
        try enc.string(scheme);
    }
    for ([_]i64{ Code.read_resource, Code.list_resources, Code.read_module }) |code| {
        try enc.array(2);
        try enc.int(code);
        try enc.map(3);
        try enc.string("requestId");
        try enc.int(2);
        try enc.string("evaluatorId");
        try enc.int(3);
        try enc.string("uri");
        try enc.string("echo:hi");
    }
    try enc.array(2);
    try enc.int(Code.close_external_process);
    try enc.map(0);
    try enc.string("never read");

    const output = try serveOnce(gpa, enc.bytes.items);
    defer gpa.free(output);
    var reader = Io.Reader.fixed(output);
    var responses: [5]msgpack.Value = undefined;
    for (&responses) |*response| response.* = try msgpack.decode(&reader, gpa);
    defer for (&responses) |*response| response.deinit(gpa);

    try std.testing.expectEqualStrings("echo", unpack(responses[0]).?[1].get("spec").?.get("scheme").?.string);
    try std.testing.expect(unpack(responses[1]).?[1].get("spec").? == .nil);
    try std.testing.expectEqual(@as(i64, 0x27), unpack(responses[2]).?[0]);
    try std.testing.expectEqualStrings("echo:hi", unpack(responses[2]).?[1].get("contents").?.binary);
    try std.testing.expectEqualStrings("ReaderCannotList", stringField(unpack(responses[3]).?[1], "error").?);
    try std.testing.expectEqualStrings("NoReaderForScheme", stringField(unpack(responses[4]).?[1], "error").?);
}

test "an external reader stops at the end of input and rejects garbage" {
    const gpa = std.testing.allocator;
    const nothing = try serveOnce(gpa, &.{});
    defer gpa.free(nothing);
    try std.testing.expectEqual(@as(usize, 0), nothing.len);
    try std.testing.expectError(error.InvalidMessagePack, serveOnce(gpa, &.{0x01}));
    try std.testing.expectError(error.EndOfStream, serveOnce(gpa, &.{0x92}));
}
