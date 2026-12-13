# Isolated injection benchmarks

The Python driver and ignored-test harness have been replaced by the
[Rust-only Criterion benchmarks in kumod](../../crates/kumod/benches/README.md).
That guide covers hardcoded inputs, stages, deployment and profiling.

The completed AMD/ARM experiment remains in
[`benchmarking/isolated-cpu-2026-12-12/report.md`](../../benchmarking/isolated-cpu-2026-12-12/report.md).
It describes the previous harness and its original fixtures; its results have
not been rerun or rewritten by this refactor.
