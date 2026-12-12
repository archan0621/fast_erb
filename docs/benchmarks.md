# FastErb 0.3.0 benchmark report

[README](../README.md) · [Production workloads](production.md) · [Architecture](architecture.md) · [Partial results](../benchmark/results/partial-0.3.0.json) · [Extended results](../benchmark/results/suite-0.3.0.json) · [Combined results](../benchmark/results/priced-0.3.0.json)

## Findings

All 24 workloads produced matching responses. The largest median FastErb view time was 21.22 ms. View p95 stayed below 30 ms in every case. Rack p95 exceeded 30 ms in one case, generating 8,400 Turbo Stream elements in a single request (30.30 ms). This test exercises a single warmed process for each engine and group. The [orders benchmark](production.md) adds SQL, cache invalidation and concurrent requests.

### Where the time went

**Repeated partials.** The `html` and `plain` cases produce identical HTML. One list partial calls 8,400 row partials, each rendering five cells. Stock Rails spent 290.54 ms on the nested version and 12.38 ms on the inline version. In the nested case, median allocations per request fell from 1,252,275 to 9,275.

**Combined helpers.** The [priced row](../benchmark/views/users/_priced_user.html.erb) calls a named route inside `link_to`, passes a Turbo attribute and formats a fractional currency amount. The same markup runs as a partial and as inline ERB. Median view time dropped from 422.94 ms to 21.22 ms for the partial. Median request allocations fell from 1,311,018 to 51,130. Both variants passed the 30 ms p95 target in the reference environment.

**Sensitivity to the environment.** In a separate local Rails 8.1.2 application with eager loading, `rails/all` and I18n 1.15.2, the same 8,400 priced rows had a median of 19.60 ms and a p95 of 33.72 ms with FastErb. That spot check exceeded the target. Its 30 samples are separate from the reference tables.

**Active Record.** The `ar_fields` case reads fields from freshly loaded records in inline ERB. The `ar_relation` case combines these reads with nested partials. Both cases include lazy type conversion. Database setup, updates, and loading happen before the timer starts.

Each comparison runs the complete gem against stock Rails. The workloads overlap, so their savings cannot be added together or attributed to individual patches in isolation.

## Results

Times are in milliseconds. The first four timing columns measure Rails view time. Rack p95 covers the full in-process request with FastErb. Speedup is the ratio of the unrounded stock and FastErb view medians.

| Case | Stock p50 | Stock p95 | FastErb p50 | FastErb p95 | Rack p95 | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `html` | 290.54 | 316.86 | 8.89 | 10.24 | 11.65 | 32.70× |
| `frame` | 288.67 | 301.08 | 9.88 | 19.78 | 21.31 | 29.22× |
| `stream` | 290.69 | 310.91 | 9.06 | 10.45 | 12.14 | 32.08× |
| `priced` | 422.94 | 455.47 | 21.22 | 23.05 | 24.01 | 19.93× |
| `priced_inline` | 296.12 | 355.43 | 20.77 | 22.21 | 23.25 | 14.26× |
| `plain` | 12.38 | 22.78 | 5.46 | 7.68 | 9.42 | 2.27× |
| `escape` | 6.97 | 16.87 | 2.12 | 2.46 | 3.32 | 3.28× |
| `integer` | 3.94 | 13.01 | 1.67 | 2.10 | 2.86 | 2.35× |
| `links` | 27.93 | 38.74 | 4.47 | 5.02 | 5.95 | 6.24× |
| `routes` | 39.75 | 49.70 | 8.86 | 9.94 | 10.70 | 4.49× |
| `translate` | 25.99 | 37.03 | 10.97 | 12.55 | 13.22 | 2.37× |
| `localize` | 55.48 | 63.46 | 8.95 | 13.42 | 13.90 | 6.20× |
| `time_tag` | 82.69 | 91.11 | 20.11 | 28.87 | 29.66 | 4.11× |
| `currency` | 200.07 | 208.06 | 8.75 | 10.20 | 10.63 | 22.88× |
| `decimal` | 199.34 | 208.76 | 9.03 | 9.47 | 10.15 | 22.07× |
| `delimit` | 44.36 | 55.38 | 8.17 | 8.74 | 9.33 | 5.43× |
| `tags` | 35.32 | 46.38 | 7.03 | 17.83 | 18.65 | 5.02× |
| `helpers` | 262.12 | 272.05 | 16.85 | 26.22 | 27.88 | 15.56× |
| `frames` | 47.54 | 58.57 | 14.84 | 26.84 | 27.69 | 3.20× |
| `streams` | 76.65 | 88.21 | 16.67 | 29.37 | 30.30 | 4.60× |
| `collection` | 263.81 | 268.04 | 15.22 | 26.55 | 28.09 | 17.33× |
| `mixed` | 355.09 | 363.81 | 14.13 | 15.83 | 16.72 | 25.14× |
| `ar_fields` | 32.10 | 47.85 | 16.22 | 21.67 | 23.26 | 1.98× |
| `ar_relation` | 325.97 | 352.34 | 20.19 | 23.60 | 24.98 | 16.14× |

The [primary worker](../benchmark/worker.rb) sends HTML, Turbo Frame, and Turbo Stream requests in rotating order. The singular `frame` and `stream` cases render one list in the requested format. The plural `frames` and `streams` cases generate one Turbo element per row inside an HTML response. The [extended worker](../benchmark/suite_worker.rb) uses the [19 individual cases and two combined cases](../benchmark/cases.rb) to isolate common template patterns.

## Measurement protocol

| Setting | Value |
| --- | --- |
| Runtime | CRuby 3.2.2, arm64 Darwin 24, YJIT off, GC enabled |
| Framework | Rails 8.1.2, turbo-rails 2.0.23, I18n 1.14.8 |
| Application | [Minimal Rails app](../benchmark/app.rb), production settings, eager loading off, template caching on, info logs to the null device |
| Inputs | 8,400 rows per request with changing values, in-memory SQLite for Active Record cases |
| Sampling | Stock Rails first, FastErb second, separate processes, 3 warmups and 30 timed requests per case and engine |
| FastErb | Native extension enabled, native attribute reads enabled in Active Record cases |

The [runner](../benchmark/run.rb) checks that the compiler changed between processes. Both workers require successful HTTP responses. The runner compares case, sample number, content type, byte count, and SHA-256 digest. Only the randomized CSRF token value in the Frame layout is normalized before hashing. **All 792 response pairs matched**, including 72 warmup pairs.

Each JSON file contains `stock` and `fast` runs. Negative sample numbers identify warmups. Percentiles use the nearest rank after removing warmups.

- `view_ms` comes from `view_runtime` on `process_action.action_controller` and includes layout rendering.
- `rack_ms` is elapsed wall time around `Rack::MockRequest`. It includes middleware and controller dispatch.
- `cpu_ms` and `objects` measure process CPU time and allocated Ruby objects across the request.
- `gc_ms` in the extended suite is the change in Ruby's cumulative GC time during the request.

The harness excludes application boot, input generation, database loading, response verification, network transit, and browser rendering. It exercises serial requests on one host. Workload size, CPU architecture, concurrent traffic, GC timing, and application-specific hooks can all change the result.

## Reproduce the run

From the repository root, use the Ruby version in [`.ruby-version`](../.ruby-version) and install the dependencies. Leave the `FAST_ERB_DISABLE*` variables unset for the reference comparison.

```sh
bundle install
bundle exec rake compile test
SAMPLES=30 REPORT=partial.json bundle exec ruby benchmark/run.rb --check
SAMPLES=30 REPORT=suite.json bundle exec ruby benchmark/run.rb --suite
CASES=priced,priced_inline SAMPLES=30 REPORT=priced.json bundle exec ruby benchmark/run.rb --suite --check
```

The defaults are 8,400 rows and three warmups. The commands set the sample count explicitly for both workers. The reports are written in the working directory, leaving the reference files unchanged.

- `--check-latency` requires FastErb view and Rack p95 at or below 30 ms in every selected case.
- `--check` also requires a tenfold improvement in median view time. The primary workloads use this stricter threshold.
- Omit both checks to compare response content and print timings on a different machine without a latency threshold.

To investigate a specific workload, select its case name and vary one setting at a time.

```sh
CASES=plain,helpers,mixed,ar_fields SAMPLES=10 bundle exec ruby benchmark/run.rb --suite
FAST_ERB_DISABLE_ATTRIBUTES=1 CASES=ar_fields,ar_relation SAMPLES=10 bundle exec ruby benchmark/run.rb --suite
```
