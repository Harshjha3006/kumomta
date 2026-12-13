# Isolated injection CPU benchmarks

This is a Rust-only driver: no Python, generated JSON files, HTTP client,
load-generator arguments or modifications to the installed MTA. Lua remains
because the production workload includes a Lua policy.

Everything is now in the `kumod` package; there is no separate benchmark crate.
`benches/injection.rs` owns Criterion timing, `benches/support/mod.rs` owns
requests and setup fixtures, and `examples/injection_bench.rs` is the
fixed-volume runner. `src/http_server/inject_v1/bench.rs` remains a small
feature-gated adapter because Cargo bench/example targets cannot directly
access the library's private injection functions.
The DKIM crate retains small feature-gated hash/canonicalization accessors;
it does not contain a benchmark driver.

## How it works

1. Rust constructs a native injection request outside the measurement.
2. Criterion calls the real `kumod::inject_v1_impl`, through a small
   feature-gated adapter. It normalizes and compiles the request, generates
   messages for all 100 recipients, and invokes `http_message_generated`.
3. The hook executes snapshots of your message-processing and DKIM modules:
   subject/header parsing, tenant metadata, folded feedback headers, and signing.
   It then assigns `queue = "null"`. Kumo's existing null-queue branch returns
   before reception logging, spool saving and queue insertion.

`kumod` now has a library and a thin binary entrypoint; its normal daemon startup
logic is unchanged. The adapter is enabled only by `bench-support`. Production
injection, rendering, MIME and signing implementations are reused, not copied.
The harness never calls daemon startup, opens listeners or accesses production
keys. Temporary Lua files and the repository's **public test RSA-2048 key** are
created during setup and removed at exit.

The hook is the CPU-relevant part of your configuration, not your whole
`init.lua`: blackhole/XFER routing, recipient admission throttling, delivery and
queue configuration are deliberately excluded. Edit `benches/assets/policy.lua` or the
module snapshots to change the work being measured.

One `Harness`/`Session` is shared by all stage functions because Kumo's Lua
registration and main runtime are process-global. Keep that shared setup when
adding a stage; do not create a new session inside each benchmark function.

## Inputs and tuning

Edit the constants at the top of `benches/support/mod.rs`:

| Constant | Default |
|---|---|
| `HTML_BYTES` | 250 KiB (256,000 template bytes) |
| `RECIPIENTS` | 100 |
| `SUBSTITUTIONS` | 50, 100, 200, 300, 400, 500 |
| `VALUE_BYTES` | 500 ASCII alphanumeric bytes per value |
| `THREADS.runtime` | 1, current-thread runtime |
| `THREADS.httpinject` | 0, direct execution |
| `THREADS.signing` | 0, inline signing |
| `REQUEST_COUNTS` | 100 and 1,000 for the fixed-volume binary |
| `WARMUP_REQUESTS` | 100 for the fixed-volume binary |

Each `dummy_var_N` appears once in `<p>{{dummy_var_N}}</p>`; padding makes the
HTML template exactly 250 KiB. Every recipient has a separate substitution map
with the same values, a distinct address, and the same synthetic feedback
metadata used in the earlier experiment. Handlebars is selected explicitly.
The rendered HTML grows from 280,209 bytes at 50 substitutions to 497,608 bytes
at 500.

These are the **same workload dimensions**, but deterministic repeating
alphanumeric content replaces the old Python RNG. They are not byte-identical
to the earlier JSON fixtures: establish new baselines rather than treating old
and new timings as a matched comparison.

Positive thread counts use the real runtime/HTTPINJECT/signing pools. Requests
and recipients still run serially; pool counts are **not concurrent load**.
These constants do not read your installed `init.lua` or inherit its settings.

## Separate Criterion stages

Each stage has its own function in `benches/injection.rs`, and six workload cases.

| Filter prefix | Timed work |
|---|---|
| `inject_impl` | Whole injection request: 100 generated, processed and signed messages |
| `expand` | Context construction, templates, MIME/header building and serialization for one rotating recipient |
| `context_prepare` | Convert a premerged first-recipient context into Handlebars-native form |
| `render_prepared` | Render only the HTML template with an already prepared context |
| `mime_text_encode` | Construct/encode one rendered HTML MIME part |
| `lua_hook` | Actual HTTP hook: header processing and signing on a fresh generated message |
| `lua_headers` | Message processor only |
| `lua_signing` | Lua DKIM module only, with header processing performed during setup |
| `dkim_sign` | Raw signer on pre-parsed, header-processed MIME: canonicalization, hashing and RSA |
| `dkim_body_hash` | Production relaxed DKIM body canonicalization and SHA-256/base64 |
| `body_canonicalize` | Production relaxed body canonicalization into a byte buffer |
| `sha256` | Production SHA-256 backend on the uncanonicalized MIME body |

Stages overlap and are **not an additive waterfall**. Compilation caches and
signing keys are warmed during setup. `inject_impl` includes real cache-aware
compilation, not a cold compile; `render_prepared` intentionally excludes it.
Raw signing excludes Lua, key loading and thread dispatch.

Input cloning and fresh-message preparation are outside Criterion timing.
`BatchSize::PerIteration` bounds memory to one additional request, rather than
preallocating hundreds of 27 MB inputs. Setup remains visible to external
process-wide profilers.

## Build and run on a VM

The `kumod` package depends on other workspace crates. **Copying this directory
alone to a machine without the matching Kumo source tree will not work.**
Transfer the patched workspace once; later benchmark-only edits can be copied
into `crates/kumod/benches` and `crates/kumod/examples`.

The prepared bundle for this refactor is `target/kumo-rust-bench.tar.gz`.
Copy it to the VM, extract it into `~/kumo-rust-bench`, and skip straight to
the fresh prerequisites below. It already contains the patch and version
marker, but **not** a compiler, Rust toolchain or native SDK.

```bash
scp -i ~/.ssh/stage_mta target/kumo-rust-bench.tar.gz azureuser@HOST:/tmp/
# On the VM:
mkdir -p ~/kumo-rust-bench
tar xzf /tmp/kumo-rust-bench.tar.gz -C ~/kumo-rust-bench
cd ~/kumo-rust-bench
```

To transfer later staged edits, use this archive-and-patch alternative
(unlike the prepared bundle, this requires Git on the VM):

```bash
# On the development machine, from the workspace root:
git archive HEAD -o /tmp/kumo-source.tar
git diff --cached --binary > /tmp/kumo-bench.patch
git rev-parse HEAD > /tmp/kumo-bench-base.txt
scp -i ~/.ssh/stage_mta /tmp/kumo-source.tar /tmp/kumo-bench.patch \
  /tmp/kumo-bench-base.txt azureuser@HOST:/tmp/
```

On the VM, use a **new benchmark directory**, not `/opt/kumomta`:

```bash
mkdir -p ~/kumo-rust-bench
cd ~/kumo-rust-bench
tar xf /tmp/kumo-source.tar
git apply /tmp/kumo-bench.patch
cp /tmp/kumo-bench-base.txt .tag
```

### Fresh prerequisites

The previous benchmark deployment has been removed from both VMs: source,
results, Rust toolchains, private SDKs, build caches, upload archives and the
benchmark-installed development packages (10 on ARM, 29 on AMD). The installed
MTA, production configuration and DKIM keys were not changed. Historical
results remain locally in `benchmarking/isolated-cpu-2026-12-12/report.md` and
`target/isolated-vm-results-20261212`.

This Rust-only harness still builds the real `kumod` dependency tree. It needs
Rust, C/C++ compilers, Make, CMake, libclang, SQLite/zlib development files and
OpenSSL. Prefer building on a separate matching Linux builder if you do not
want development tools or compilation load on an MTA.

On Rocky Linux, **inspect an installation plan first**, without installing:

```bash
sudo dnf --assumeno install gcc gcc-c++ make cmake clang-devel \
  sqlite-devel zlib-devel pkgconf-pkg-config \
  perl-FindBin perl-IPC-Cmd perl-File-Compare
```

Review every proposed transaction. Install only approved additions or
development packages pinned to the already installed runtime versions.
Do not accept runtime-library upgrades to satisfy development dependencies,
and do not run the repository's broad `get-deps.sh` on a production MTA.
If matching development RPMs are unavailable, use a separate builder or
prepare a private SDK from verified RPMs under `tooling/sdk`; point the
compiler/header/library paths there. A private libclang SDK also needs
`LIBCLANG_PATH` and its library directory in the benchmark shell's
`LD_LIBRARY_PATH`. The old ARM SDK is gone and must not be reused.

Keep the same compiler, release flags and OpenSSL version/build settings on both
architectures. Use private shared OpenSSL 3.5.9 on both to avoid comparing
different crypto libraries or replacing the installed MTA's libraries.
Native macOS `kumod` still has the existing `initgroups` portability limitation;
build/run this workload on Linux.

From `~/kumo-rust-bench`, install the matching Rust toolchain privately.
These settings apply **only to this benchmark shell**; do not put them in
shell profiles, systemd units or the MTA configuration:

```bash
set -e
mkdir -p tooling/build
export CARGO_HOME="$PWD/tooling/cargo" RUSTUP_HOME="$PWD/tooling/rustup"
curl -fsSL https://sh.rustup.rs -o tooling/rustup-init.sh
sh tooling/rustup-init.sh -y --no-modify-path --profile minimal \
  --default-toolchain 1.100.1
export PATH="$CARGO_HOME/bin:$PATH"
export OPENSSL_DIR="$PWD/tooling/openssl" OPENSSL_STATIC=0

curl -fL https://github.com/openssl/openssl/releases/download/openssl-3.5.9/openssl-3.5.9.tar.gz \
  -o tooling/build/openssl-3.5.9.tar.gz
echo '603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a  tooling/build/openssl-3.5.9.tar.gz' \
  | sha256sum -c -
tar xzf tooling/build/openssl-3.5.9.tar.gz -C tooling/build
(
  cd tooling/build/openssl-3.5.9
  ./Configure shared no-tests -O3 --prefix="$OPENSSL_DIR" --libdir=lib
  make -j4 && make install_sw
)
export LD_LIBRARY_PATH="$OPENSSL_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LIBRARY_PATH="$OPENSSL_DIR/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
rustc --version
"$OPENSSL_DIR/bin/openssl" version
```

Stop on any failed download, checksum or build. No `sudo`, global library
installation or daemon restart is needed for the Rust/OpenSSL setup.
When opening a new shell, restore `CARGO_HOME`, `RUSTUP_HOME`, `PATH`,
`OPENSSL_DIR`, `OPENSSL_STATIC`, `LD_LIBRARY_PATH` and `LIBRARY_PATH` before
running Cargo. No old build cache is required. If you choose a custom
`CARGO_TARGET_DIR`, substitute its `criterion` and `release/deps` directories
for the default `target/...` paths below.

Now build and run from the transferred workspace:

```bash
cargo bench --locked -p kumod --features bench-support --bench injection --no-run
cargo bench --locked -p kumod --features bench-support --bench injection
```

Typical filtered runs:

```bash
cargo bench -p kumod --features bench-support --bench injection -- --list
cargo bench -p kumod --features bench-support --bench injection -- 'inject_impl/50$'
cargo bench -p kumod --features bench-support --bench injection -- 'dkim_sign/500$'
cargo bench -p kumod --features bench-support --bench injection -- 'lua_'

# Exactly the previous measured volumes, without Criterion's adaptive sampling:
cargo run --release -p kumod --features bench-support \
  --example injection_bench > fixed-volume.csv
```

The fixed-volume binary prints CSV for all twelve 100/1,000-request cases,
excluding warm-up and request cloning from accumulated time. It performs no
RPS pacing: the reported RPS is achieved **serial CPU-path throughput**, not a
70-150 RPS HTTP workload.

Criterion uses 10 flat samples, one-second warm-up and a three-second target
measurement window, configured at the bottom of `benches/injection.rs`.
Flat sampling is set in the `cases` helper.
Slow cases can exceed that window. It chooses its own iteration counts;
`REQUEST_COUNTS` applies only to the fixed-volume binary.

## Local Docker dry run

Native macOS cannot currently compile the full `kumod` library because of its
existing `initgroups` portability limitation. On your Apple Silicon Mac, use
the existing ARM64 Linux builder, which already contains Rust 1.100.1 and
OpenSSL 3.5.9. From the repository root:

```bash
docker run --rm -it --platform linux/arm64 \
  -v "$PWD:/workspace" -w /workspace \
  -e CARGO_TARGET_DIR=/workspace/target/isolated-release \
  -e CARGO_BUILD_JOBS=2 \
  kumomta-rpm-builder:rockylinux9-arm64 bash
```

Inside the container:

```bash
# Smoke-test all 72 stage/workload combinations, without timing samples.
cargo bench --locked -p kumod --features bench-support --bench injection -- --test

# Exercise the fixtures and positive worker-pool configuration.
cargo test --locked --release -p kumod --features bench-support \
  --test injection_bench --test injection_bench_threads

# Measure one case, or run the fixed-volume example.
cargo bench --locked -p kumod --features bench-support \
  --bench injection -- 'inject_impl/50$'
cargo run --locked --release -p kumod --features bench-support \
  --example injection_bench > local-fixed-volume.csv
```

Allow Docker roughly 8-12 GB RAM for compilation. `exit` removes the container,
not the image or mounted build cache. Criterion results remain on the Mac under
`target/isolated-release/criterion`; CSV stays at the repository root.
The image is a local prerequisite, not part of the source bundle. Use these runs
to validate the harness, not to estimate the Azure AMD/ARM performance ratio.
For that comparison, run natively on each actual VM.

## Analyze from high level to low level

Criterion writes confidence intervals, estimates and comparisons under
`target/criterion`. Time for `inject_impl` is **per request**, and its element
throughput is messages/sec; component times are **per component/message**.
Serial request/sec = `1 / seconds_per_request`. Keep ARM and AMD output
directories separately; do not merge their baselines.

Start with `inject_impl`, then `lua_hook` versus `expand`, then
`lua_headers`/`lua_signing`/`render_prepared`/`mime_text_encode`, and finally raw
signing, canonicalization and SHA-256.

For the tools discussed in `bench_guidelines.md`:

```bash
# Install once if absent; Linux perf must already be available.
cargo install flamegraph --locked

# Preserve the workspace's required tokio_unstable flag.
# This is a separate profiling build, not the release baseline.
export RUSTFLAGS='--cfg tokio_unstable -C force-frame-pointers=yes'
cargo flamegraph -p kumod --features bench-support --bench injection \
  -c 'record -e cpu-clock -F 99 --call-graph dwarf' \
  -o dkim-500.svg -- --bench 'dkim_sign/500$'
cargo flamegraph -p kumod --features bench-support --bench injection \
  -c 'record -e cpu-clock -F 99 --call-graph dwarf' \
  -o inject-500.svg -- --bench 'inject_impl/500$'
```

On Linux x86-64 with lld/mold, add `-C link-arg=-Wl,--no-rosegment` to these
profiling flags, as recommended by cargo-flamegraph. Do not overwrite required
workspace rustflags accidentally. Compare baseline timing with identical flags;
frame-pointer/native builds are distinct experiments.

For precise affinity and `perf`, first build, then select the executable:

```bash
cargo bench -p kumod --features bench-support --bench injection --no-run
find target/release/deps -maxdepth 1 -type f -name 'injection-*' -executable
# Set BENCH to the executable printed by this build, not a .d or older binary.
BENCH=/absolute/path/to/target/release/deps/injection-HASH
taskset -c 2 "$BENCH" --bench 'inject_impl/500$'
perf stat -e task-clock,context-switches,cpu-migrations,page-faults \
  taskset -c 2 "$BENCH" --bench 'inject_impl/500$'
perf record -e cpu-clock -F 99 --call-graph dwarf -o injection.perf.data \
  taskset -c 2 "$BENCH" --bench 'inject_impl/500$'
perf report -i injection.perf.data
```

Choose an allowed, otherwise quiet CPU; do not assume CPU 2 is dedicated.
Use `perf list` before requesting hardware events. Azure PMU access can differ
between ARM and AMD; unsupported cycles/instructions are not zero.
Flamegraph/perf include startup and Criterion setup, whereas Criterion timing
does not. Use a longer Criterion measurement window when setup samples dominate.

Inspect allocation stacks cautiously: Kumo uses jemalloc, so heaptrack may miss
Rust allocations. For assembly, inspect `Template::render_prepared`,
`Signer::sign` and OpenSSL RSA/SHA routines in the matching profiling binary.
Use llvm-mca only on identified hot instruction blocks; it does not model Lua,
cache misses, allocations or whole-request throughput.

The completed pre-refactor measurements remain in
[`benchmarking/isolated-cpu-2026-12-12/report.md`](../../../benchmarking/isolated-cpu-2026-12-12/report.md).
