#![cfg(feature = "bench-support")]

use support::{request, Harness, ThreadCounts, RECIPIENTS};

#[path = "../benches/support/mod.rs"]
pub mod support;

#[test]
fn injection_uses_configured_runtime_and_worker_pools() {
    let harness = Harness::with_threads(ThreadCounts {
        runtime: 2,
        httpinject: 2,
        signing: 2,
    })
    .unwrap();
    let mut input = request(50).unwrap();
    let stages = harness.session.prepare(&mut input).unwrap();
    assert_eq!(stages.inject(stages.fresh_request()).unwrap(), RECIPIENTS);
    stages
        .lua_signing(stages.preprocessed_message().unwrap())
        .unwrap();
}
