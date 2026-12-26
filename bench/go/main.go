package main

import (
	"context"
	"fmt"
	"sort"
	"syscall"
	"time"

	"github.com/apple/pkl-go/pkl"
)

type Small struct {
	Name     string   `pkl:"name"`
	Replicas int      `pkl:"replicas"`
	Enabled  bool     `pkl:"enabled"`
	Ratio    float64  `pkl:"ratio"`
	Tags     []string `pkl:"tags"`
}
type Item struct {
	Id      int      `pkl:"id"`
	Name    string   `pkl:"name"`
	Enabled bool     `pkl:"enabled"`
	Ratio   float64  `pkl:"ratio"`
	Tags    []string `pkl:"tags"`
}
type Large struct {
	Items []Item `pkl:"items"`
}

var ctx = context.Background()

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func small(ev pkl.Evaluator) {
	var out Small
	check(ev.EvaluateModule(ctx, pkl.FileSource("bench/data/small.pkl"), &out))
	if out.Replicas != 3 || len(out.Tags) != 3 {
		panic("wrong result")
	}
}

func large(ev pkl.Evaluator) {
	var out Large
	check(ev.EvaluateModule(ctx, pkl.FileSource("bench/data/large.pkl"), &out))
	sum := 0
	for _, item := range out.Items {
		sum += item.Id + len(item.Name) + len(item.Tags[1])
		if item.Enabled {
			sum++
		}
	}
	if sum != 50138894 {
		panic(fmt.Sprint("wrong result ", sum))
	}
}

// CPU time of this process, without its pkl child.
func cpuMs() float64 {
	var u syscall.Rusage
	check(syscall.Getrusage(syscall.RUSAGE_SELF, &u))
	return float64(u.Utime.Nano()+u.Stime.Nano()) / 1e6
}

func bench(workload string, warmup, n int, f func()) {
	for i := 0; i < warmup; i++ {
		f()
	}
	samples := make([]float64, n)
	cpu := cpuMs()
	for i := range samples {
		start := time.Now()
		f()
		samples[i] = float64(time.Since(start).Nanoseconds()) / 1e6
	}
	cpu = (cpuMs() - cpu) / float64(n)
	sort.Float64s(samples)
	fmt.Printf("pkl-go,%s,%.3f\n", workload, samples[n/2])
	if workload == "large" {
		fmt.Printf("pkl-go,large-cpu,%.3f\n", cpu)
	}
}

func main() {
	bench("start", 0, 15, func() {
		ev, err := pkl.NewEvaluator(ctx, pkl.PreconfiguredOptions)
		check(err)
		small(ev)
		check(ev.Close())
	})
	ev, err := pkl.NewEvaluator(ctx, pkl.PreconfiguredOptions)
	check(err)
	bench("roundtrip", 500, 1000, func() { small(ev) })
	check(ev.Close())
	ev, err = pkl.NewEvaluator(ctx, pkl.PreconfiguredOptions)
	check(err)
	defer ev.Close()
	bench("large", 5, 20, func() { large(ev) })
}
