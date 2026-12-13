# Turbo Stream broadcasts and audience size

[Turbo audit](turbo-audit.md) · [Benchmark source](../benchmark/turbo/broadcast.rb) · [Stock samples](../benchmark/results/turbo-broadcast-stock.json) · [FastErb samples](../benchmark/results/turbo-broadcast-fast.json)

**Turbo renders a replacement once per broadcast call.** A single call to a stream with many subscribers already shares that rendering. An application loop calling `broadcast_replace_to` for each recipient repeats the render and the publication. Moving the loop to `broadcast_replace_later_to` also creates one job per call.

## Choose the audience before rendering

Suppose 128 operators across two tenants can see a ticket update. The example has two permission levels and two locales. All 16 members of each of the eight audiences see identical HTML.

- When the application already has a properly authorized stream per audience, broadcast one replacement per stream.
- When subscriptions must stay private, render the HTML once per equivalent audience and reuse the trusted Rails output with `html:` on the individual broadcasts.
- Keep per-recipient rendering when content depends on a specific recipient, including signed URLs, account-specific links, time zone, feature flags, and per-user actions. Do not share forms containing session-bound tokens.

The following example assumes the application has already verified that all current subscribers to the stream can see the same result. The view subscribes with the same stream components.

```ruby
I18n.with_locale(audience.locale) do
  Turbo::StreamsChannel.broadcast_replace_later_to(
    :tickets, audience.tenant, audience.role, audience.locale,
    target: ActionView::RecordIdentifier.dom_id(ticket),
    partial: "tickets/ticket",
    locals: { ticket: ticket, role: audience.role }
  )
end
```

A [signed stream name](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/channels/turbo/streams_channel.rb) protects the name against tampering. The application must authorize access before issuing it and handle revoked permissions on existing subscriptions. Recheck sensitive access in a custom channel or job where needed. Give background jobs serializable inputs and establish tenant context explicitly. The benchmark models authorized memberships and does not exercise authentication or revocation.

## Reproduce the experiment

Run from the repository root after installing the development dependencies. Both adapters run locally.

```sh
REPORT=/tmp/broadcast-stock.json bundle exec ruby benchmark/turbo/broadcast.rb
FAST_ERB=1 REPORT=/tmp/broadcast-fast.json bundle exec ruby benchmark/turbo/broadcast.rb
```

The script rotates five strategies, changes a revision on each iteration, and verifies the exact encoded payload for each modeled recipient. It checks roles, tenants, locales, escaping, render counts, and job counts. The default is `PER_GROUP=16`, three warmups and `SAMPLES=30`. Negative sample numbers in JSON identify warmups.

### Reference run

CRuby 3.2.2 on macOS arm64, Rails 8.1.2, turbo-rails 2.0.23. Timings cover one update across all eight audiences. Counts and bytes refer to the first measured update. Revision length can change payload size.

| Strategy | Renders | Jobs | Publications | Adapter bytes | Rails p50 / p95 (ms) | FastErb p50 / p95 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Per recipient | 128 | 0 | 128 | 30,272 | 8.15 / 8.95 | 8.34 / 9.00 |
| Reuse HTML on private streams | 8 | 0 | 128 | 30,272 | 2.11 / 2.66 | 2.22 / 2.75 |
| Per audience | 8 | 0 | 8 | 1,892 | 0.55 / 0.88 | 0.52 / 0.73 |
| Job per recipient | 128 | 128 | 128 | 30,272 | 28.63 / 30.35 | 29.36 / 31.78 |
| Job per audience | 8 | 8 | 8 | 1,892 | 1.80 / 2.46 | 1.79 / 2.34 |

The largest improvement came from changing the application's publication strategy. It also works with stock Rails. The [Active Job test adapter](https://github.com/rails/rails/blob/v8.1.2/activejob/lib/active_job/queue_adapters/test_adapter.rb) serializes and executes jobs immediately. Timings include job execution and exclude external queue latency, worker contention, and retries.

The [Action Cable test adapter](https://github.com/rails/rails/blob/v8.1.2/actioncable/lib/action_cable/subscription_adapter/test.rb) captures the [JSON-encoded publications](https://github.com/rails/rails/blob/v8.1.2/actioncable/lib/action_cable/server/broadcasting.rb). Expanding them to recipients gives **30,272 modeled bytes in every strategy** for the first update. Actual [subscriber delivery](https://github.com/rails/rails/blob/v8.1.2/actioncable/lib/action_cable/channel/streams.rb) still requires work per connection. This test opens no sockets and excludes WebSocket envelopes, compression, broker traffic, and browser work.

## Refresh and asynchronous work

The [broadcast implementation](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/channels/turbo/streams/broadcasts.rb) dispatches action rendering through [ActionBroadcastJob](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/jobs/turbo/streams/action_broadcast_job.rb). A deferred refresh instead sends a prebuilt action through [BroadcastStreamJob](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/jobs/turbo/streams/broadcast_stream_job.rb).

A separate check issued ten deferred refreshes for the same stream and request ID. One job published a single 91-byte encoded refresh. The [thread-local debouncer](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/models/turbo/thread_debouncer.rb) uses a [0.5-second default delay](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/models/turbo/debouncer.rb). Separate request IDs, threads, or processes can schedule separate jobs. The delay is excluded from the table.

A small refresh can trigger a [replacement page visit](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/assets/javascripts/turbo.js#L4257-L4274) for each eligible open page. Measure the resulting HTTP requests, SQL, and page rendering before choosing refresh over a targeted update.

## Source comparison

The benchmark executes turbo-rails v2.0.23 (`435135b`). The [comparison to inspected upstream HEAD](https://github.com/hotwired/turbo-rails/compare/435135b26a4b62e49d2f55bb4b1fd419e3bfb228...29b0bc0b89ac48912744e39ebdde61712814bed7) showed only comment changes in the channel broadcast implementation. The three stream jobs and both debouncers were unchanged. Model-level helpers gained [refresh attribute forwarding](https://github.com/hotwired/turbo-rails/commit/6b3a869d955063b6abd2d173f869b6396595d214) and [deferred before/after insertion helpers](https://github.com/hotwired/turbo-rails/commit/22bf8179ce95d21df399d84d1157defa908fcb35). None of these changes consolidates separate per-recipient calls.
