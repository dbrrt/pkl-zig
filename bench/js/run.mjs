import pkl from "@pkl-community/pkl-typescript";

const SMALL = pkl.FileSource("bench/data/small.pkl");
const LARGE = pkl.FileSource("bench/data/large.pkl");
const open = () => pkl.newEvaluatorWithCommand(["pkl"], pkl.PreconfiguredOptions);

async function small(ev) {
  const out = await ev.evaluateModule(SMALL);
  if (Number(out.replicas) !== 3 || out.tags.length !== 3) throw new Error("wrong result");
}

async function large(ev) {
  const out = await ev.evaluateModule(LARGE);
  let sum = 0;
  for (const i of out.items) sum += Number(i.id) + i.name.length + i.tags[1].length + (i.enabled ? 1 : 0);
  if (sum !== 50138894) throw new Error(`wrong result ${sum}`);
}

async function bench(workload, warmup, n, f) {
  for (let i = 0; i < warmup; i++) await f();
  const samples = [];
  const cpu = process.cpuUsage();
  for (let i = 0; i < n; i++) {
    const start = performance.now();
    await f();
    samples.push(performance.now() - start);
  }
  const used = process.cpuUsage(cpu);
  samples.sort((a, b) => a - b);
  console.log(`pkl-typescript,${workload},${samples[n >> 1].toFixed(3)}`);
  if (workload === "large") console.log(`pkl-typescript,large-cpu,${((used.user + used.system) / n / 1e3).toFixed(3)}`);
}

await bench("start", 0, 15, async () => {
  const ev = await open();
  await small(ev);
  ev.close();
});
let ev = await open();
await bench("roundtrip", 500, 1000, () => small(ev));
ev.close();
ev = await open();
await bench("large", 5, 20, () => large(ev));
process.exit(0);
