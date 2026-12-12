# FastErb 0.2.0 benchmark report

[README](../README.md) · [Architecture](architecture.md) · [Partial results](../benchmark/results/partial-0.2.0.json) · [Extended results](../benchmark/results/suite-0.2.0.json)

## Findings

On this machine, all 22 workloads finished below 30 ms at the 95th percentile for both Rails view time and in-process Rack request time. The highest FastErb p95 was 28.23 ms for the view and 29.06 ms for the request. Both came from building 8,400 Turbo Stream elements in one response.

Two of the 660 measured FastErb requests exceeded 30 ms of view time. Inline links and currency took 31.94 ms once, and an Active Record relation with nested partials took 30.69 ms once. Each case has only 30 timed samples. The p95 is the second slowest observation in that case.

### Where the time went

**Repeated partials.** The `html` and `plain` cases produced identical HTML for the same inputs. The nested version invokes one list partial, 8,400 row partials, and 42,000 cell partials. Stock Rails took 280.39 ms for the nested version and 11.98 ms for the inline version. FastErb brought those times to 9.06 ms and 5.42 ms. In the nested case, median allocations per request fell from 1,252,275 to 9,275.

**Helpers without partials.** The `helpers` case uses the inline table, generates each link with `link_to`, and replaces the role field with a currency value. Its median fell from 263.62 ms to 17.77 ms. Median allocations fell from 1,042,246 to 93,041. Formatting currency alone took 202.73 ms on stock Rails. This points to formatting as a substantial cost in that particular table.

**Active Record.** The `ar_fields` case reads fields from freshly loaded records in inline ERB. Its median fell from 32.41 ms to 16.01 ms. The `ar_relation` case combines these reads with nested partials. Both cases include lazy type conversion. Database setup, updates, and loading happen before the timer starts.

Each comparison runs the complete gem against stock Rails. The workloads overlap, so their savings cannot be added together or attributed to individual patches in isolation.

## Results

Times are in milliseconds. The first four timing columns measure Rails view time. Rack p95 covers the full in-process request with FastErb. Speedup is the ratio of the unrounded stock and FastErb view medians.

| Case | Stock p50 | Stock p95 | FastErb p50 | FastErb p95 | Rack p95 | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `html` | 280.39 | 287.95 | 9.06 | 9.69 | 11.29 | 30.93× |
| `frame` | 282.25 | 289.82 | 10.15 | 19.99 | 21.61 | 27.81× |
| `stream` | 282.53 | 294.82 | 9.12 | 10.19 | 11.54 | 30.99× |
| `plain` | 11.98 | 21.97 | 5.42 | 7.24 | 8.78 | 2.21× |
| `escape` | 6.11 | 14.59 | 2.01 | 2.70 | 3.58 | 3.04× |
| `integer` | 3.60 | 12.29 | 1.65 | 1.98 | 2.73 | 2.18× |
| `links` | 27.44 | 38.18 | 5.17 | 6.72 | 7.50 | 5.31× |
| `routes` | 37.46 | 47.18 | 15.96 | 17.40 | 18.09 | 2.35× |
| `translate` | 25.93 | 36.40 | 11.20 | 13.17 | 15.34 | 2.31× |
| `localize` | 55.04 | 63.33 | 9.07 | 12.63 | 13.22 | 6.07× |
| `time_tag` | 83.75 | 92.13 | 19.58 | 28.07 | 28.71 | 4.28× |
| `currency` | 202.73 | 221.84 | 8.63 | 18.72 | 19.31 | 23.48× |
| `decimal` | 203.86 | 320.79 | 17.33 | 27.77 | 28.35 | 11.76× |
| `delimit` | 43.97 | 55.60 | 8.10 | 18.12 | 18.55 | 5.43× |
| `tags` | 35.14 | 46.35 | 7.29 | 18.49 | 19.27 | 4.82× |
| `helpers` | 263.62 | 271.47 | 17.77 | 26.65 | 27.97 | 14.84× |
| `frames` | 47.67 | 101.55 | 14.85 | 26.07 | 26.81 | 3.21× |
| `streams` | 76.10 | 85.89 | 16.74 | 28.23 | 29.06 | 4.55× |
| `collection` | 265.09 | 271.34 | 14.82 | 16.81 | 18.28 | 17.88× |
| `mixed` | 356.36 | 367.52 | 15.33 | 24.44 | 25.40 | 23.25× |
| `ar_fields` | 32.41 | 46.56 | 16.01 | 20.30 | 21.92 | 2.02× |
| `ar_relation` | 328.61 | 352.91 | 20.42 | 25.10 | 26.75 | 16.10× |

The [primary worker](../benchmark/worker.rb) sends HTML, Turbo Frame, and Turbo Stream requests in rotating order. The singular `frame` and `stream` cases render one list in the requested format. The plural `frames` and `streams` cases generate one Turbo element per row inside an HTML response. The [extended worker](../benchmark/suite_worker.rb) uses the [19 case definitions](../benchmark/cases.rb) to isolate common template patterns.

## Measurement protocol

| Setting | Value |
| --- | --- |
| Runtime | CRuby 3.2.2, arm64 Darwin 24, YJIT off, GC enabled |
| Framework | Rails 8.1.2, turbo-rails 2.0.23, I18n 1.14.8 |
| Application | [Minimal Rails app](../benchmark/app.rb), production settings, eager loading off, template caching on, info logs to the null device |
| Inputs | 8,400 rows per request with changing values, in-memory SQLite for Active Record cases |
| Sampling | Stock Rails first, FastErb second, separate processes, 3 warmups and 30 timed requests per case and engine |
| FastErb | Native extension enabled, native attribute reads enabled in Active Record cases |

The [runner](../benchmark/run.rb) checks that the compiler changed between processes. Both workers require successful HTTP responses. The runner compares case, sample number, content type, byte count, and SHA-256 digest. Only the randomized CSRF token value in the Frame layout is normalized before hashing. **All 726 response pairs matched**, including 66 warmup pairs.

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
SAMPLES=30 REPORT=suite.json bundle exec ruby benchmark/run.rb --suite --check-latency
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
