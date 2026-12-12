# FastErb

FastErb is an experimental Ruby gem for Rails 8.1 applications that spend a large share of request time rendering ERB. It speeds up repeated partials, HTML escaping, view helpers, and Turbo responses. Existing templates keep their normal Rails syntax.

[Installation](#installation) · [How it works](docs/architecture.md) · [Benchmark report](docs/benchmarks.md) · [Development](#development)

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

Median Rails view time for 8,400 rows on CRuby 3.2.2, Rails 8.1.2, and macOS arm64, with the native extension enabled.

| Workload | Stock Rails | FastErb | Speedup |
| --- | ---: | ---: | ---: |
| Nested partials, HTML | 280.39 ms | 9.06 ms | 30.93× |
| Nested partials, Turbo Frame | 282.25 ms | 10.15 ms | 27.81× |
| Nested partials, Turbo Stream | 282.53 ms | 9.12 ms | 30.99× |
| Inline ERB with links and currency | 263.62 ms | 17.77 ms | 14.84× |
| Inline ERB with plain fields | 11.98 ms | 5.42 ms | 2.21× |
| Active Record relation with nested partials | 328.61 ms | 20.42 ms | 16.10× |

These are synthetic, warmed measurements from a single machine. The benchmark excludes database loading, networking, and browser rendering. The [full report](docs/benchmarks.md) covers all 22 workloads, response comparisons, tail latency, and commands to reproduce the results.

## Installation

FastErb 0.2.0 requires Ruby 3.2 or later and Rails 8.1.x. The reference environment uses Rails 8.1.2, turbo-rails 2.0.23, and I18n 1.14.8. Some optimizations check exact dependency versions. Review the [compatibility notes](docs/architecture.md#compatibility-and-rollout) before deploying.

Add the tagged source to your application's Gemfile.

```ruby
gem "fast_erb", git: "https://github.com/archan0621/fast_erb.git", tag: "v0.2.0"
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
| `FAST_ERB_DISABLE_NATIVE=1` | Keep Ruby optimizations and skip native buffer, tag, link, and attribute code. |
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

For a quick response comparison using small inputs, run both benchmark workers.

```sh
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb
ROWS=200 SAMPLES=3 bundle exec ruby benchmark/run.rb --suite
```

See the [benchmark protocol](docs/benchmarks.md#reproduce-the-run) for full-size measurements and latency checks.
