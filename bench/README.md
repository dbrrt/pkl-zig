# Binding benchmark

Times the same Pkl work through the bindings of several languages.

| Binding | Version | Decodes into |
| --- | --- | --- |
| pkl-zig | this repository, `ReleaseFast` | structs |
| [pkl-go](https://github.com/apple/pkl-go), by Apple | 0.15.0 | structs |
| [pkl-swift](https://github.com/apple/pkl-swift), by Apple | 0.9.0, release build | `Decodable` structs |
| [rpkl](https://github.com/z-jxy/rpkl) | 0.8.0, release build | `serde` structs |
| [pkl-typescript](https://github.com/pkl-community/pkl-typescript) | 0.0.17 | untyped objects |
| [pkl-python](https://pypi.org/project/pkl-python/) | 0.1.19 | untyped objects |

The Java binding is left out. It contains the evaluator and starts no `pkl` program, so it does not do the same work.

## Workloads

- **start**: open an evaluator, evaluate `data/small.pkl`, close it. Median of 15.
- **roundtrip**: evaluate `data/small.pkl` again on an open evaluator. `pkl` has it cached, so this is the cost of one request. Median of 1,000 after 500 warmup requests.
- **large**: evaluate and decode `data/large.pkl`, a list of 10,000 objects (1.4 MB encoded). Median of 20 after 5 warmup requests, on a new evaluator.
- **large-cpu**: the CPU time that the process of the binding used per `large` request, without the `pkl` process. This is the part a binding is responsible for.

Every program adds up what it decoded and stops if the sum is wrong.

## Read the numbers with care

- All of them run the same `pkl` program in the background. In `large`, most of the time is spent there.
- pkl-python waits for answers in a busy loop, so its CPU time includes the time `pkl` works.
- TypeScript and Python skip the step of filling a declared type.

## Run

Needs `pkl` on `PATH` and the toolchain of each language. A language that does not build is skipped.

```sh
bench/run.sh          # all, about a minute after the first build
bench/run.sh zig go   # some
```
