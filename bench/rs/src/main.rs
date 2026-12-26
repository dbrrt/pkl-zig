use rpkl::api::Evaluator;
use rpkl::pkl::{Deserializer, IntoPklMap};
use serde::Deserialize;
use std::time::Instant;

#[derive(Deserialize)]
#[allow(dead_code)]
struct Small {
    name: String,
    replicas: i64,
    enabled: bool,
    ratio: f64,
    tags: Vec<String>,
}
#[derive(Deserialize)]
#[allow(dead_code)]
struct Item {
    id: i64,
    name: String,
    enabled: bool,
    ratio: f64,
    tags: Vec<String>,
}
#[derive(Deserialize)]
struct Large {
    items: Vec<Item>,
}

// What `rpkl::from_config` does, on an evaluator that stays open.
fn load<T: for<'de> Deserialize<'de>>(ev: &mut Evaluator, path: &str) -> T {
    let map = ev.evaluate_module(path).unwrap().into_pkl_map();
    T::deserialize(&mut Deserializer::from_pkl_map(&map)).unwrap()
}

fn small(ev: &mut Evaluator) {
    let out: Small = load(ev, "bench/data/small.pkl");
    assert!(out.replicas == 3 && out.tags.len() == 3);
}

fn large(ev: &mut Evaluator) {
    let out: Large = load(ev, "bench/data/large.pkl");
    let sum: i64 = out.items.iter().map(|i| i.id + (i.name.len() + i.tags[1].len()) as i64 + i.enabled as i64).sum();
    assert_eq!(sum, 50138894);
}

// CPU time of this process, without its pkl child.
fn cpu_ms() -> f64 {
    let mut u: libc::rusage = unsafe { std::mem::zeroed() };
    assert_eq!(unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut u) }, 0);
    (u.ru_utime.tv_sec + u.ru_stime.tv_sec) as f64 * 1e3 + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) as f64 / 1e3
}

fn bench(workload: &str, warmup: usize, n: usize, mut f: impl FnMut()) {
    for _ in 0..warmup {
        f();
    }
    let cpu = cpu_ms();
    let mut samples: Vec<f64> = (0..n)
        .map(|_| {
            let start = Instant::now();
            f();
            start.elapsed().as_secs_f64() * 1e3
        })
        .collect();
    let cpu = (cpu_ms() - cpu) / n as f64;
    samples.sort_by(f64::total_cmp);
    println!("rpkl,{workload},{:.3}", samples[n / 2]);
    if workload == "large" {
        println!("rpkl,large-cpu,{cpu:.3}");
    }
}

fn main() {
    bench("start", 0, 15, || {
        let mut ev = Evaluator::new().unwrap();
        small(&mut ev);
    });
    let mut ev = Evaluator::new().unwrap();
    bench("roundtrip", 500, 1000, || small(&mut ev));
    let mut ev = Evaluator::new().unwrap();
    bench("large", 5, 20, || large(&mut ev));
}
