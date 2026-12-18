// Package videoperf implements Quark's ARM64 video performance harness,
// synthetic sparse >=2 GiB container builders, latency/resource collectors,
// regression gate evaluator, and Markdown summary renderer (#3414).
//
// Fast unit tests for the builders, metrics, and gate run under normal
// `go test ./...`. The full server benchmark suite is behind the `perfvideo`
// build tag and runs via `make test/perf/video`.
package videoperf
