# Where Turbo spends time

[README](../README.md) · [Broadcasts and audience size](turbo-broadcast.md) · [Reproduction](#reproduction)

A page with 1,000 orders receives a payment confirmation. The application knows the order ID and the one field that changed. Sending a 91-byte status update kept both the row and its siblings in the DOM. Sending the whole list with morphing kept those nodes too, but used 144,670 bytes and took 62.2 ms to apply in Chromium. The status update took 16.7 ms.

**Start by reducing the work represented by a response.** The application knows which regions changed, which events can be combined, and which users can share HTML. FastErb can accelerate the remaining Rails rendering. The JavaScript experiments below run only in the benchmark harness.

## What ran

| Component | Measured version | Upstream source also inspected |
| --- | --- | --- |
| Turbo | [8.0.23](https://github.com/hotwired/turbo/tree/13fc0db0d017d7313ed0cb4729ce9729c2686cef) bundled by turbo-rails | [5fef20d](https://github.com/hotwired/turbo/tree/5fef20d57f1e09dc41c5083f5604fe7bb6a5dea6) |
| turbo-rails | [2.0.23](https://github.com/hotwired/turbo-rails/tree/435135b26a4b62e49d2f55bb4b1fd419e3bfb228) | [29b0bc0](https://github.com/hotwired/turbo-rails/tree/29b0bc0b89ac48912744e39ebdde61712814bed7) |
| Application | CRuby 3.2.2, Rails 8.1.2, macOS arm64 | [Fixtures](../benchmark/turbo/fixtures.rb) and [ERB views](../benchmark/turbo/views/boards) |
| Browser | Headless Chromium 138.0.7204.23 | WebKit 18.5 for behavior checks only |

The installed JavaScript matched the turbo-rails tag byte for byte. SHA-256 was `4867205861f604ded25a2e3ebeb9f1de7313ee7e7d211678e66102d418e550b1`. The source comparison covers the rendering paths discussed here. Only the bundled release and the explicitly labeled experiments were timed.

## Measurements

Each case ran three warmups and 30 measured samples. Times are milliseconds. The table reports medians except for the last column. See the [server samples](../benchmark/results/turbo-server.json) and [browser samples](../benchmark/results/turbo-browser.json) for individual observations.

| Operation | Rails Rack | FastErb Rack | Body bytes | Gzip bytes¹ | Turbo DOM p50 | Turbo DOM p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Frame plus 3,000 unrelated rows | 26.102 | 2.176 | 591,937 | 45,536 | 18.6 | 21.4 |
| Requested frame only | 7.243 | 0.904 | 144,922 | 11,760 | 18.5 | 18.9 |
| Update list contents | 6.834 | 0.798 | 144,655 | 11,505 | 18.3 | 18.6 |
| Morph list contents | 6.832 | 0.849 | 144,670 | 11,524 | 62.2 | 65.3 |
| Replace one order | 0.433 | 0.308 | 232 | 181 | 16.8 | 17.4 |
| Update one status | 0.264 | 0.250 | 91 | 92 | 16.7 | 16.8 |
| Append 100 orders in 100 actions | 2.335 | 1.409 | 23,101 | 1,306 | 35.0 | 37.1 |
| Append 100 orders in one action | 0.904 | 0.344 | 14,983 | 1,246 | 17.3 | 17.6 |

¹ Gzip is a size estimate computed on each stock body outside the timer. Random CSRF tokens affect compressed length. A server may skip compression for small responses.

**The clocks are independent.** Rack covers an in-process request with preloaded data, ERB, and middleware. The browser receives Rails-generated fixtures through Playwright interception for frames and `Turbo.renderStreamMessage` for streams. A frame starts at the `src` assignment and includes mocked fetch overhead. A stream starts at dispatch of already available text. DOM time ends after the default frame content insertion or the last stream action. The experiment starts after an animation frame callback, so waiting for the next refresh explains much of the 16–17 ms floor. Never add these percentiles to estimate end-to-end latency.

The harness records action time, scheduling, clone counts, frame-load completion and the next animation callback separately. An animation callback cannot confirm the user has seen a paint. No SQL, application authorization cost, network delays, Stimulus controllers, production stylesheets, or physical display measurements are included. Sample sizes are suitable for investigating a bottleneck. Recheck tails under sustained load on target devices.

## Frames

### Scope both queries and templates

The [Rails frame concern](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/controllers/turbo/frames/frame_request.rb#L23-L36) selects a minimal layout and varies the ETag. The [layout](https://github.com/hotwired/turbo-rails/blob/435135b26a4b62e49d2f55bb4b1fd419e3bfb228/app/views/layouts/turbo_rails/frame.html.erb) still yields the view body. A sidebar in that body still renders. Both frame measurements used this layout. Omitting the sidebar saved 447,015 bytes and roughly 19 ms of median stock Rack time. Chromium usually reached the same refresh interval in both cases.

Use an explicit branch after authorization, and keep normal navigation functional. For example, a controller with an authorized order scope could use the following pattern.

```ruby
def index
  @orders = authorized_orders.includes(:customer).limit(50)
  return render(:board) if turbo_frame_request_id == "board"

  @sidebar = authorized_sidebar_entries
end
```

Both the full page and the dedicated template must return the matching `turbo-frame`. Keep required head content, pagination, empty states and validation errors. The client controls the header. Never derive permissions or a template path from its value. If different frame IDs change the representation at the same URL, vary HTTP caching and fragment keys accordingly, including tenant, permissions, format and locale. Check existing custom layouts against the [Frames handbook](https://turbo.hotwired.dev/handbook/frames).

### Track request count and completion separately

- The [frame controller](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/frames/frame_controller.js#L132-L152) reads the body, parses a document and constructs a page snapshot before extracting the frame. [Recursive lookup](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/frames/frame_controller.js#L450-L472) can load another frame. Prefer a direct match on frequently used endpoints.
- An offscreen `loading="lazy"` frame issued no request during the initial check and loaded after scrolling into view. Visible frames can still produce many requests. A [morphing page refresh](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/drive/morphing_page_renderer.js#L7-L20) can reload eligible remote frames. Count these additional requests during refresh storms.
- The [renderer](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/frames/frame_renderer.js#L27-L42) waits for three successive repaint opportunities around insertion, scrolling, autofocus and script execution. The scoped frame reached DOM insertion at 18.5 ms and `turbo:frame-load` at 50.2 ms. Removing waits can change focus, scripts and event ordering. In hidden documents [the scheduler](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/util.js) uses a timer instead.
- In 8.0.23 [every frame render clones the outgoing frame](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/frames/frame_controller.js#L301-L313). Suppressing that clone on the ordinary navigation measured here reduced the count from one to zero. Median insertion shifted from 18.5 to 18.0 ms and frame-load stayed at 50.2 ms.
- A [promoted navigation](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/frames/frame_controller.js#L363-L388) also clones a [page snapshot](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/drive/page_snapshot.js#L10-L45) and can read [responseHTML](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/http/fetch_response.js#L44-L53) twice. This is a local decode cost. It does not imply a second network transfer. The inspected upstream revision [reuses the text](https://github.com/hotwired/turbo/blob/5fef20d57f1e09dc41c5083f5604fe7bb6a5dea6/src/core/frames/frame_controller.js#L172-L185) and [guards the frame clone by proposed visit](https://github.com/hotwired/turbo/blob/5fef20d57f1e09dc41c5083f5604fe7bb6a5dea6/src/core/frames/frame_controller.js#L521-L535). Prefer that lifecycle-aware design over the simplified experimental guard. Overlapping visits and back/forward restoration still require separate testing.

## Streams

### Use the smallest update that represents the change

```erb
<%= turbo_stream.update dom_id(@order, :status) do %>
  <%= @order.status %>
<% end %>
```

Give the status element the same ID in the initial HTML. A status update keeps the order and status container alive. A row replacement disconnects the old row. A full update removes all children. Use the larger response if the operation also changes sorting, totals, permissions or other fields. Reconcile missing targets and stale messages after reconnects.

[Stream actions](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/streams/stream_actions.js#L29-L52) can ask Idiomorph to reconcile the subtree. Turbo runs [per-element callbacks](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/morphing.js#L65-L101) for lifecycle events and permanent nodes. The full-list morph spent 45.5 ms in the action versus 1.6 ms for replacing the contents. Both produced the expected row markup. Only the morph retained both the first and changed row objects. Test focus, unsaved form state and controller lifecycles before switching.

### Replay after reconnect

Consider a client that already has 1,000 rows and receives one response with 1,200 new orders, all unique and already sorted. The [server run](../benchmark/results/turbo-replay-server.json) and [Chromium run](../benchmark/results/turbo-replay.json) compare two encodings on stock Turbo. Each sample verified all 2,200 rows, their order and a digest of their serialized markup.

| Metric | 1,200 append actions | One append containing 1,200 rows |
| --- | ---: | ---: |
| Stock Rack p50 / p95 | 23.789 / 33.229 ms | 8.143 / 8.953 ms |
| FastErb Rack p50 / p95 | 14.116 / 19.308 ms | 1.062 / 1.295 ms |
| Body bytes / gzip bytes | 277,201 / 14,500 | 178,883 / 13,766 |
| Deep fragment clones | 2,400 | 2 |
| Sum of action durations, p50 | 314.1 ms | 2.9 ms |
| Dispatch to DOM completion, p50 / p95 | 333.2 / 349.0 ms | 19.6 / 20.0 ms |
| Dispatch to next animation callback after completion, p50 | 346.2 ms | 33.3 ms |

```erb
<%= turbo_stream.append "orders" do %>
  <%= render "boards/rows", rows: @extra %>
<% end %>
```

The [rows partial](../benchmark/turbo/views/boards/_rows.html.erb) renders the same row partial in a loop. The stream wrapper goes outside the loop. This works when the application already has the batch. Waiting for enough live events to fill a batch introduces delay. Use bounded batches or pagination for very large catch-ups, and monitor the cost of keeping a growing DOM.

**Do not merge actions globally.** Require one target, compatible ordering, unique incoming top-level IDs and no required intermediate effects. Two separate appends with the same ID leave the second element. One append containing both leaves two elements. The behavior suite reproduces this difference. Repeated prepends reverse order. Scripts, per-action listeners, custom actions, focus, permanent elements, live regions and other interleaved mutations can also distinguish the operations. See the [Streams handbook](https://turbo.hotwired.dev/handbook/streams).

### Why a single message can still be slow

1. [StreamMessage](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/streams/stream_message.js#L6-L29) parses the text, imports each stream element and activates scripts. Splitting 100 actions into 100 synchronous calls raised median dispatch from 0.8 to 5.4 ms. Both paths still performed 100 actions. Real sockets can spread arrivals over multiple refresh intervals.
2. [StreamMessageRenderer](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/streams/stream_message_renderer.js#L25-L40) searches each incoming template for each existing permanent ID. A page with 100 permanent elements and 100 actions can make 10,000 lookups even when none match.
3. Each [stream element](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/elements/stream_element.js#L43-L49) dispatches a cancellable event and waits for a repaint opportunity. Many callbacks can run in one animation frame. One hundred actions do not require 100 refresh intervals.
4. [Duplicate detection](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/elements/stream_element.js#L71-L92) collects direct children for append/prepend and siblings for before/after. It clones the template to inspect IDs, builds arrays and tests membership with `includes`. [Insertion](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/streams/stream_actions.js#L5-L26) clones again per target. For 1,200 sequential appends to 1,000 existing rows, the scans visit 1,919,400 existing children. One append visits 1,000, though comparing them against a long array can still be expensive.

### Two JavaScript experiments

[In-memory variants](../benchmark/turbo/candidate.cjs) only accept the pinned bundle hash. They never modify the gem or installed JavaScript. Each comparison uses its own rotating stock control.

- **Fewer clones and permanent lookups.** Reading inert template children directly, using a Set and indexing incoming permanent IDs cut fragment clones from 200 to 100 for 100 actions. With 100 unrelated permanent elements, synchronous dispatch fell from 2.6 to 0.9 ms. The plain 100-action DOM median regressed from 35.0 to 36.4 ms. Clone count alone is a poor performance target. This variant also contains the ordinary-frame clone experiment.
- **Direct duplicate scan.** The [isolated run](../benchmark/results/turbo-direct.json) retained both clones, the frame lifecycle and the original permanent lookup. It built a Set of incoming IDs, scanned each HTMLCollection by index and collected matches before removal. For 100 actions, action time fell from 17.6 to 10.1 ms and DOM p50 / p95 fell from 34.5 / 35.6 to 26.9 / 27.4 ms. On one batched append, DOM p50 moved only from 17.3 to 17.1 ms. For 100 separate messages, p95 fell from 35.6 to 28.2 ms. The scan still revisits the growing list for every action.

The [inspected upstream comparison](https://github.com/hotwired/turbo/compare/13fc0db0d017d7313ed0cb4729ce9729c2686cef...5fef20d57f1e09dc41c5083f5604fe7bb6a5dea6) left duplicate detection unchanged. Its stream renderer adjusted focus restoration. The direct scan merits upstream tests, especially for custom getters that mutate live collections. No application-wide JavaScript replacement ships with FastErb.

### Transport and refresh

The [stream observer](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/observers/stream_observer.js#L39-L70) awaits the entire HTTP response text. A controlled ReadableStream delivered a complete action, stayed open for 100 ms and then delivered another action. Both applied after close. A connected message source applied the first message independently. Splitting the same HTTP body into chunks cannot provide that behavior with this observer.

The [session](https://github.com/hotwired/turbo/blob/13fc0db0d017d7313ed0cb4729ce9729c2686cef/src/core/session.js#L108-L117) suppresses recent request IDs and debounces refreshes. Ten external refresh actions produced one replacement visit call in the test. A recent request ID produced none. We intercepted the visit before navigation. Even one visit per client can trigger expensive queries across a large audience. Read the [broadcast measurements](turbo-broadcast.md) before choosing a refresh or grouping authorized recipients.

## Compatibility and limits

The [browser checks](../benchmark/turbo/behavior.cjs) passed on Chromium and WebKit for stock Turbo and both variants. They cover duplicate children and siblings, form fields named `id`, multiple targets, cancellation, permanent elements, focus, HTTP buffering, source disconnect, refresh suppression, lazy loading, event order, scripts and a promoted link. Firefox could not launch in the reference environment. These checks cover selected behaviors, not the entire upstream suite.

The FastErb working source adds [helper checks](../test/helpers_test.rb) for late TagBuilder extensions, view-specific format overrides sharing a lookup context and Action View tag prefixes. Those checks have a cost. In the [8,400-helper stress test](../benchmark/results/turbo-helpers.json), FastErb stream view p50 / p95 was 26.69 / 38.00 ms versus stock 81.45 / 87.84 ms. Frame helper p50 / p95 was 18.90 / 26.18 ms versus stock 54.02 / 58.68 ms. **The stream stress case exceeded the 30 ms p95 target.** The tagged 0.3.0 figures predate these checks. No blanket 30 ms guarantee follows from the replay result.

## Reproduction

Run from the repository root with the development bundle, Node.js 18 or newer, and Playwright's matching browser builds. The full upstream clones are optional for timing.

```sh
git clone https://github.com/hotwired/turbo.git vendor/upstream/turbo
git clone https://github.com/hotwired/turbo-rails.git vendor/upstream/turbo-rails
git -C vendor/upstream/turbo diff v8.0.23 5fef20d -- src/core/frames src/core/streams src/elements/stream_element.js
git -C vendor/upstream/turbo-rails diff v2.0.23 29b0bc0 -- app/channels app/controllers app/jobs app/models
bundle install
bundle exec rake compile test
FAST_ERB_DISABLE_NATIVE=1 bundle exec rake test
npm --prefix benchmark/turbo ci --ignore-scripts
benchmark/turbo/node_modules/.bin/playwright-core install chromium webkit
node benchmark/turbo/behavior.cjs
BROWSER=webkit node benchmark/turbo/behavior.cjs
REPORT=/tmp/server.json bundle exec ruby benchmark/turbo/server.rb
REPORT=/tmp/browser.json node benchmark/turbo/browser.cjs
DIRECT_ONLY=1 REPORT=/tmp/direct.json node benchmark/turbo/browser.cjs
BATCH=1200 REPORT=/tmp/replay-server.json bundle exec ruby benchmark/turbo/server.rb
BATCH=1200 REPLAY_ONLY=1 REPORT=/tmp/replay.json node benchmark/turbo/browser.cjs
CASES=frames,streams SAMPLES=30 REPORT=/tmp/helpers.json bundle exec ruby benchmark/run.rb --suite
```

The server compares status, content type, byte count and SHA-256 after replacing the random masked CSRF token. Browser checks compare ordered article markup within each equivalent outcome, ignoring inter-row whitespace. They also assert node identity where the selected action should preserve it. The browser harness instruments deep frame and fragment clones only. It excludes parser internals, imports and unrelated element clones. Negative sample numbers are warmups. Percentiles use nearest rank.
