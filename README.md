<h1 align="center">pkl-zig</h1>

<p align="center">
<b>Pkl configuration for Zig. Evaluate modules and decode them into Zig types.</b>
</p>

<p align="center">
  <a href="https://ziglang.org/download/"><img alt="Zig 0.16.0" src="https://img.shields.io/badge/zig-0.16.0-f7a41d.svg" /></a>
  <a href="https://pkl-lang.org"><img alt="Pkl 0.31" src="https://img.shields.io/badge/pkl-0.31-6b9543.svg" /></a>
</p>

<p align="center">
<a href="#install">Install</a> ·
<a href="#quick-start">Quick start</a> ·
<a href="#features">Features</a> ·
<a href="#docs">Docs</a> ·
<a href="#benchmarks">Benchmarks</a> ·
<a href="#build-from-source">Build from source</a>
</p>

[Pkl](https://pkl-lang.org) is Apple's language for configuration with types and validation. pkl-zig runs the `pkl` program in the background and talks to it over the same message protocol as the official Go and Swift bindings.

## Install

You need Zig 0.16.0, and the [`pkl` program](https://pkl-lang.org/main/current/pkl-cli/index.html#installation) on `PATH` or in `PKL_EXECUTABLE`.

```bash
zig fetch --save git+https://github.com/dbrrt/pkl-zig.git
```

```zig
const pkl_dep = b.dependency("pkl", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("pkl", pkl_dep.module("pkl"));
```

## Quick start

```pkl
host: String = "localhost"
port: Int(isBetween(1, 65535)) = 8080
timeout: Duration = 30.s
level: "debug"|"info"|"error" = "info"
tags: Listing<String> = new { "web"; "public" }
```

```zig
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

    std.debug.print("{s}:{d}\n", .{ config.host, config.port });
}
```

`zig build example` runs [this program](examples/quickstart.zig).

You can also have the structs written for you:

```bash
pkl-gen-zig -o src/generated config.pkl
```

## Features

- Evaluate a module, one expression, or its output as text, bytes, JSON or several files.
- Decode into structs, enums, optionals, slices, maps and pairs, or read values dynamically.
- Generate Zig structs from a Pkl schema, with imported and self-referencing classes.
- Serve modules and resources from Zig, in your program or as an external reader for any Pkl host.
- Use a `PklProject`: its dependencies, evaluator settings, proxy and rewrites.
- Get the full Pkl message, with the source excerpt, when a module is rejected.

## Docs

Read them at <https://dbrrt.github.io/pkl-zig/docs/>. The pages are in [`docs/`](docs/index.mdx), built with [OpenMint](https://github.com/dbrrt/openmint), and the home page is [`site/index.html`](site/index.html). A push to `main` publishes both. To preview the docs:

```bash
omint dev docs
```

## Benchmarks

Time to open an evaluator, repeat a small request, and load a list of 10,000 objects. Milliseconds are medians of five rounds with Pkl 0.31.1, on an Intel Core Ultra 7 165H running Linux with other programs open. Lower is better.

| Binding | Start | Round trip | 10,000 objects | of which binding CPU |
| --- | ---: | ---: | ---: | ---: |
| **pkl-zig** | **7.2 ms** | **34 µs** | **71 ms** | **10 ms** |
| pkl-typescript 0.0.17 | 7.5 ms | 55 µs | 73 ms | 18 ms |
| pkl-go 0.15.0 | 8.7 ms | 46 µs | 91 ms | 46 ms |
| rpkl 0.8.0 (Rust) | 6.2 ms | 37 µs | 124 ms | 63 ms |
| pkl-swift 0.9.0 | 15.9 ms | 121 µs | 161 ms | 101 ms |
| pkl-python 0.1.19 | 11.4 ms | 45 µs | 131 ms | 133 ms |

Most of the time in the third column is the `pkl` program itself, which every binding waits for. The last column is the part that depends on the binding. TypeScript and Python return untyped objects, and Python waits in a busy loop, which counts as CPU time. The [method](bench/README.md) has the details.

## Build from source

| Command | What it does |
| --- | --- |
| `zig build` | Build `zig-out/bin/pkl-gen-zig` |
| `zig build test` | Run the tests. Needs `pkl` |
| `zig build test -Dtest-filter="http"` | Run the tests whose name contains a text |
| `zig build example` | Run the quick start and build the external reader |
| `zig build bench` | Time this binding |
| `bench/run.sh` | Time every binding |
| `omint validate docs` | Check the docs |

After a change to the code generator, write its expected output again and review the difference:

```bash
zig build && zig-out/bin/pkl-gen-zig --import-name ../root.zig -o src/testdata src/testdata/schema.pkl
```
