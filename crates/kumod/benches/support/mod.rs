use anyhow::Context;
use serde_json::{json, Map, Value};
use std::fs;
use tempfile::TempDir;

pub use kumod::injection_bench::{Request, Session, ThreadCounts};

pub const HTML_BYTES: usize = 250 * 1024;
pub const RECIPIENTS: usize = 100;
pub const SUBSTITUTIONS: &[usize] = &[50, 100, 200, 300, 400, 500];
pub const VALUE_BYTES: usize = 500;
pub const REQUEST_COUNTS: &[usize] = &[100, 1_000];
pub const WARMUP_REQUESTS: usize = 100;
pub const THREADS: ThreadCounts = ThreadCounts {
    runtime: 1,
    httpinject: 0,
    signing: 0,
};

pub struct Harness {
    pub session: Session,
    _assets: TempDir,
}

impl Harness {
    pub fn new() -> anyhow::Result<Self> {
        Self::with_threads(THREADS)
    }

    pub fn with_threads(threads: ThreadCounts) -> anyhow::Result<Self> {
        let assets = tempfile::Builder::new()
            .prefix("kumo-injection-bench-")
            .tempdir()?;
        for (name, content) in [
            ("policy.lua", include_str!("../assets/policy.lua")),
            (
                "message_processor.lua",
                include_str!("../assets/message_processor.lua"),
            ),
            ("dkim.lua", include_str!("../assets/dkim.lua")),
        ] {
            fs::write(assets.path().join(name), content)?;
        }
        fs::create_dir(assets.path().join("keys"))?;
        fs::write(
            assets.path().join("keys/bench_bench.example.key"),
            include_bytes!("../../../dkim/test/keys/2022.private"),
        )?;
        let session = Session::new(assets.path(), threads)?;
        Ok(Self {
            session,
            _assets: assets,
        })
    }
}

fn alnum(bytes: usize, offset: usize) -> String {
    const ALPHABET: &[u8] = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    (0..bytes)
        .map(|i| ALPHABET[(i + offset) % ALPHABET.len()] as char)
        .collect()
}

pub(crate) fn payload(substitutions: usize) -> anyhow::Result<Value> {
    let mut html = String::new();
    let mut values = Map::new();
    for i in 1..=substitutions {
        let name = format!("dummy_var_{i}");
        html.push_str(&format!("<p>{{{{{name}}}}}</p>"));
        anyhow::ensure!(html.len() <= HTML_BYTES, "template exceeds HTML_BYTES");
        values.insert(name, alnum(VALUE_BYTES, i).into());
    }
    let padding = HTML_BYTES
        .checked_sub(html.len())
        .context("template exceeds HTML_BYTES")?;
    html.push_str(&alnum(padding, 0));
    let recipients: Vec<_> = (0..RECIPIENTS)
        .map(|i| {
            json!({
                "email": format!("user{i}@recipient.example"),
                "name": format!("Recipient {i}"),
                "substitutions": values,
                "metadata": {"encrypt": "x".repeat(1800), "mi": "benchmark", "me": "campaign"},
            })
        })
        .collect();
    Ok(json!({
        "envelope_sender": "bounce@bench.example",
        "recipients": recipients,
        "content": {
            "from": {"name": "Benchmark", "email": "sender@bench.example"},
            "reply_to": {"email": "reply@bench.example"},
            "subject": "Benchmark message generation",
            "html_body": html,
            "text_body": "Benchmark message generation.\r\n",
            "headers": {
                "To": "{{to_header}}",
                "x-affinity-id": "00000000-0000-4000-8000-000000000000",
                "x-execution-mode": "batch",
                "Message-ID": "<bench@bench.example>",
                "Date": "Fri, 01 Jan 2021 00:00:01 +0000",
            },
        },
        "template_dialect": "Handlebars",
        "deferred_generation": false,
        "deferred_spool": false,
        "trace_headers": {"received_header": false, "supplemental_header": false},
    }))
}

pub fn request(substitutions: usize) -> anyhow::Result<Request> {
    Request::from_value(payload(substitutions)?)
}
