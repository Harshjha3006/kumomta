use criterion::{
    criterion_group, criterion_main, BatchSize, Bencher, BenchmarkId, Criterion, SamplingMode,
    Throughput,
};
use kumod::injection_bench::Stages;
use std::hint::black_box;
use std::time::Duration;
use support::{request, Harness, RECIPIENTS, SUBSTITUTIONS};

pub mod support;

fn cases(
    c: &mut Criterion,
    harness: &Harness,
    name: &str,
    elements: u64,
    mut bench: impl FnMut(&mut Bencher<'_>, &Stages<'_>),
) {
    let mut group = c.benchmark_group(name);
    group.sampling_mode(SamplingMode::Flat);
    group.throughput(Throughput::Elements(elements));
    for &substitutions in SUBSTITUTIONS {
        group.bench_with_input(
            BenchmarkId::from_parameter(substitutions),
            &substitutions,
            |b, &count| {
                let mut input = request(count).unwrap();
                let stages = harness.session.prepare(&mut input).unwrap();
                bench(b, &stages);
            },
        );
    }
    group.finish();
}

fn bench_injection(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "inject_impl", RECIPIENTS as u64, |b, stages| {
        b.iter_batched(
            || stages.fresh_request(),
            |input| black_box(stages.inject(input).unwrap()),
            BatchSize::PerIteration,
        )
    });
}

fn bench_expansion(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "expand", 1, |b, stages| {
        b.iter(|| black_box(stages.expand().unwrap()))
    });
}

fn bench_context(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "context_prepare", 1, |b, stages| {
        b.iter(|| black_box(stages.context_prepare().unwrap()))
    });
}

fn bench_rendering(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "render_prepared", 1, |b, stages| {
        b.iter(|| black_box(stages.render_prepared().unwrap()))
    });
}

fn bench_mime(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "mime_text_encode", 1, |b, stages| {
        b.iter(|| black_box(stages.mime_text_encode().unwrap()))
    });
}

fn bench_lua_hook(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "lua_hook", 1, |b, stages| {
        b.iter_batched(
            || stages.fresh_message().unwrap(),
            |message| black_box(stages.lua_hook(message).unwrap()),
            BatchSize::PerIteration,
        )
    });
}

fn bench_headers(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "lua_headers", 1, |b, stages| {
        b.iter_batched(
            || stages.fresh_message().unwrap(),
            |message| black_box(stages.lua_headers(message).unwrap()),
            BatchSize::PerIteration,
        )
    });
}

fn bench_lua_signing(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "lua_signing", 1, |b, stages| {
        b.iter_batched(
            || stages.preprocessed_message().unwrap(),
            |message| black_box(stages.lua_signing(message).unwrap()),
            BatchSize::PerIteration,
        )
    });
}

fn bench_dkim(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "dkim_sign", 1, |b, stages| {
        b.iter(|| black_box(stages.dkim_sign().unwrap()))
    });
}

fn bench_body_hash(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "dkim_body_hash", 1, |b, stages| {
        b.iter(|| black_box(stages.dkim_body_hash().unwrap()))
    });
}

fn bench_canonicalization(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "body_canonicalize", 1, |b, stages| {
        b.iter(|| black_box(stages.body_canonicalize()))
    });
}

fn bench_sha256(c: &mut Criterion, harness: &Harness) {
    cases(c, harness, "sha256", 1, |b, stages| {
        b.iter(|| black_box(stages.sha256()))
    });
}

fn benchmarks(c: &mut Criterion) {
    let harness = Harness::new().unwrap();
    bench_injection(c, &harness);
    bench_expansion(c, &harness);
    bench_context(c, &harness);
    bench_rendering(c, &harness);
    bench_mime(c, &harness);
    bench_lua_hook(c, &harness);
    bench_headers(c, &harness);
    bench_lua_signing(c, &harness);
    bench_dkim(c, &harness);
    bench_body_hash(c, &harness);
    bench_canonicalization(c, &harness);
    bench_sha256(c, &harness);
}

criterion_group! {
    name = benches;
    config = Criterion::default()
        .sample_size(10)
        .warm_up_time(Duration::from_secs(1))
        .measurement_time(Duration::from_secs(3));
    targets = benchmarks
}
criterion_main!(benches);
