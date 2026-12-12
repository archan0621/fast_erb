# Production workloads in FastErb 0.3.0

[README](../README.md) · [Architecture](architecture.md) · [View timings](benchmarks.md) · [Order request samples](../benchmark/results/orders-0.3.0.json)

## Choosing a rendering strategy

Start with a bounded page and preload the associations used by its partials. In the [orders application](../benchmark/production/app.rb), one customer lookup per order turned a 50-row page into 51 SELECTs. The following controller pattern reduces that to two. Strict loading also raises when a later change accidentally introduces a lazy association read.

```ruby
@orders = Order.where(tenant: current_tenant.id)
               .order(:id)
               .strict_loading
               .preload(:customer)
               .limit(50)
               .offset((page - 1) * 50)
```

On FastErb, that change reduced median Rack time from **7.60 ms to 2.09 ms**. With the same preloaded data, stock Rails took 4.60 ms. FastErb never changes the application's SQL, selects a page size, or adds an association preload automatically.

### When to cache

For these small rows, rendering directly was faster than retrieving 50 individual cached fragments. The same held for a collection cache using a bulk read. Each strategy still has to load records and build keys. The [list template](../benchmark/production/views/orders/_list.html.erb) compares those paths with a single cached list fragment inside the normal page or Turbo response.

| 50 orders | SELECTs | Rails p50 | FastErb p50 | Rails p95 | FastErb p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Lazy customer reads | 51 | 10.55 | 7.60 | 14.78 | 13.62 |
| Preloaded, no cache | 2 | 4.60 | 2.09 | 6.94 | 6.64 |
| Row fragments, cold | 2 | 11.53 | 8.87 | 22.66 | 10.04 |
| Row fragments, warm | 2 | 4.54 | 4.54 | 7.05 | 8.37 |
| Collection, cold | 2 | 9.18 | 7.10 | 14.07 | 8.29 |
| Collection, warm | 2 | 5.88 | 5.73 | 7.86 | 7.47 |
| List fragment, cold | 3 | 4.97 | 2.51 | 6.74 | 4.74 |
| List fragment, warm | 1 | 0.70 | 0.69 | 1.21 | 1.35 |
| Row fragments after edit | 2 | 4.33 | 4.71 | 6.87 | 13.55 |
| Collection after edit | 2 | 5.57 | 5.91 | 7.32 | 7.09 |
| List fragment after edit | 3 | 4.62 | 2.35 | 8.63 | 4.29 |
| Uncached reference after edit | 2 | 4.69 | 1.85 | 5.82 | 3.46 |
| Turbo Frame | 2 | 4.65 | 3.60 | 7.18 | 4.61 |
| Turbo Stream | 2 | 4.60 | 1.98 | 7.36 | 3.08 |

All times are in-process Rack milliseconds, including SQL and model loading. The list cache is an explicit application choice. On a hit, both engines skip rendering the rows. Most of the savings come from avoiding database and rendering work in the application.

### Invalidation and authorization

The list key includes tenant, role, locale, mount path, page, page size, and a tenant-specific revision. The example updates the order price, customer email, and revision in one database transaction. The fragment expires after five minutes. The benchmark checks that the first request after a write already matches a fresh uncached response. Row and collection caches must reuse exactly 49 of 50 fragments.

The fixture has two tenants, two roles, and fixed ordering. A production key must cover every input that affects visibility or output, including per-user policies, filters, sort order, and currency when applicable. Every writer that can affect the list must advance the relevant revisions. This includes background jobs and bulk writes. Keep session-specific forms and CSRF tokens outside shared fragments. For frequently changing lists or complex permissions, the uncached preloaded path is a simpler starting point.

## Four concurrent request streams

Four threads rotate between administrator and viewer roles, English and Korean, and HTML, Turbo Frame, and Turbo Stream requests. Each group uses the same actor and format sequence. Every response is checked for the correct records, escaped customer names, language, links, prices, and visibility of private email addresses.

| Mode | Rails p50 | FastErb p50 | Rails p95 | FastErb p95 |
| --- | ---: | ---: | ---: | ---: |
| Preloaded, no cache | 20.56 | 10.31 | 40.12 | 22.48 |
| Row fragments | 15.97 | 15.74 | 36.39 | 39.29 |
| Collection cache | 21.90 | 23.81 | 47.07 | 49.41 |
| List fragment | 2.80 | 2.79 | 7.09 | 8.84 |

The row and collection caches **exceeded 30 ms at p95** with both engines. These data do not establish a throughput limit or predict the effect of a remote cache. Timing includes contention within a single Ruby process. Repeated runs can vary with GC and thread scheduling.

## Reproduce the comparison

```sh
bundle install
bundle exec rake compile test
REPORT=orders.json bundle exec ruby benchmark/production/run.rb --check
PAGE_SIZE=100 WARMUPS=3 SAMPLES=10 bundle exec ruby benchmark/production/run.rb
bundle exec ruby test/form_round_trip_test.rb
```

The [worker](../benchmark/production/worker.rb) runs each engine in a separate production-mode Rails process with eager loading, a fresh file-backed SQLite database, and a shared in-process memory cache. The reference run uses CRuby 3.2.2 on macOS arm64, Rails 8.1.2, turbo-rails 2.0.23, and the native extension. It excludes app boot, fixture writes, network transit, external authentication, browser execution, and response verification.

There are 14 serial cases and four concurrent groups. Each case or thread runs three warmups and 30 measured requests. The [runner](../benchmark/production/run.rb) checked **990 response pairs** including warmups. It compares content type, byte count, request identity, and body digests after normalizing the randomized Frame CSRF token. Each worker checks query counts and cache behavior. The optional `--check` enforces the 30 ms Rack p95 budget for preloaded uncached responses and list fragments, including their concurrent groups. Other strategies remain visible as comparison cases.

The [form tests](../test/form_round_trip_test.rb) use actual cookies and tokens. They submit a Turbo form with nested fields, check escaped output on a 422 validation response, resubmit successfully using the returned form, and verify that a different session cannot reuse its token. They check server responses without running Turbo JavaScript in a browser.
