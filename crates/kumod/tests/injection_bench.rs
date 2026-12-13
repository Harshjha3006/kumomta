#![cfg(feature = "bench-support")]

use support::{
    payload, request, Harness, Request, HTML_BYTES, RECIPIENTS, SUBSTITUTIONS, VALUE_BYTES,
};

#[path = "../benches/support/mod.rs"]
pub mod support;

#[test]
fn generated_templates_preserve_all_substitutions_and_exact_size() {
    for &count in SUBSTITUTIONS {
        let input = payload(count).unwrap();
        let html = input["content"]["html_body"].as_str().unwrap();
        assert_eq!(html.len(), HTML_BYTES);
        let values = input["recipients"][0]["substitutions"].as_object().unwrap();
        assert_eq!(values.len(), count);
        for (name, value) in values {
            assert_eq!(html.matches(&format!("{{{{{name}}}}}")).count(), 1);
            assert_eq!(value.as_str().unwrap().len(), VALUE_BYTES);
        }
        Request::from_value(input).unwrap();
    }
}

#[test]
fn oversized_templates_are_rejected() {
    assert!(payload(HTML_BYTES).is_err());
}

#[test]
fn real_injection_and_components_accept_every_workload() {
    let harness = Harness::new().unwrap();
    for &count in SUBSTITUTIONS {
        let mut input = request(count).unwrap();
        let stages = harness.session.prepare(&mut input).unwrap();
        assert_eq!(stages.inject(stages.fresh_request()).unwrap(), RECIPIENTS);
        assert!(stages.expand().unwrap().contains("Recipient 0"));
        stages.context_prepare().unwrap();
        assert!(!stages.render_prepared().unwrap().contains("{{dummy_var_"));
        stages.mime_text_encode().unwrap();
        stages.lua_hook(stages.fresh_message().unwrap()).unwrap();
        stages.lua_headers(stages.fresh_message().unwrap()).unwrap();
        stages
            .lua_signing(stages.preprocessed_message().unwrap())
            .unwrap();
        let signature = stages.dkim_sign().unwrap();
        let unfolded: String = signature.split_whitespace().collect();
        assert!(unfolded.contains(&format!("bh={}", stages.dkim_body_hash().unwrap())));
        assert!(!stages.body_canonicalize().is_empty());
        assert!(!stages.sha256().is_empty());
    }
}
