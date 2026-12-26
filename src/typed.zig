//! Helpers for turning a dynamic `Value` into ordinary Zig data.
//! Generated code and hand-written loaders share these.

const std = @import("std");
const Allocator = std.mem.Allocator;
const value = @import("value.zig");

pub const Value = value.Value;
pub const Object = value.Object;
pub const Duration = value.Duration;
pub const DataSize = value.DataSize;
pub const IntSeq = value.IntSeq;

pub const Error = error{
    TypeMismatch,
    MissingField,
    OutOfMemory,
};

pub fn asObject(decoded: Value) error{TypeMismatch}!Object {
    return switch (decoded) {
        .object => |object| object,
        else => error.TypeMismatch,
    };
}

pub fn field(object: Object, name: []const u8) error{MissingField}!Value {
    return object.get(name) orelse error.MissingField;
}

pub fn dupeString(gpa: Allocator, decoded: Value) error{ TypeMismatch, OutOfMemory }![]u8 {
    return switch (decoded) {
        .string => |s| gpa.dupe(u8, s),
        else => error.TypeMismatch,
    };
}

pub fn asInt(_: Allocator, decoded: Value) error{TypeMismatch}!i64 {
    return switch (decoded) {
        .int => |n| n,
        else => error.TypeMismatch,
    };
}

pub fn asFloat(_: Allocator, decoded: Value) error{TypeMismatch}!f64 {
    return switch (decoded) {
        .float => |n| n,
        .int => |n| @floatFromInt(n),
        else => error.TypeMismatch,
    };
}

pub fn asBool(_: Allocator, decoded: Value) error{TypeMismatch}!bool {
    return switch (decoded) {
        .boolean => |b| b,
        else => error.TypeMismatch,
    };
}

pub fn asDuration(_: Allocator, decoded: Value) error{TypeMismatch}!Duration {
    return switch (decoded) {
        .duration => |d| d,
        else => error.TypeMismatch,
    };
}

pub fn asDataSize(_: Allocator, decoded: Value) error{TypeMismatch}!DataSize {
    return switch (decoded) {
        .data_size => |d| d,
        else => error.TypeMismatch,
    };
}

pub fn asIntSeq(_: Allocator, decoded: Value) error{TypeMismatch}!IntSeq {
    return switch (decoded) {
        .int_seq => |s| s,
        else => error.TypeMismatch,
    };
}

pub fn dupeBytes(gpa: Allocator, decoded: Value) error{ TypeMismatch, OutOfMemory }![]u8 {
    return switch (decoded) {
        .bytes => |b| gpa.dupe(u8, b),
        else => error.TypeMismatch,
    };
}

pub fn asEnum(comptime E: type, decoded: Value) error{TypeMismatch}!E {
    const text = switch (decoded) {
        .string => |s| s,
        else => return error.TypeMismatch,
    };
    return std.meta.stringToEnum(E, text) orelse error.TypeMismatch;
}

pub fn clone(gpa: Allocator, decoded: Value) Allocator.Error!Value {
    return decoded.clone(gpa);
}

pub fn optional(comptime T: type, gpa: Allocator, decoded: Value, comptime decode_fn: anytype) !?T {
    if (decoded == .null) return null;
    return try decode_fn(gpa, decoded);
}

pub fn list(comptime T: type, gpa: Allocator, decoded: Value, comptime decode_fn: anytype) ![]T {
    const items = switch (decoded) {
        .list => |xs| xs,
        .set => |xs| xs,
        else => return error.TypeMismatch,
    };
    const out = try gpa.alloc(T, items.len);
    var filled: usize = 0;
    errdefer {
        for (out[0..filled]) |*item| free(gpa, item);
        gpa.free(out);
    }
    for (items) |item| {
        out[filled] = try decode_fn(gpa, item);
        filled += 1;
    }
    return out;
}

/// Marks the generic containers so that `decode` can recognise them.
const Kind = enum { map, pair };

pub fn Entries(comptime K: type, comptime V: type) type {
    return struct {
        const Self = @This();
        pub const pkl_kind: Kind = .map;
        pub const Key = K;
        pub const Val = V;
        pub const Item = struct { key: K, value: V };
        items: []Item,

        pub fn deinit(self: *Self, gpa: Allocator) void {
            for (self.items) |*item| {
                free(gpa, &item.key);
                free(gpa, &item.value);
            }
            gpa.free(self.items);
        }

        pub fn get(self: Self, key: []const u8) ?V {
            if (K != []u8 and K != []const u8) @compileError("get needs string keys");
            for (self.items) |item| {
                if (std.mem.eql(u8, item.key, key)) return item.value;
            }
            return null;
        }
    };
}

pub fn map(
    comptime K: type,
    comptime V: type,
    gpa: Allocator,
    decoded: Value,
    comptime decode_key: anytype,
    comptime decode_val: anytype,
) !Entries(K, V) {
    const entries = switch (decoded) {
        .map => |xs| xs,
        else => return error.TypeMismatch,
    };
    const Map = Entries(K, V);
    const items = try gpa.alloc(Map.Item, entries.len);
    var filled: usize = 0;
    errdefer {
        for (items[0..filled]) |*item| {
            free(gpa, &item.key);
            free(gpa, &item.value);
        }
        gpa.free(items);
    }
    for (entries) |entry| {
        var key: K = try decode_key(gpa, entry.key);
        errdefer free(gpa, &key);
        items[filled] = .{ .key = key, .value = try decode_val(gpa, entry.value) };
        filled += 1;
    }
    return .{ .items = items };
}

pub fn PairOf(comptime A: type, comptime B: type) type {
    return struct {
        pub const pkl_kind: Kind = .pair;
        pub const First = A;
        pub const Second = B;
        first: A,
        second: B,

        pub fn deinit(self: *@This(), gpa: Allocator) void {
            free(gpa, &self.first);
            free(gpa, &self.second);
        }
    };
}

pub fn pair(
    comptime A: type,
    comptime B: type,
    gpa: Allocator,
    decoded: Value,
    comptime decode_first: anytype,
    comptime decode_second: anytype,
) !PairOf(A, B) {
    return switch (decoded) {
        .pair => |item| {
            var first: A = try decode_first(gpa, item.first);
            errdefer free(gpa, &first);
            return .{ .first = first, .second = try decode_second(gpa, item.second) };
        },
        else => error.TypeMismatch,
    };
}

/// Decode `decoded` into any supported Zig type. The result owns its memory;
/// release it with `free`.
///
/// Supports `bool`, integers, floats, `[]u8` and `[]const u8` (String or
/// Bytes), enums (by tag name), optionals, slices (List, Listing or Set),
/// `*T`, `Entries`, `PairOf`, the Pkl value types, `Value`, and structs. A struct
/// with a `fromValue` function decodes through it, any other struct through
/// `decodeFields`.
pub fn decode(comptime T: type, gpa: Allocator, decoded: Value) Error!T {
    if (T == Value) return decoded.clone(gpa);
    if (T == Duration) return asDuration(gpa, decoded);
    if (T == DataSize) return asDataSize(gpa, decoded);
    if (T == IntSeq) return asIntSeq(gpa, decoded);
    switch (@typeInfo(T)) {
        .bool => return asBool(gpa, decoded),
        .int => return std.math.cast(T, try asInt(gpa, decoded)) orelse error.TypeMismatch,
        .float => return @floatCast(try asFloat(gpa, decoded)),
        .@"enum" => return asEnum(T, decoded),
        .optional => |info| return if (decoded == .null) null else try decode(info.child, gpa, decoded),
        .pointer => |info| {
            if (info.size == .one) {
                const out = try gpa.create(info.child);
                errdefer gpa.destroy(out);
                out.* = try decode(info.child, gpa, decoded);
                return out;
            }
            if (info.size != .slice) @compileError("cannot decode Pkl into " ++ @typeName(T));
            if (info.child == u8) return switch (decoded) {
                .string, .bytes => |s| gpa.dupe(u8, s),
                else => error.TypeMismatch,
            };
            return list(info.child, gpa, decoded, decoder(info.child));
        },
        .@"struct" => {
            if (@hasDecl(T, "pkl_kind")) switch (T.pkl_kind) {
                .map => return map(T.Key, T.Val, gpa, decoded, decoder(T.Key), decoder(T.Val)),
                .pair => return pair(T.First, T.Second, gpa, decoded, decoder(T.First), decoder(T.Second)),
            };
            if (@hasDecl(T, "fromValue")) return T.fromValue(gpa, decoded);
            return decodeFields(T, gpa, decoded);
        },
        else => @compileError("cannot decode Pkl into " ++ @typeName(T)),
    }
}

fn decoder(comptime T: type) fn (Allocator, Value) Error!T {
    return struct {
        fn call(gpa: Allocator, decoded: Value) Error!T {
            return decode(T, gpa, decoded);
        }
    }.call;
}

/// Decode a Pkl object into the fields of struct `T`, matched by name. A
/// property that is absent is `error.MissingField`, unless the field is
/// optional. Properties without a matching field are ignored.
pub fn decodeFields(comptime T: type, gpa: Allocator, decoded: Value) Error!T {
    const object = try asObject(decoded);
    var out: T = undefined;
    var filled: usize = 0;
    fillFields(T, gpa, object, &out, &filled) catch |err| {
        inline for (@typeInfo(T).@"struct".fields, 0..) |info, i| {
            if (i < filled) free(gpa, &@field(out, info.name));
        }
        return err;
    };
    return out;
}

// Separate from `decodeFields` so that the cleanup is compiled once, and not
// once for each field that can fail.
fn fillFields(comptime T: type, gpa: Allocator, object: Object, out: *T, filled: *usize) Error!void {
    inline for (@typeInfo(T).@"struct".fields) |info| {
        const found = object.get(info.name) orelse
            if (@typeInfo(info.type) == .optional) Value.null else return error.MissingField;
        @field(out, info.name) = try decode(info.type, gpa, found);
        filled.* += 1;
    }
}

/// Release every field of a struct filled by `decodeFields`.
pub fn freeFields(gpa: Allocator, ptr: anytype) void {
    inline for (@typeInfo(@TypeOf(ptr.*)).@"struct".fields) |info| free(gpa, &@field(ptr.*, info.name));
}

/// Release memory owned by `ptr.*`. Structs with a `deinit(Allocator)` method
/// are forwarded to it, other structs are freed field by field. Slices are freed element-wise, except `[]u8`, which is
/// a string or byte buffer.
pub fn free(gpa: Allocator, ptr: anytype) void {
    freeTyped(@TypeOf(ptr.*), gpa, ptr);
}

fn freeTyped(comptime T: type, gpa: Allocator, ptr: *T) void {
    switch (@typeInfo(T)) {
        .pointer => |info| switch (info.size) {
            .slice => {
                if (info.child != u8) {
                    for (@constCast(ptr.*)) |*element| freeTyped(info.child, gpa, element);
                }
                gpa.free(ptr.*);
            },
            .one => {
                freeTyped(info.child, gpa, ptr.*);
                gpa.destroy(ptr.*);
            },
            else => {},
        },
        .optional => |info| {
            if (ptr.*) |*payload| freeTyped(info.child, gpa, payload);
        },
        .@"union" => {
            if (T == Value) ptr.deinit(gpa);
        },
        .@"struct" => {
            if (@hasDecl(T, "deinit")) ptr.deinit(gpa) else freeFields(gpa, ptr);
        },
        else => {},
    }
}

const Sample = struct {
    name: []const u8,
    mode: enum { on, off },
    small: u8,
    ratio: f32,
    note: ?[]u8,
    tags: []const []const u8,
    ports: Entries([]u8, []i64),
    pair: PairOf([]u8, Value),
    inner: struct { label: []u8 },
};

fn sampleValue(arena: Allocator) !Value {
    const str = struct {
        fn str(a: Allocator, text: []const u8) !Value {
            return .{ .string = try a.dupe(u8, text) };
        }
    }.str;
    var props: std.StringArrayHashMapUnmanaged(Value) = .empty;
    try props.put(arena, "name", try str(arena, "svc"));
    try props.put(arena, "mode", try str(arena, "off"));
    try props.put(arena, "small", .{ .int = 255 });
    try props.put(arena, "ratio", .{ .int = 2 });
    try props.put(arena, "tags", .{ .set = try arena.dupe(Value, &.{ try str(arena, "a"), try str(arena, "b") }) });
    const ports = try arena.dupe(Value, &.{ .{ .int = 80 }, .{ .int = 443 } });
    try props.put(arena, "ports", .{ .map = try arena.dupe(value.Entry, &.{
        .{ .key = try str(arena, "web"), .value = .{ .list = ports } },
        .{ .key = try str(arena, "none"), .value = .{ .list = &.{} } },
    }) });
    const both = try arena.create(value.Pair);
    both.* = .{ .first = try str(arena, "l"), .second = try str(arena, "r") };
    try props.put(arena, "pair", .{ .pair = both });
    var inner: std.StringArrayHashMapUnmanaged(Value) = .empty;
    try inner.put(arena, "label", try str(arena, "deep"));
    try props.put(arena, "inner", .{ .object = .{ .class_name = &.{}, .module_uri = &.{}, .properties = inner } });
    try props.put(arena, "ignored", .{ .int = 1 });
    return .{ .object = .{ .class_name = &.{}, .module_uri = &.{}, .properties = props } };
}

fn decodeSample(gpa: Allocator, decoded: Value) !void {
    var sample = try decode(Sample, gpa, decoded);
    defer free(gpa, &sample);
    try std.testing.expectEqualStrings("svc", sample.name);
    try std.testing.expectEqual(.off, sample.mode);
    try std.testing.expectEqual(@as(u8, 255), sample.small);
    try std.testing.expectEqual(@as(f32, 2), sample.ratio);
    try std.testing.expectEqual(null, sample.note);
    try std.testing.expectEqualStrings("b", sample.tags[1]);
    try std.testing.expectEqualSlices(i64, &.{ 80, 443 }, sample.ports.get("web").?);
    try std.testing.expectEqual(null, sample.ports.get("missing"));
    try std.testing.expectEqualStrings("r", sample.pair.second.string);
    try std.testing.expectEqualStrings("deep", sample.inner.label);
}

test "decode fills a plain struct and frees it when any allocation fails" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const decoded = try sampleValue(arena.allocator());
    try std.testing.checkAllAllocationFailures(std.testing.allocator, decodeSample, .{decoded});
}

test "decode reports mismatches" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.TypeMismatch, decode(u8, gpa, .{ .int = 256 }));
    try std.testing.expectError(error.TypeMismatch, decode(u8, gpa, .{ .int = -1 }));
    try std.testing.expectError(error.TypeMismatch, decode(i64, gpa, .{ .float = 1 }));
    try std.testing.expectError(error.TypeMismatch, decode([]u8, gpa, .null));
    try std.testing.expectError(error.TypeMismatch, decode([]i64, gpa, .{ .int = 1 }));
    try std.testing.expectError(error.TypeMismatch, decode(Sample, gpa, .{ .int = 1 }));
    var text = "sideways".*;
    try std.testing.expectError(error.TypeMismatch, decode(enum { up, down }, gpa, .{ .string = &text }));
    const empty = Value{ .object = .{ .class_name = &.{}, .module_uri = &.{} } };
    try std.testing.expectError(error.MissingField, decode(struct { x: i64 }, gpa, empty));
    try std.testing.expectEqual(null, (try decode(struct { x: ?i64 }, gpa, empty)).x);
}

test "decode frees earlier items when a later one mismatches" {
    const gpa = std.testing.allocator;
    var text = "a".*;
    var items = [_]Value{ .{ .string = &text }, .{ .int = 1 } };
    try std.testing.expectError(error.TypeMismatch, decode([][]u8, gpa, .{ .list = &items }));
    var both = value.Pair{ .first = items[0], .second = items[1] };
    try std.testing.expectError(error.TypeMismatch, decode(PairOf([]u8, []u8), gpa, .{ .pair = &both }));
    var entries = [_]value.Entry{.{ .key = items[0], .value = items[1] }};
    try std.testing.expectError(error.TypeMismatch, decode(Entries([]u8, []u8), gpa, .{ .map = &entries }));
}
