# kumo.set_httpinject_batch_concurrency

```lua
kumo.set_httpinject_batch_concurrency(N)
```

{{since('dev')}}

Sets the maximum number of injection entries processed concurrently within
each `POST /api/inject/batch/v1` request. *N* must be at least 1; the default
is `10`. Set it to `1` for serial processing.

```lua
kumo.on('pre_init', function()
  kumo.set_httpinject_batch_concurrency(10)
end)
```

The setting applies across all HTTP listeners. Each batch reads it once when
processing begins; changing it affects subsequent batches, not existing ones.
It does not resize the injection thread pool or limit all batches combined.
Each entry remains subject to
[`kumo.set_httpinject_concurrency_limit`](set_httpinject_concurrency_limit.md)
and the recipient rate limit.

Results remain in input order, but entries may complete and enqueue messages
out of order. After an entry returns HTTP 503, the batch stops submitting new
entries, waits for submitted entries to finish, and marks unsubmitted entries
as not attempted. Successful entries are not rolled back.
