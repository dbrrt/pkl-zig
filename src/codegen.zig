//! Generate Zig structs from a Pkl module's schema.
//!
//! A small Pkl program reflects on the target module. The generator prints one
//! struct per class, plus `fromValue` and `deinit`. `fromValue` copies into the
//! allocator it is given.
//!
//! Type aliases are replaced by what they stand for. Classes of
//! imported modules are written to the same file. Types with no Zig counterpart
//! (mixed unions, `Dynamic`, `Regex`) become `pkl.Value`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const evaluator = @import("evaluator.zig");
const value = @import("value.zig");

pub const GenerateOptions = struct {
    /// Name used in the generated `@import`.
    import_name: []const u8 = "pkl",
    evaluator: evaluator.Options = .{},
};

pub const File = struct {
    filename: []u8,
    contents: []u8,
    gpa: Allocator,

    pub fn deinit(self: *File) void {
        self.gpa.free(self.filename);
        self.gpa.free(self.contents);
    }
};

const reflect_template =
    \\import "pkl:reflect" as reflect
    \\import "%TARGET%" as target
    \\
    \\local mod = reflect.Module(target)
    \\
    \\// Classes of the standard library are not generated.
    \\function isUser(c) = !c.enclosingDeclaration.uri.startsWith("pkl:")
    \\function ref(c) = "\(c.enclosingDeclaration.uri)#\(c.name)"
    \\
    \\function typeDesc(t) =
    \\  let (cn = t.getClass().simpleName)
    \\    if (cn == "DeclaredType" && t.referent.getClass().simpleName == "TypeAlias") typeDesc(t.referent.referent)
    \\    else if (cn == "DeclaredType") new Dynamic { kind = "declared"; name = t.referent.name; classRef = if (isUser(t.referent)) ref(t.referent) else null; args = t.typeArguments.map((a) -> typeDesc(a)) }
    \\    else if (cn == "NullableType") new Dynamic { kind = "nullable"; of = typeDesc(t.member) }
    \\    else if (cn == "UnionType") new Dynamic { kind = "union"; members = t.members.map((a) -> typeDesc(a)) }
    \\    else if (cn == "StringLiteralType") new Dynamic { kind = "stringLiteral"; value = t.value }
    \\    else new Dynamic { kind = "unknown" }
    \\
    \\// The user classes that `typeDesc` names in declared, nullable and argument
    \\// positions. Unions become `pkl.Value`, so their members are not needed.
    \\function classesOf(t): List =
    \\  let (cn = t.getClass().simpleName)
    \\    if (cn == "DeclaredType" && t.referent.getClass().simpleName == "TypeAlias") classesOf(t.referent.referent)
    \\    else if (cn == "DeclaredType") (if (isUser(t.referent)) List(t.referent) else List()) + t.typeArguments.toList().flatMap((a) -> classesOf(a))
    \\    else if (cn == "NullableType") classesOf(t.member)
    \\    else List()
    \\
    \\function props(c) = c.allProperties.values.filter((p) -> !p.modifiers.contains("hidden") && !p.modifiers.contains("local"))
    \\
    \\function reach(pending: List, seen: Map): Map =
    \\  if (pending.isEmpty) seen
    \\  else if (seen.containsKey(ref(pending.first))) reach(pending.drop(1), seen)
    \\  else reach(pending.drop(1) + props(pending.first).toList().flatMap((p) -> classesOf(p.type)), seen.put(ref(pending.first), pending.first))
    \\
    \\function propDesc(p) = new Dynamic { name = p.name; doc = p.docComment; type = typeDesc(p.type) }
    \\function classDesc(c) = new Dynamic {
    \\  ref = module.ref(c)
    \\  isLocal = c.enclosingDeclaration.uri == mod.uri
    \\  moduleName = c.enclosingDeclaration.name
    \\  name = c.name
    \\  isModule = c.reflectee == c.enclosingDeclaration.moduleClass.reflectee
    \\  doc = if (isModule) c.enclosingDeclaration.docComment ?? c.docComment else c.docComment
    \\  properties = props(c).map((p) -> propDesc(p))
    \\}
    \\
    \\schema = new Dynamic {
    \\  classes = reach(List(mod.moduleClass) + mod.classes.values.toList(), Map()).values.map((c) -> classDesc(c))
    \\}
;

pub fn generate(
    gpa: Allocator,
    io: Io,
    environ: std.process.Environ,
    module_path: []const u8,
    options: GenerateOptions,
    diag: *std.ArrayList(u8),
) !File {
    const absolute = Io.Dir.cwd().realPathFileAlloc(io, module_path, gpa) catch |err| {
        try diag.appendSlice(gpa, "cannot resolve module path");
        return err;
    };
    defer gpa.free(absolute);
    const target_uri = try evaluator.fileUri(gpa, io, absolute);
    defer gpa.free(target_uri);
    const program = try reflectProgram(gpa, target_uri);
    defer gpa.free(program);
    const synthetic = try syntheticUri(gpa, target_uri);
    defer gpa.free(synthetic);

    var ev = try evaluator.Evaluator.open(gpa, io, environ, options.evaluator);
    defer ev.deinit();
    var decoded = ev.evaluateExpression(.{ .uri = synthetic, .text = program }, "schema") catch |err| {
        try diag.appendSlice(gpa, ev.diagnostic());
        return err;
    };
    defer decoded.deinit();

    const module_name = try pascal(gpa, std.fs.path.stem(absolute));
    defer gpa.free(module_name);
    const contents = try render(gpa, decoded.value, module_name, options.import_name);
    errdefer gpa.free(contents);
    const filename = try std.fmt.allocPrint(gpa, "{s}.zig", .{std.fs.path.basename(absolute)});
    return .{ .filename = filename, .contents = contents, .gpa = gpa };
}

fn reflectProgram(gpa: Allocator, target_uri: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest: []const u8 = reflect_template;
    while (std.mem.indexOf(u8, rest, "%TARGET%")) |index| {
        try out.appendSlice(gpa, rest[0..index]);
        try appendEscaped(gpa, &out, target_uri);
        rest = rest[index + "%TARGET%".len ..];
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

fn appendEscaped(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    for (text) |c| {
        if (c == '\\' or c == '"') try out.append(gpa, '\\');
        try out.append(gpa, c);
    }
}

fn syntheticUri(gpa: Allocator, target: []const u8) ![]u8 {
    const slash = std.mem.lastIndexOfScalar(u8, target, '/') orelse return gpa.dupe(u8, "repl:text");
    return std.fmt.allocPrint(gpa, "{s}__pkl_gen__.pkl", .{target[0 .. slash + 1]});
}

/// One struct of the generated file.
const Class = struct {
    /// Module URI and class name, which types refer to it by.
    ref: []const u8,
    name: []const u8,
    object: value.Object,
};

const Classes = struct {
    items: []Class,

    fn find(self: Classes, ref: []const u8) ?Class {
        for (self.items) |class| if (eql(class.ref, ref)) return class;
        return null;
    }

    fn hasName(self: Classes, name: []const u8) bool {
        for (self.items) |class| if (eql(class.name, name)) return true;
        return false;
    }
};

fn render(gpa: Allocator, schema: value.Value, module_name: []const u8, import_name: []const u8) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const classes = try nameClasses(arena.allocator(), listOrEmpty((try asObject(schema)).get("classes")), module_name);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "// Code generated by pkl-gen-zig. DO NOT EDIT.\n\nconst std = @import(\"std\");\nconst pkl = @import(\"");
    try out.appendSlice(gpa, import_name);
    try out.appendSlice(gpa, "\");\n");
    for (classes.items) |class| {
        try out.append(gpa, '\n');
        try writeClass(gpa, &out, class, classes);
    }
    return out.toOwnedSlice(gpa);
}

/// Classes of the module keep their name. The module itself, then classes of
/// other modules, get what is left. The module comes first in `items`.
fn nameClasses(arena: Allocator, items: []const value.Value, module_name: []const u8) !Classes {
    const classes = Classes{ .items = try arena.alloc(Class, items.len) };
    for (items, classes.items) |item, *class| {
        const object = try asObject(item);
        class.* = .{ .ref = try textOf(object, "ref"), .name = "", .object = object };
    }
    for (classes.items) |*class| {
        if (isTrue(class.object.get("isLocal")) and !isTrue(class.object.get("isModule"))) {
            class.name = try textOf(class.object, "name");
        }
    }
    for (classes.items) |*class| {
        if (class.name.len != 0) continue;
        const is_module = isTrue(class.object.get("isModule"));
        const home = try pascal(arena, try textOf(class.object, "moduleName"));
        var name: []const u8 = if (isTrue(class.object.get("isLocal")))
            module_name
        else if (is_module) home else try textOf(class.object, "name");
        if (classes.hasName(name)) {
            name = if (is_module)
                try std.fmt.allocPrint(arena, "{s}Module", .{name})
            else
                try std.fmt.allocPrint(arena, "{s}{s}", .{ home, name });
        }
        const base = name;
        var n: usize = 2;
        while (classes.hasName(name)) : (n += 1) name = try std.fmt.allocPrint(arena, "{s}{d}", .{ base, n });
        class.name = name;
    }
    return classes;
}

/// Whether a struct for `type_value` would hold a `target` inside itself, not
/// behind a slice. Such a field has to be a pointer.
fn holds(type_value: value.Value, target: []const u8, classes: Classes, depth: usize) !bool {
    const kind = try kindOf(type_value);
    if (eql(kind, "nullable")) return holds(try required(try asObject(type_value), "of"), target, classes, depth);
    if (!eql(kind, "declared")) return false;
    const info = try inspectDeclared(type_value);
    if (info.kind == .pair) {
        return try holds(info.args[0], target, classes, depth) or try holds(info.args[1], target, classes, depth);
    }
    const ref = info.class orelse return false;
    if (eql(ref, target)) return true;
    // A path without repeats visits each class at most once.
    if (depth == 0) return false;
    const class = classes.find(ref) orelse return false;
    for (listOrEmpty(class.object.get("properties"))) |prop| {
        if (try holds(try required(try asObject(prop), "type"), target, classes, depth - 1)) return true;
    }
    return false;
}

fn textOf(object: value.Object, name: []const u8) ![]const u8 {
    return (try required(object, name)).text() orelse error.InvalidSchema;
}

fn isTrue(decoded: ?value.Value) bool {
    const found = decoded orelse return false;
    return found == .boolean and found.boolean;
}

/// The string-literal unions of one class, in the order `writeType` meets them.
const Enums = struct {
    names: std.ArrayList([]u8) = .empty,
    cursor: usize = 0,

    fn deinit(self: *Enums, gpa: Allocator) void {
        for (self.names.items) |name| gpa.free(name);
        self.names.deinit(gpa);
    }

    fn contains(self: Enums, name: []const u8) bool {
        for (self.names.items) |used| if (eql(used, name)) return true;
        return false;
    }
};

fn writeClass(gpa: Allocator, out: *std.ArrayList(u8), self: Class, classes: Classes) !void {
    const class = self.object;
    if (optionalString(class.get("doc"))) |doc| try writeDoc(gpa, out, doc, "");
    try out.appendSlice(gpa, "pub const ");
    try writeIdent(gpa, out, self.name);
    try out.appendSlice(gpa, " = struct {\n");

    const scope = Scope{ .props = listOrEmpty(class.get("properties")), .classes = classes, .self = self };
    var enums: Enums = .{};
    defer enums.deinit(gpa);
    for (scope.props) |prop| {
        const object = try asObject(prop);
        const prop_name = (try required(object, "name")).text() orelse return error.InvalidSchema;
        try writeEnums(gpa, out, try required(object, "type"), prop_name, scope, &enums);
    }

    for (scope.props) |prop| {
        const object = try asObject(prop);
        const prop_name = (try required(object, "name")).text() orelse return error.InvalidSchema;
        if (optionalString(object.get("doc"))) |doc| try writeDoc(gpa, out, doc, "    ");
        try out.appendSlice(gpa, "    ");
        try writeIdent(gpa, out, prop_name);
        try out.appendSlice(gpa, ": ");
        try writeType(gpa, out, try required(object, "type"), &enums, scope);
        try out.appendSlice(gpa, ",\n");
    }

    try out.appendSlice(gpa, "\n    pub fn fromValue(gpa: std.mem.Allocator, decoded: pkl.Value) pkl.typed.Error!@This() {\n" ++
        "        return pkl.typed.decodeFields(@This(), gpa, decoded);\n    }\n\n" ++
        "    pub fn deinit(self: *@This(), gpa: std.mem.Allocator) void {\n" ++
        "        pkl.typed.freeFields(gpa, self);\n    }\n};\n");
}

const Scope = struct {
    props: []const value.Value,
    classes: Classes,
    self: Class,
    /// Set inside a slice, which already breaks a cycle.
    in_slice: bool = false,

    fn inSlice(scope: Scope) Scope {
        var inner = scope;
        inner.in_slice = true;
        return inner;
    }

    /// Names an enum must not take: it would shadow a type or repeat a member.
    fn taken(scope: Scope, name: []const u8) !bool {
        if (scope.classes.hasName(name)) return true;
        for (scope.props) |prop| if (eql(try textOf(try asObject(prop), "name"), name)) return true;
        return false;
    }
};

fn writeEnums(
    gpa: Allocator,
    out: *std.ArrayList(u8),
    type_value: value.Value,
    prop: []const u8,
    scope: Scope,
    enums: *Enums,
) !void {
    if (try stringLiteralUnion(gpa, type_value)) |members| {
        defer gpa.free(members);
        const base = try pascal(gpa, prop);
        defer gpa.free(base);
        var name = try gpa.dupe(u8, base);
        var owned = true;
        errdefer if (owned) gpa.free(name);
        var n: usize = 2;
        while (enums.contains(name) or try scope.taken(name)) : (n += 1) {
            const next = try std.fmt.allocPrint(gpa, "{s}{d}", .{ base, n });
            gpa.free(name);
            name = next;
        }
        try enums.names.append(gpa, name);
        owned = false;
        try out.appendSlice(gpa, "    pub const ");
        try writeIdent(gpa, out, name);
        try out.appendSlice(gpa, " = enum { ");
        for (members, 0..) |member, i| {
            if (i != 0) try out.appendSlice(gpa, ", ");
            try writeIdent(gpa, out, member);
        }
        try out.appendSlice(gpa, " };\n");
        return;
    }
    const kind = try kindOf(type_value);
    if (eql(kind, "nullable")) {
        return writeEnums(gpa, out, try required(try asObject(type_value), "of"), prop, scope, enums);
    }
    if (!eql(kind, "declared")) return;
    const info = try inspectDeclared(type_value);
    for (info.args[0..info.kind.arity()]) |arg| try writeEnums(gpa, out, arg, prop, scope, enums);
}

fn writeType(gpa: Allocator, out: *std.ArrayList(u8), type_value: value.Value, enums: *Enums, scope: Scope) !void {
    const kind = try kindOf(type_value);
    if (eql(kind, "nullable")) {
        const inner = try required(try asObject(type_value), "of");
        // `T??` is `T?` in Pkl, but nested optionals are distinct in Zig.
        if (!eql(try kindOf(inner), "nullable")) try out.append(gpa, '?');
        return writeType(gpa, out, inner, enums, scope);
    }
    if (try stringLiteralUnion(gpa, type_value)) |members| {
        gpa.free(members);
        try writeIdent(gpa, out, enums.names.items[enums.cursor]);
        enums.cursor += 1;
        return;
    }
    if (try isText(type_value)) return out.appendSlice(gpa, "[]u8");
    if (!eql(kind, "declared")) return out.appendSlice(gpa, "pkl.Value");

    const info = try inspectDeclared(type_value);
    switch (info.kind) {
        .scalar => {
            if (info.class) |ref| {
                const class = scope.classes.find(ref) orelse return error.InvalidSchema;
                if (!scope.in_slice and try holds(type_value, scope.self.ref, scope.classes, scope.classes.items.len)) try out.append(gpa, '*');
                return writeIdent(gpa, out, class.name);
            }
            try out.appendSlice(gpa, zigPrimitive(info.name) orelse "pkl.Value");
        },
        .list => {
            try out.appendSlice(gpa, "[]");
            try writeType(gpa, out, info.args[0], enums, scope.inSlice());
        },
        .map, .pair => {
            const inner = if (info.kind == .map) scope.inSlice() else scope;
            try out.appendSlice(gpa, if (info.kind == .map) "pkl.typed.Entries(" else "pkl.typed.PairOf(");
            try writeType(gpa, out, info.args[0], enums, inner);
            try out.appendSlice(gpa, ", ");
            try writeType(gpa, out, info.args[1], enums, inner);
            try out.append(gpa, ')');
        },
    }
}

const DeclaredKind = enum {
    scalar,
    list,
    map,
    pair,

    fn arity(self: DeclaredKind) usize {
        return switch (self) {
            .scalar => 0,
            .list => 1,
            .map, .pair => 2,
        };
    }
};
const Declared = struct {
    name: []const u8,
    args: []const value.Value,
    kind: DeclaredKind,
    /// `Class.ref` when this is not a class of the standard library.
    class: ?[]const u8 = null,
};

fn inspectDeclared(type_value: value.Value) !Declared {
    const object = try asObject(type_value);
    const name = (try required(object, "name")).text() orelse return error.InvalidSchema;
    const args = listOrEmpty(object.get("args"));
    if (optionalString(object.get("classRef"))) |ref| return .{ .name = name, .args = args, .kind = .scalar, .class = ref };
    if (eql(name, "List") or eql(name, "Listing") or eql(name, "Set") or eql(name, "Collection")) {
        if (args.len < 1) return error.InvalidSchema;
        return .{ .name = name, .args = args, .kind = .list };
    }
    if (eql(name, "Map") or eql(name, "Mapping")) {
        if (args.len < 2) return error.InvalidSchema;
        return .{ .name = name, .args = args, .kind = .map };
    }
    if (eql(name, "Pair")) {
        if (args.len < 2) return error.InvalidSchema;
        return .{ .name = name, .args = args, .kind = .pair };
    }
    return .{ .name = name, .args = args, .kind = .scalar };
}

/// Aliases such as `UInt8` and `Char` are resolved before this point.
fn zigPrimitive(name: []const u8) ?[]const u8 {
    if (eql(name, "String") or eql(name, "Bytes")) return "[]u8";
    if (eql(name, "Int")) return "i64";
    if (eql(name, "Float")) return "f64";
    if (eql(name, "Boolean")) return "bool";
    if (eql(name, "Duration")) return "pkl.Duration";
    if (eql(name, "DataSize")) return "pkl.DataSize";
    if (eql(name, "IntSeq")) return "pkl.IntSeq";
    return null;
}

/// Whether every value of the type is a string.
fn isText(type_value: value.Value) !bool {
    const kind = try kindOf(type_value);
    if (eql(kind, "stringLiteral")) return true;
    if (eql(kind, "declared")) {
        const info = try inspectDeclared(type_value);
        return info.class == null and eql(info.name, "String");
    }
    if (!eql(kind, "union")) return false;
    for (listOrEmpty((try asObject(type_value)).get("members"))) |member| {
        if (!try isText(member)) return false;
    }
    return true;
}

/// The members of a union of string literals, or null when `type_value` is
/// something else or has a member that cannot name an enum field.
fn stringLiteralUnion(gpa: Allocator, type_value: value.Value) !?[]const []const u8 {
    if (!eql(try kindOf(type_value), "union")) return null;
    const members = listOrEmpty((try asObject(type_value)).get("members"));
    var out: std.ArrayList([]const u8) = .empty;
    defer out.deinit(gpa);
    if (!try collectLiterals(gpa, members, &out) or out.items.len == 0) return null;
    return try out.toOwnedSlice(gpa);
}

fn collectLiterals(gpa: Allocator, members: []const value.Value, out: *std.ArrayList([]const u8)) !bool {
    next: for (members) |member| {
        const object = try asObject(member);
        const kind = try kindOf(member);
        if (eql(kind, "union")) {
            if (!try collectLiterals(gpa, listOrEmpty(object.get("members")), out)) return false;
            continue;
        }
        if (!eql(kind, "stringLiteral")) return false;
        const text = (try required(object, "value")).text() orelse return error.InvalidSchema;
        if (text.len == 0) return false;
        for (text) |c| if (std.ascii.isControl(c)) return false;
        for (out.items) |seen| if (eql(seen, text)) continue :next;
        try out.append(gpa, text);
    }
    return true;
}

fn writeDoc(gpa: Allocator, out: *std.ArrayList(u8), doc: []const u8, indent: []const u8) !void {
    var lines = std.mem.splitScalar(u8, doc, '\n');
    while (lines.next()) |line| {
        try out.appendSlice(gpa, indent);
        try out.appendSlice(gpa, "/// ");
        try out.appendSlice(gpa, line);
        try out.append(gpa, '\n');
    }
}

fn writeIdent(gpa: Allocator, out: *std.ArrayList(u8), name: []const u8) !void {
    if (isIdent(name)) {
        try out.appendSlice(gpa, name);
        return;
    }
    try out.appendSlice(gpa, "@\"");
    for (name) |c| {
        if (c == '\\' or c == '"') try out.append(gpa, '\\');
        try out.append(gpa, c);
    }
    try out.append(gpa, '"');
}

fn isIdent(name: []const u8) bool {
    if (name.len == 0 or eql(name, "_") or isKeyword(name)) return false;
    switch (name[0]) {
        'A'...'Z', 'a'...'z', '_' => {},
        else => return false,
    }
    for (name[1..]) |c| switch (c) {
        'A'...'Z', 'a'...'z', '0'...'9', '_' => {},
        else => return false,
    };
    return true;
}

fn isKeyword(name: []const u8) bool {
    const keywords = [_][]const u8{
        "addrspace",      "align",       "allowzero", "and",       "anyframe",
        "anytype",        "asm",         "async",     "await",     "break",
        "callconv",       "catch",       "comptime",  "const",     "continue",
        "defer",          "else",        "enum",      "errdefer",  "error",
        "export",         "extern",      "fn",        "for",       "if",
        "inline",         "noalias",     "noinline",  "nosuspend", "opaque",
        "or",             "orelse",      "packed",    "pub",       "resume",
        "return",         "linksection", "struct",    "suspend",   "switch",
        "test",           "threadlocal", "try",       "union",     "unreachable",
        "usingnamespace", "var",         "volatile",  "while",     "true",
        "false",          "null",        "undefined",
    };
    for (keywords) |keyword| if (std.mem.eql(u8, keyword, name)) return true;
    return false;
}

fn pascal(gpa: Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var upper = true;
    for (text) |c| {
        if (!std.ascii.isAlphanumeric(c)) {
            upper = true;
            continue;
        }
        try out.append(gpa, if (upper) std.ascii.toUpper(c) else c);
        upper = false;
    }
    if (out.items.len == 0) try out.appendSlice(gpa, "Module");
    if (isKeyword(out.items)) try out.append(gpa, '_');
    return out.toOwnedSlice(gpa);
}

fn asObject(decoded: value.Value) !value.Object {
    return switch (decoded) {
        .object => |object| object,
        else => error.InvalidSchema,
    };
}

fn required(object: value.Object, name: []const u8) !value.Value {
    return object.get(name) orelse error.InvalidSchema;
}

fn kindOf(decoded: value.Value) ![]const u8 {
    return (try required(try asObject(decoded), "kind")).text() orelse error.InvalidSchema;
}

fn listOrEmpty(decoded: ?value.Value) []const value.Value {
    const value_ = decoded orelse return &.{};
    return switch (value_) {
        .list => |items| items,
        else => &.{},
    };
}

fn optionalString(decoded: ?value.Value) ?[]const u8 {
    const text = (decoded orelse return null).text() orelse return null;
    if (text.len == 0) return null;
    return text;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
