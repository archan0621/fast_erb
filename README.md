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

## Measured performance

### Turbo Frames and Streams

In a simulated catch-up after reconnect, sending 1,200 new rows in one append reduced median dispatch-to-DOM time from **333.2 ms to 19.6 ms** on stock Turbo in Chromium. All incoming IDs were unique. The next animation callback came at 33.3 ms. The [Turbo audit](docs/turbo-audit.md) separates Rails time, payload size, DOM work and lifecycle events, and explains when combining actions changes behavior. The [broadcast guide](docs/turbo-broadcast.md) covers sharing authorized output across recipients.

### Paginated order list

For a 50-order page with preloaded customers, median in-process Rack time fell from **4.60 ms to 2.09 ms**. With four threads serving different tenants, roles, locales, and Turbo formats, p95 fell from 40.12 ms to 22.48 ms. These figures include SQL and model loading.

Caching each row separately increased FastErb p95 to 39.29 ms under concurrency. A single list fragment with explicit invalidation reached 8.84 ms. The [production workload guide](docs/production.md) shows how the application controls preloading and cache keys, which outputs can be shared, and when to skip caching.

### Large lists

Median Rails view time for 8,400 rows on CRuby 3.2.2, Rails 8.1.2, and macOS arm64, with the native extension enabled.

| Workload | Stock Rails | FastErb | Speedup |
| --- | ---: | ---: | ---: |
| Nested partials, HTML | 290.54 ms | 8.89 ms | 32.70× |
| Nested partials, Turbo Frame | 288.67 ms | 9.88 ms | 29.22× |
| Nested partials, Turbo Stream | 290.69 ms | 9.06 ms | 32.08× |
| Named routes, Turbo links and currency | 422.94 ms | 21.22 ms | 19.93× |
| Same priced rows, inline ERB | 296.12 ms | 20.77 ms | 14.26× |
| Inline ERB with plain fields | 12.38 ms | 5.46 ms | 2.27× |
| Active Record with nested partials | 325.97 ms | 20.19 ms | 16.14× |

These are synthetic, warmed measurements from a single machine. The large-list benchmark excludes database loading. Both suites exclude networking and browser rendering. The [full report](docs/benchmarks.md) covers all 24 rendering cases, including a separate environment where p95 exceeded 30 ms.

## Installation

FastErb 0.3.0 requires Ruby 3.2 or later and Rails 8.1.x. The reference environment uses Rails 8.1.2, turbo-rails 2.0.23, and I18n 1.14.8. Some optimizations check exact dependency versions. Review the [compatibility notes](docs/architecture.md#compatibility-and-rollout) before deploying.

Add the tagged source to your application's Gemfile.

```ruby
gem "fast_erb", git: "https://github.com/archan0621/fast_erb.git", tag: "v0.3.0"
```

Run `bundle install` and restart the application. For the native extension, build with CRuby headers, a C compiler, and Make. Ruby optimizations can run without the extension. Rebuild when changing Ruby versions or CPU architectures.

FastErb activates when Rails loads Action View with code reloading disabled and the default Erubi implementation in place. A typical development environment has reloading enabled. To inspect a production-like environment, render a page and run the following in a Rails console for that environment.

```ruby
ActionView::Base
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

For a local checkout, compile with the same Ruby used by the application, then use `gem "fast_erb", path: "/absolute/path/to/fast_erb"` in its Gemfile. To build a standalone package, run `gem build fast_erb.gemspec`.

For a quick response comparison using small inputs, run the benchmark groups.

```sh
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb --suite
CASES=priced,priced_inline ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb --suite
SAMPLES=3 bundle exec ruby benchmark/production/run.rb
```

See the [benchmark protocol](docs/benchmarks.md#reproduce-the-run) for full-size measurements and latency checks.
