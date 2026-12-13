use kumo_chrono_helper::Instant;
use std::hint::black_box;
use std::time::Duration;
use support::{request, Harness, RECIPIENTS, REQUEST_COUNTS, SUBSTITUTIONS, WARMUP_REQUESTS};

#[path = "../benches/support/mod.rs"]
pub mod support;

fn main() -> anyhow::Result<()> {
    let harness = Harness::new()?;
    println!(
        "substitutions,requests,recipients,ms_per_request,requests_per_second,messages_per_second"
    );
    for &substitutions in SUBSTITUTIONS {
        let mut input = request(substitutions)?;
        let stages = harness.session.prepare(&mut input)?;
        for &requests in REQUEST_COUNTS {
            for _ in 0..WARMUP_REQUESTS {
                stages.inject(stages.fresh_request())?;
            }
            let mut elapsed = Duration::ZERO;
            for _ in 0..requests {
                let input = stages.fresh_request();
                let start = Instant::now();
                black_box(stages.inject(input)?);
                elapsed += start.saturating_elapsed();
            }
            let seconds = elapsed.as_secs_f64();
            let rps = requests as f64 / seconds;
            println!(
                "{substitutions},{requests},{RECIPIENTS},{:.6},{rps:.6},{:.6}",
                seconds * 1000.0 / requests as f64,
                rps * RECIPIENTS as f64
            );
        }
    }
    Ok(())
}
