//! An external reader: a program that Pkl starts to serve the `greet` scheme.
//! It works with any Pkl host, also with the `pkl` program:
//!
//!   zig build example
//!   pkl eval --external-resource-reader greet=zig-out/bin/greet-reader \
//!     --allowed-resources greet: -x 'read("greet:Zig").text' module.pkl

const std = @import("std");
const pkl = @import("pkl");

fn read(_: ?*anyopaque, uri: []const u8, gpa: std.mem.Allocator) anyerror![]u8 {
    const name = uri["greet:".len..];
    if (std.mem.eql(u8, name, "nobody")) return error.NobodyToGreet;
    return std.fmt.allocPrint(gpa, "Hello, {s}!", .{name});
}

fn readModule(_: ?*anyopaque, uri: []const u8, gpa: std.mem.Allocator) anyerror![]u8 {
    return std.fmt.allocPrint(gpa, "name = \"{s}\"", .{uri["greet:".len..]});
}

pub fn main(init: std.process.Init) !void {
    try pkl.serveExternal(init.gpa, init.io, .{
        .resources = &.{.{
            .scheme = "greet",
            .has_hierarchical_uris = false,
            .is_globbable = false,
            .read = read,
        }},
        .modules = &.{.{
            .scheme = "greet",
            .has_hierarchical_uris = false,
            .is_globbable = false,
            .is_local = false,
            .read = readModule,
        }},
    });
}
