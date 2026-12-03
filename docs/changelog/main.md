# Unreleased Changes in The Mainline

## Breaking Changes

 * Take care to review your shaping automation rules when you upgrade.
   This release corrects some issues in a couple of areas that affect
   how often and which rules trigger.  Those changes are positive,
   but you should satisfy yourself that your rules now match as you
   expect.

## Other Changes and Enhancements

 * New
   [smtp_auth_mechanisms_without_tls](../reference/kumo/start_esmtp_listener/smtp_auth_mechanisms_without_tls.md)
   listener option to accept the listed SMTP `AUTH` mechanisms before TLS.

 * New HTTP injection stage-latency histograms:
   [httpinject_request_duration](../reference/metrics/kumod/httpinject_request_duration.md),
   [httpinject_read_body_duration](../reference/metrics/kumod/httpinject_read_body_duration.md),
   [httpinject_parse_duration](../reference/metrics/kumod/httpinject_parse_duration.md),
   [httpinject_dispatch_wait_duration](../reference/metrics/kumod/httpinject_dispatch_wait_duration.md),
   [httpinject_compile_duration](../reference/metrics/kumod/httpinject_compile_duration.md),
   [httpinject_render_duration](../reference/metrics/kumod/httpinject_render_duration.md),
   and
   [httpinject_mime_build_duration](../reference/metrics/kumod/httpinject_mime_build_duration.md)
   break down `/api/inject/v1` latency across body reading, JSON parsing,
   thread-pool dispatch wait, template compilation, per-recipient rendering,
   and MIME assembly.

 * RocksDB spools now offload `store()` and `remove()` writes from async
   Tokio worker threads to a dedicated OS writer thread per spool with
   zero-linger micro-batching and `remove()` coalescing, preserving
   cancel-safe deadlines, `force_sync` isolation, and load-shedding health
   checks. New [rocks_params](../reference/kumo/define_spool/rocks_params.md)
   tuning options
   [write_batch_max_bytes](../reference/kumo/define_spool/rocks_params.md#write_batch_max_bytes),
   [write_batch_max_ops](../reference/kumo/define_spool/rocks_params.md#write_batch_max_ops),
   and
   [write_queue_capacity](../reference/kumo/define_spool/rocks_params.md#write_queue_capacity)
   and new metrics
   [rocks_spool_write_batch_ops](../reference/metrics/kumod/rocks_spool_write_batch_ops.md)
   and
   [rocks_spool_write_queue_depth](../reference/metrics/kumod/rocks_spool_write_queue_depth.md)
   are available.

 * DKIM body and header hashing now uses OpenSSL's hardware-accelerated
   SHA-256/SHA-1 digest implementation (already linked for RSA signing)
   and stack-buffered relaxed body canonicalization, significantly reducing
   DKIM signing CPU overhead—especially on ARM64 where the pure-Rust `sha2`
   crate previously fell back to software SHA-256.

 * Improved `MimePart::new_text` / `new_html` performance in `mailparsing` by
   replacing the byte-by-byte quoted-printable encoder with a single-pass
   SWAR-accelerated encoder that tracks modification, ASCII status, and base64
   size thresholds in one pass without redundant UTF-8 re-validation.

## Fixes

 * The community shaping rules for Gmail were attached to a `gmail` provider
   that has no `match` rules, so they never applied. They are now attached to
   the `google` provider defined in `policy-extras/shaping.toml`. This will
   cause rules in the community shaping file to fire that did not fire
   previously.

 * `queue.lua`: queue options such as `max_age` placed in a
   `[tenant.'name'.campaigns.'campaign']` block were accepted but never
   applied. Only `overall_max_message_rate` was read from that position.
   They now apply to that tenant and campaign for every destination domain,
   taking precedence over the tenant's settings and below any
   `[queue.'domain'.'tenant']` block. #582

 * tsa-daemon: automation rules with a `Threshold` trigger counted matches over
   the rule's `duration` instead of the period given in the threshold. A rule
   with `{ Threshold = "3/1m" }` and `duration = "1h"` triggered after 3 matches
   spread across an hour. The threshold period is now the counting window, and
   `duration` controls only how long the action applies once triggered. Rules
   whose threshold period is shorter than their `duration` will now trigger less
   often than in affected releases, and rules whose period is longer will
   trigger more often. This behavior was a regression introduced in
   `2025.05.06-b29689af`.
