# FastErb

FastErb is an experimental Ruby gem for Rails 8.1 applications that spend a large share of request time rendering ERB. It speeds up repeated partials, HTML escaping, view helpers, and Turbo responses. Existing templates keep their normal Rails syntax.

[Installation](#installation) · [How it works](docs/architecture.md) · [Production workloads](docs/production.md) · [Turbo audit](docs/turbo-audit.md) · [Benchmark report](docs/benchmarks.md) · [Development](#development)

## What changes

Consider a view that renders a table of users.

```erb
<% @users.each do |user| %>
  <%= render "users/user", user: user %>
<% end %>
```

If each row renders five more partials, a list of 8,400 users requires 50,400 row and cell renders. FastErb can resolve the templates once per loop and write eligible expressions into the same output buffer. The next request still reads the current records, resolves the applicable templates, and escapes the output. FastErb caches compiled code and formatting rules. It never caches response bodies.

Helpers can dominate rendering time even when a view has no partials. FastErb also handles common calls to `link_to`, `number_to_currency`, `time_tag`, and Turbo helpers independently of loop compilation.

## Rendering changes in 0.3.3

With 30 rows, a partial containing a block link and an image took **0.278 ms** at the median, down from **0.495 ms** in 0.3.2 and **0.626 ms** in stock Rails. That is 44% less view time than the previous native build and 56% less than Rails. Median allocations fell from 2,416 to 1,517 per render between native builds. The same templates run in all three configurations.

* **Partial locals.** A named partial can reuse a resolved template when its locals mix variables with simple quoted strings, decimal numbers or symbols. Ruby evaluates the original arguments on each iteration. Interpolation, duplicate keys and unsupported expressions keep the original render call.
* **Block links.** The native extension prepares supported symbol keys and a plain string URL before calling Rails’ `content_tag`. Rails captures the block once. A shallow copy preserves changes to nested values during capture. Explicit `href`, `method`, custom routing and unsupported options go through Rails.
* **Images.** The ERB compiler escapes and assembles fixed `alt`, `class`, `id`, `title`, `loading`, `decoding`, `width` and `height` attributes in their original order. Rails still resolves each source at render time. Current loading and decoding defaults apply when omitted. Dynamic attributes, `srcset`, `size` and custom builders use the original helper. The native tag writer also handles small integer dimensions on the general path.

### Helper measurements

The [helper benchmark](benchmark/helpers/run.rb) renders seven versions of the same HTML. Both partials use a block link and an image. `literal` passes the row and three literal locals, while `variable` passes the row and a style variable. Only the style and row affect output. `inline` renders both helpers in the loop. `dynamic` reads the image width from the row. `link` and `image` each use one helper and write the other tag directly. `direct` uses ERB for both tags and serves as an output control for root-relative URLs.

Times are **median / p95 milliseconds** for a complete view. Objects are median allocations for Rails / 0.3.2 native / 0.3.3 native. The Rails column comes from the 0.3.3 native comparison. The [raw measurements](benchmark/results/helpers-0.3.3.json.gz) include the separate Rails control for every run.

| Rows | Case | Rails | 0.3.2 native | 0.3.3 native | 0.3.3 Ruby | Objects |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 30 | literal | 0.626 / 0.740 | 0.495 / 0.608 | 0.278 / 0.364 | 0.410 / 0.471 | 2806 / 2416 / 1517 |
| 30 | variable | 0.605 / 0.817 | 0.403 / 0.437 | 0.281 / 0.326 | 0.440 / 0.493 | 2776 / 1997 / 1517 |
| 30 | inline | 0.366 / 0.481 | 0.251 / 0.305 | 0.157 / 0.217 | 0.277 / 0.329 | 1940 / 1550 / 1125 |
| 30 | dynamic | 0.366 / 0.431 | 0.248 / 0.324 | 0.170 / 0.228 | 0.331 / 0.416 | 1940 / 1550 / 1155 |
| 30 | link | 0.160 / 0.222 | 0.072 / 0.109 | 0.059 / 0.105 | 0.150 / 0.202 | 980 / 620 / 555 |
| 30 | image | 0.223 / 0.325 | 0.190 / 0.228 | 0.115 / 0.159 | 0.141 / 0.185 | 1065 / 975 / 615 |
| 30 | direct | 0.033 / 0.042 | 0.023 / 0.025 | 0.022 / 0.031 | 0.032 / 0.034 | 105 / 45 / 45 |

At 30 rows, the gap between the literal partial and the inline loop shrank from 0.244 to 0.121 ms. Even with no partial, the two helpers together dropped from 0.251 to 0.157 ms. These differences compare whole renders and cannot be added as independent component costs. At one row, the literal median changed by only 0.001 ms and p95 rose from 0.040 to 0.043 ms. The Ruby-only build skips native link handling. Its 30-row link median was 0.150 ms versus 0.143 ms in its own Rails control.

<details>
<summary>One and 100 rows</summary>

| Rows | Case | Rails | 0.3.2 native | 0.3.3 native | 0.3.3 Ruby | Objects |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | literal | 0.040 / 0.053 | 0.034 / 0.040 | 0.033 / 0.043 | 0.040 / 0.044 | 138 / 125 / 125 |
| 1 | variable | 0.040 / 0.053 | 0.040 / 0.072 | 0.033 / 0.043 | 0.040 / 0.048 | 137 / 141 / 125 |
| 1 | inline | 0.032 / 0.041 | 0.027 / 0.033 | 0.022 / 0.028 | 0.028 / 0.034 | 113 / 100 / 81 |
| 1 | dynamic | 0.031 / 0.043 | 0.026 / 0.040 | 0.022 / 0.032 | 0.031 / 0.036 | 113 / 100 / 82 |
| 1 | link | 0.023 / 0.031 | 0.019 / 0.023 | 0.017 / 0.022 | 0.024 / 0.026 | 81 / 69 / 62 |
| 1 | image | 0.026 / 0.034 | 0.024 / 0.030 | 0.019 / 0.024 | 0.022 / 0.026 | 79 / 76 / 64 |
| 1 | direct | 0.017 / 0.023 | 0.015 / 0.019 | 0.014 / 0.017 | 0.016 / 0.019 | 47 / 45 / 45 |
| 100 | literal | 1.996 / 2.265 | 1.526 / 1.786 | 0.881 / 1.049 | 1.361 / 1.539 | 9246 / 7946 / 4877 |
| 100 | variable | 1.970 / 2.180 | 1.230 / 1.414 | 0.872 / 1.072 | 1.357 / 1.451 | 9146 / 6477 / 4877 |
| 100 | inline | 1.175 / 1.377 | 0.815 / 1.002 | 0.510 / 0.633 | 0.910 / 1.004 | 6350 / 5050 / 3645 |
| 100 | dynamic | 1.179 / 1.378 | 0.815 / 0.984 | 0.548 / 0.664 | 1.077 / 1.184 | 6350 / 5050 / 3745 |
| 100 | link | 0.491 / 0.579 | 0.228 / 0.268 | 0.188 / 0.239 | 0.482 / 0.523 | 3150 / 1950 / 1745 |
| 100 | image | 0.711 / 0.774 | 0.614 / 0.719 | 0.362 / 0.446 | 0.418 / 0.496 | 3445 / 3145 / 1945 |
| 100 | direct | 0.066 / 0.081 | 0.038 / 0.064 | 0.036 / 0.050 | 0.063 / 0.067 | 245 / 45 / 45 |

</details>

The runs used installed gems on arm64 macOS, Ruby 3.2.2, Rails 8.1.3, turbo-rails 2.0.23 and I18n 1.14.8. Each worker reused one view context with GC enabled. Each case and size had 10 warmups and 100 timed renders in rotating order. Rows and URLs changed between samples. Timing covers `view.render` and excludes input creation, cold setup, SQL, middleware and browser work. Each run checked 2,310 output pairs including warmups. All variants matched byte for byte within each worker, and SHA-256 digests matched across all six workers. The runner also checks row order and escaped query separators.

The installed package passed 93 tests per configuration with native code enabled and disabled on Rails 8.1.2 and 8.1.3 with turbo-rails 2.0.23 and I18n 1.14.8, plus Rails 8.1.3 with turbo-rails 2.0.22 and I18n 1.15.2. On Rails 8.1.3 the native build also matched Rails on 1,728 list responses, 114 rendering suite responses, 180 production suite requests and 48 Turbo responses.

### Request latency in 0.3.3

The separate [request benchmark](benchmark/worker.rb) renders a nested table through Rack. The usual 8,400 rows took about 240 ms in stock Rails, so a second run increased only the row count by 25% to approach 300 ms. Both runs used the native build with YJIT off, three warmups and 30 timed requests per format. All 198 response pairs matched after normalizing the masked CSRF token in frame responses. The [request data](benchmark/results/requests-0.3.3.json.gz) includes view and Rack timings in milliseconds.

| Rows | Format | Rails view p50 / p95 | FastErb view p50 / p95 | FastErb Rack p50 / p95 | View speedup |
| ---: | --- | ---: | ---: | ---: | ---: |
| 8,400 | html | 240.45 / 265.02 | 7.42 / 7.87 | 8.36 / 8.79 | 32.39× |
| 8,400 | frame | 240.02 / 245.41 | 7.97 / 15.41 | 8.96 / 16.41 | 30.10× |
| 8,400 | stream | 242.68 / 249.55 | 7.41 / 8.72 | 8.36 / 9.77 | 32.73× |
| 10,500 | html | 287.81 / 305.67 | 9.49 / 10.20 | 10.65 / 11.35 | 30.33× |
| 10,500 | frame | 286.98 / 295.46 | 9.43 / 10.10 | 10.64 / 11.29 | 30.43× |
| 10,500 | stream | 287.87 / 299.18 | 9.35 / 9.97 | 10.51 / 11.09 | 30.80× |

This workload exercises nested partials and buffer writes. Its speedup includes optimizations from earlier versions. The helper measurements above show the incremental changes for link and image workloads. Neither test predicts database, network or browser latency.

## Compatibility in 0.3.2

FastErb checks the framework APIs used by each optimization. A Rails patch upgrade no longer disables template reuse, route generation or native attribute reads solely because the version changed. A detached row verifies the layout and type conversion used by the native reader. Turbo and I18n integrations check supported methods and signatures independently. Unsupported operations use the original framework path.

On Rails 8.1.3 the previous checkout at `9f8779c` missed all 12 expected multi-local calls in the regression test. The new build exercised all 12. The [comparison](benchmark/results/compatibility-8.1.3.json.gz) uses the same 30-row templates, eight warmups and 100 timed requests. Times are median / p95 view milliseconds. Both runs used native extensions. All 1,728 responses per engine matched across runs, including other list sizes and warmups.

| Template | Previous FastErb | Updated FastErb | Updated run, stock Rails |
| --- | ---: | ---: | ---: |
| Shorthand | 0.616 / 0.770 | 0.405 / 0.479 | 0.803 / 0.876 |
| Explicit | 0.628 / 0.758 | 0.409 / 0.479 | 0.819 / 0.911 |
| Stream append | 0.713 / 0.823 | 0.444 / 0.525 | 0.923 / 1.075 |
| Indexed | 0.330 / 0.409 | 0.258 / 0.309 | 0.446 / 0.488 |

The [compatibility matrix](.github/workflows/compatibility.yml) exercises Rails 8.1.2 and 8.1.3, two Turbo and I18n combinations, and a floating Rails 8.1.x job. The latter checks for changes in future releases. The historical measurements below retain their original dependencies.

## Rendering changes in 0.3.1

- **Multiple locals.** The [compiler](lib/fast_erb/compiler.rb) recognizes a literal partial path with two or more named local variables after an `each` or `each_with_index` block opens. [Template reuse](lib/fast_erb/named_partial.rb) works with shorthand calls, explicit `locals:` and an optional `formats: [:html]` on the explicit form. Ruby evaluates the receiver and runs the loop. Rails receives fresh locals for each render. The resolved template lives only for that call site during the current template execution.
- **Compatibility.** The original 0.3.1 measurements used Action View 8.1.2. Custom rendering methods, strict locals, dynamic paths, helper arguments and active partial instrumentation can select the original Rails call. A change in lookup details, prefixes or view paths invalidates reuse. Exceptions propagate without replaying the row.
- **Block output.** Rails still captures block links and resolves image URLs. The [native tag writer](ext/fast_erb/tags.h) can append a trusted UTF-8 SafeBuffer directly. Mutated buffers and unsupported values retain the existing escaping path.
- **Turbo.** A string ID with a single string class can skip dynamic frame tag name conversion. Rails handles capture and attribute escaping. [Stream helpers](lib/fast_erb/turbo_helpers.rb) check late extensions, per-view format overrides and custom tag prefixes. The gem preserves action boundaries.

## Measured performance

[Small lists](#small-lists) · [Large lists](#large-lists) · [SQL and caching](#sql-and-caching) · [Turbo](#turbo) · [Broadcasts](#broadcasts)

Times are milliseconds. View time measures server rendering. Rack time measures the in-process request. DOM time measures the browser applying an update. These clocks cover different work. Percentiles use nearest rank after warmups. Results are synthetic measurements on macOS arm64 with CRuby 3.2.2, Rails 8.1.2 and turbo-rails 2.0.23.

### Small lists

For 30 rows, the installed 0.3.1 build reduced median view time from **0.823 to 0.407 ms** for shorthand rendering and from **0.939 to 0.463 ms** for a Turbo Stream response. Data was already in memory. SQL, asset delivery, network latency and browser paint are outside this test.

The [runner](benchmark/lists/run.rb) rotates four [templates](benchmark/lists/views/entries) across four sizes. Shorthand and explicit calls pass two locals. The append case specifies HTML inside a stream and also replaces a control. Indexed rendering writes conditional HTML directly. All use named routes, block links and images.

Each combination ran eight warmups and 100 timed requests in separate Rails and FastErb processes. The [raw results](benchmark/results/lists-0.3.1.json.gz) include the previous native checkout at `78b47bf`, the installed 0.3.1 package with native code, and the same package with native code disabled. Each run includes its own stock control. The table uses the stock control from the installed native run.

| Template | Rows | Rails view p50 | Previous p50 | 0.3.1 native p50 / p95 | 0.3.1 Ruby p50 / p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shorthand | 0 | 0.060 | 0.058 | 0.057 / 0.069 | 0.059 / 0.102 |
| Shorthand | 1 | 0.090 | 0.082 | 0.085 / 0.123 | 0.093 / 0.138 |
| Shorthand | 10 | 0.318 | 0.227 | 0.193 / 0.265 | 0.261 / 0.323 |
| Shorthand | 30 | 0.823 | 0.542 | 0.407 / 0.508 | 0.624 / 0.691 |
| Explicit | 0 | 0.060 | 0.058 | 0.058 / 0.095 | 0.059 / 0.077 |
| Explicit | 1 | 0.091 | 0.083 | 0.085 / 0.130 | 0.092 / 0.116 |
| Explicit | 10 | 0.317 | 0.229 | 0.194 / 0.252 | 0.265 / 0.328 |
| Explicit | 30 | 0.829 | 0.546 | 0.447 / 0.510 | 0.624 / 0.685 |
| Append | 0 | 0.065 | 0.055 | 0.055 / 0.078 | 0.056 / 0.096 |
| Append | 1 | 0.101 | 0.086 | 0.088 / 0.134 | 0.095 / 0.112 |
| Append | 10 | 0.359 | 0.265 | 0.210 / 0.274 | 0.281 / 0.339 |
| Append | 30 | 0.939 | 0.636 | 0.463 / 0.545 | 0.678 / 0.753 |
| Indexed | 0 | 0.060 | 0.058 | 0.057 / 0.078 | 0.059 / 0.071 |
| Indexed | 1 | 0.083 | 0.077 | 0.075 / 0.123 | 0.080 / 0.120 |
| Indexed | 10 | 0.196 | 0.145 | 0.138 / 0.189 | 0.177 / 0.225 |
| Indexed | 30 | 0.451 | 0.277 | 0.258 / 0.335 | 0.370 / 0.424 |

With one row the three partial cases took 0.002–0.003 ms longer than the previous build. A single call offers little opportunity for reuse. Very small differences are sensitive to run order and machine load.

<details>
<summary>Request latency and median allocated objects per request</summary>

| Template | Rows | Rails Rack p50 / p95 | Native Rack p50 / p95 | Rails objects | Native objects |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shorthand | 0 | 0.198 / 0.262 | 0.195 / 0.250 | 649 | 634 |
| Shorthand | 1 | 0.228 / 0.301 | 0.221 / 0.279 | 753 | 728 |
| Shorthand | 10 | 0.459 / 0.573 | 0.334 / 0.433 | 1,603 | 1,185 |
| Shorthand | 30 | 0.969 / 1.166 | 0.577 / 0.666 | 3,493 | 2,165 |
| Explicit | 0 | 0.200 / 0.302 | 0.194 / 0.261 | 648 | 633 |
| Explicit | 1 | 0.228 / 0.312 | 0.222 / 0.278 | 753 | 728 |
| Explicit | 10 | 0.461 / 0.546 | 0.333 / 0.408 | 1,612 | 1,194 |
| Explicit | 30 | 0.973 / 1.112 | 0.588 / 0.653 | 3,522 | 2,194 |
| Append | 0 | 0.203 / 0.270 | 0.192 / 0.247 | 690 | 647 |
| Append | 1 | 0.239 / 0.312 | 0.225 / 0.283 | 805 | 751 |
| Append | 10 | 0.510 / 0.655 | 0.349 / 0.442 | 1,745 | 1,271 |
| Append | 30 | 1.085 / 1.289 | 0.618 / 0.715 | 3,835 | 2,391 |
| Indexed | 0 | 0.199 / 0.272 | 0.195 / 0.251 | 650 | 635 |
| Indexed | 1 | 0.221 / 0.296 | 0.212 / 0.306 | 720 | 685 |
| Indexed | 10 | 0.338 / 0.493 | 0.275 / 0.354 | 1,228 | 998 |
| Indexed | 30 | 0.596 / 0.774 | 0.403 / 0.476 | 2,358 | 1,658 |

</details>

All six sets of 1,728 responses matched on case, size, iteration, content type and body SHA-256. The harness checks status, escaping, image order and stream actions. [Regression tests](test/named_partial_test.rb) cover format restoration, variants, callbacks, exceptions and custom helpers.

### Large lists

The [0.3.0 reference suite](docs/benchmarks.md) rendered 8,400 rows with three warmups and 30 measurements per case. All 792 response pairs matched. The nested HTML workload cut median allocations from 1,252,275 to 9,275. The combined route, link and currency workload cut them from 1,311,018 to 51,130. Active Record cases include field conversion after loading. The first four timing columns measure view time. Rack p95 is for FastErb.

<details>
<summary>All 24 rendering workloads</summary>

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

</details>

The 30 ms threshold depends on the workload and runtime. Stream helper Rack p95 reached 30.30 ms. A separate eager-loaded Rails process with I18n 1.15.2 recorded 19.60 ms median and 33.72 ms p95 for priced rows.

### SQL and caching

The [0.3.0 request suite](docs/production.md) checked 990 response pairs, including warmups. Preloading reduced the query count from 51 to two. On the same preloaded page FastErb reduced median Rack time from 4.60 to 2.09 ms. The application controls SQL, cache keys and invalidation. Edited row fragments and concurrent collection caching showed regressions.

<details>
<summary>14 serial cases and four concurrent cases, Rack time</summary>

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

Four threads rotated through roles, locales and response formats.

| Mode | Rails p50 | FastErb p50 | Rails p95 | FastErb p95 |
| --- | ---: | ---: | ---: | ---: |
| Preloaded, no cache | 20.56 | 10.31 | 40.12 | 22.48 |
| Row fragments | 15.97 | 15.74 | 36.39 | 39.29 |
| Collection cache | 21.90 | 23.81 | 47.07 | 49.41 |
| List fragment | 2.80 | 2.79 | 7.09 | 8.84 |

</details>

### Turbo

The [Turbo study](docs/turbo-audit.md) separates server work from application choices and experimental browser changes. In a later 8,400-element helper run with compatibility checks, frame view p50 / p95 fell from 54.02 / 58.68 to 18.90 / 26.18 ms. Stream view p50 / p95 fell from 81.45 / 87.84 to 26.69 / 38.00 ms, missing the p95 target.

On stock Turbo, combining 1,200 compatible appends reduced median DOM time from **333.2 to 19.6 ms**. The next animation callback came at 33.3 ms. Combining actions requires application knowledge of ordering, duplicate IDs and intermediate effects. FastErb never merges these operations automatically.

<details>
<summary>Frame scope, stream actions, payload sizes and browser experiments</summary>

The fixture starts with 1,000 rows. Rack columns are medians. Gzip sizes were calculated outside the timer. Chromium received intercepted responses for frames and already available text for streams. The frame-load event occurred at 50.2 ms even when insertion completed at 18.5 ms.

| Operation | Rails Rack | FastErb Rack | Body bytes | Gzip bytes | Turbo DOM p50 | Turbo DOM p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Frame plus 3,000 unrelated rows | 26.102 | 2.176 | 591,937 | 45,536 | 18.6 | 21.4 |
| Requested frame only | 7.243 | 0.904 | 144,922 | 11,760 | 18.5 | 18.9 |
| Update list contents | 6.834 | 0.798 | 144,655 | 11,505 | 18.3 | 18.6 |
| Morph list contents | 6.832 | 0.849 | 144,670 | 11,524 | 62.2 | 65.3 |
| Replace one order | 0.433 | 0.308 | 232 | 181 | 16.8 | 17.4 |
| Update one status | 0.264 | 0.250 | 91 | 92 | 16.7 | 16.8 |
| Append 100 orders in 100 actions | 2.335 | 1.409 | 23,101 | 1,306 | 35.0 | 37.1 |
| Append 100 orders in one action | 0.904 | 0.344 | 14,983 | 1,246 | 17.3 | 17.6 |

The replay used unique IDs and verified the order and markup of all 2,200 resulting rows.

| Metric | 1,200 append actions | One append containing 1,200 rows |
| --- | ---: | ---: |
| Stock Rack p50 / p95 | 23.789 / 33.229 ms | 8.143 / 8.953 ms |
| FastErb Rack p50 / p95 | 14.116 / 19.308 ms | 1.062 / 1.295 ms |
| Body bytes / gzip bytes | 277,201 / 14,500 | 178,883 / 13,766 |
| Deep fragment clones | 2,400 | 2 |
| Sum of action durations, p50 | 314.1 ms | 2.9 ms |
| Dispatch to DOM completion, p50 / p95 | 333.2 / 349.0 ms | 19.6 / 20.0 ms |
| Dispatch to next animation callback after completion, p50 | 346.2 ms | 33.3 ms |

The browser experiments run only in the [test harness](benchmark/turbo/candidate.cjs). Skipping a frame clone shifted median insertion from 18.5 to 18.0 ms. Reducing fragment clones from 200 to 100 increased median DOM time from 35.0 to 36.4 ms. Indexing permanent IDs reduced synchronous dispatch from 2.6 to 0.9 ms. In a separate run, scanning existing children directly cut 100-action DOM p50 / p95 from 34.5 / 35.6 to 26.9 / 27.4 ms. Chromium and WebKit passed the selected lifecycle checks. Firefox could not launch in the test environment.

</details>

### Broadcasts

One publication already shares its render across subscribers. The [broadcast benchmark](docs/turbo-broadcast.md) modeled 128 recipients with eight authorized outputs. The largest savings came from reducing redundant application calls. The test adapters exclude actual socket delivery and external queue latency.

<details>
<summary>Rendering, job execution and publication costs for five strategies</summary>

| Strategy | Renders | Jobs | Publications | Adapter bytes | Rails p50 / p95 (ms) | FastErb p50 / p95 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Per recipient | 128 | 0 | 128 | 30,272 | 8.15 / 8.95 | 8.34 / 9.00 |
| Reuse HTML on private streams | 8 | 0 | 128 | 30,272 | 2.11 / 2.66 | 2.22 / 2.75 |
| Per audience | 8 | 0 | 8 | 1,892 | 0.55 / 0.88 | 0.52 / 0.73 |
| Job per recipient | 128 | 128 | 128 | 30,272 | 28.63 / 30.35 | 29.36 / 31.78 |
| Job per audience | 8 | 8 | 8 | 1,892 | 1.80 / 2.46 | 1.79 / 2.34 |

The first update represented 30,272 bytes across recipients in every strategy. Ten deferred refreshes with the same stream and request ID produced one 91-byte publication. An eligible browser may still initiate a full visit.

</details>

## Installation

FastErb requires Ruby 3.2 or later and Rails 8.1.x. The reference environment uses Rails 8.1.2, turbo-rails 2.0.23, and I18n 1.14.8. Eligibility depends on the available APIs. Review the [compatibility notes](docs/architecture.md#compatibility-and-rollout) before deploying.

For the 0.3.3 build, use a checkout containing this version. Bundler builds the native extension for a Git dependency. For a local path, run `bundle exec rake compile` in the checkout first.

```ruby
gem "fast_erb", path: "/absolute/path/to/fast_erb"
```

Run `bundle install` and restart the application. For the native extension, build with CRuby headers, a C compiler, and Make. Ruby optimizations can run without the extension. Rebuild when changing Ruby versions or CPU architectures.

FastErb activates when Rails loads Action View with code reloading disabled and the default Erubi implementation in place. A typical development environment has reloading enabled. To inspect a production-like environment, render a page and run the following in a Rails console for that environment.

```ruby
ActionView::Base
FastErb.integration_status
# Reports hook availability. Individual calls can still fall back to Rails.
ActionView::Template::Handlers::ERB.erb_implementation.name
# => "FastErb::Compiler" when active

defined?(FastErb::Buffer) && FastErb::Buffer.native?
# => true when native buffer writes are active
```

### Controls and rollback

Set these variables before boot and restart all application processes after changing them.

| Environment variable | Effect |
| --- | --- |
| `FAST_ERB_DISABLE=1` | Skip FastErb initialization entirely. |
| `FAST_ERB_DISABLE_NATIVE=1` | Keep Ruby optimizations and skip native buffer, tag, link, route, currency, and attribute code. |
| `FAST_ERB_DISABLE_ATTRIBUTES=1` | Disable only native Active Record attribute reads. |

**Deployment scope.** FastErb changes framework methods inside the application process. Route generation and Active Record reads can also change outside views. Run your application tests with FastErb enabled and disabled, including any custom helpers, serializers, or instrumentation.

## Development

```sh
git clone https://github.com/archan0621/fast_erb.git
cd fast_erb
bundle install
bundle exec rake compile test
FAST_ERB_DISABLE_NATIVE=1 bundle exec rake test
```

Use the same Ruby version for compilation and execution. To build a standalone package, run `gem build fast_erb.gemspec`.

Run the list suite with each backend and smoke-test the other workloads.

```sh
REPORT=/tmp/helpers.json bundle exec ruby benchmark/helpers/run.rb
FAST_ERB_DISABLE_NATIVE=1 REPORT=/tmp/helpers-ruby.json bundle exec ruby benchmark/helpers/run.rb
ROWS=8400 SAMPLES=30 bundle exec ruby benchmark/run.rb --check
ROWS=10500 SAMPLES=30 bundle exec ruby benchmark/run.rb --check
REPORT=/tmp/lists.json bundle exec ruby benchmark/lists/run.rb
FAST_ERB_DISABLE_NATIVE=1 REPORT=/tmp/ruby.json bundle exec ruby benchmark/lists/run.rb
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb --suite
CASES=priced,priced_inline ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb --suite
SAMPLES=3 bundle exec ruby benchmark/production/run.rb
```

See the [benchmark protocol](docs/benchmarks.md#reproduce-the-run) for full-size measurements and latency checks.
