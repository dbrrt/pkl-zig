import shutil
import statistics
import time
from pathlib import Path

import pkl
from pkl.evaluator_manager import EvaluatorManager

COMMAND = [shutil.which("pkl"), "server"]
SMALL = pkl.ModuleSource.from_path(Path("bench/data/small.pkl").absolute())
LARGE = pkl.ModuleSource.from_path(Path("bench/data/large.pkl").absolute())


def open_evaluator():
    # `new_evaluator_with_command` returns an evaluator that is already closed.
    return EvaluatorManager(COMMAND).new_evaluator(pkl.PreconfiguredOptions())


def small(ev):
    out = ev.evaluate_module(SMALL)
    assert out.replicas == 3 and len(out.tags) == 3


def large(ev):
    out = ev.evaluate_module(LARGE)
    total = sum(i.id + len(i.name) + len(i.tags[1]) + i.enabled for i in out.items)
    assert total == 50138894, total


def bench(workload, warmup, n, f):
    for _ in range(warmup):
        f()
    samples = []
    cpu = time.process_time()
    for _ in range(n):
        start = time.perf_counter()
        f()
        samples.append((time.perf_counter() - start) * 1e3)
    cpu = (time.process_time() - cpu) / n * 1e3
    print(f"pkl-python,{workload},{statistics.median(samples):.3f}", flush=True)
    if workload == "large":
        print(f"pkl-python,large-cpu,{cpu:.3f}", flush=True)


def start():
    ev = open_evaluator()
    small(ev)
    ev._manager.close()


bench("start", 0, 15, start)
ev = open_evaluator()
bench("roundtrip", 500, 1000, lambda: small(ev))
ev._manager.close()
ev = open_evaluator()
bench("large", 5, 20, lambda: large(ev))
ev._manager.close()
