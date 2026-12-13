# How FastErb works

[README](../README.md) · [Benchmark report](benchmarks.md)

FastErb changes how a Rails process executes selected rendering operations. It leaves the application's ERB files, controllers, and models in place. Each optimization has its own eligibility checks, so the same request can use both FastErb and the original Rails methods.

## Following a row through the renderer

The benchmark [list](../benchmark/views/users/_list.html.erb) renders a [row](../benchmark/views/users/_user.html.erb) with five cell partials. Rails already caches compiled templates. Even with a warm cache, each ordinary render still has to dispatch the render call, resolve the template, prepare locals, and return the rendered content.

1. **Recognize the loop.** The [compiler](../lib/fast_erb/compiler.rb) observes Erubi tokens. It recognizes a simple `each` block containing literal text and one `render` expression with a literal path and a single local. It emits the original loop alongside a call to the optimized renderer.
2. **Check the context.** The [renderer](../lib/fast_erb/renderer.rb) checks the collection, output encoding, template caching, view resolvers, renderer methods, and notification listeners. A standard Active Record relation loads through `records`, preserving preloading and avoiding a separate existence query.
3. **Bind the templates.** The [partial compiler](../lib/fast_erb/partial.rb) stores a program on the Rails template. It resolves nested partials again for each loop so the next render can pick up changes in locale, variant, or view paths. It limits nested resolution depth and accepts a small set of expressions. The [helper parser](../lib/fast_erb/helper_call.rb) uses Ripper to check the arguments of supported link and number helpers.
4. **Write each row.** Eligible partials write into the parent buffer. If a field read raises a standard exception, FastErb rolls back the unfinished row and propagates the error through Rails' template error handling. It does not retry the getter.
5. **Handle other templates.** For an eligible loop with more complex partial code, FastErb can reuse Rails' compiled template method through `_run` with separate locals and a fresh buffer. When the loop itself is ineligible, the original Erubi loop runs.

The [multi-local path](../README.md#small-lists) keeps the original Ruby iterator and reuses a resolved Rails template for supported calls with multiple locals. It supports collections read from a hash entry. The [argument parser](../lib/fast_erb/named_partial.rb) keeps simple literal tokens in the per-row call so mutable strings follow Ruby’s normal allocation rules.

Collection rendering has a separate entry point. FastErb retains the Rails collection iterator and rendered-template objects. Layouts, cached collections, explicit collection locals, or references to implicit iteration variables can prevent this optimization.

## Combining helpers

The [priced row](../benchmark/views/users/_priced_user.html.erb) combines `link_to`, `user_path`, and `number_to_currency`. The parser recognizes a named route called with the row or a field, and division by a numeric literal. Rails still dispatches the route on the current view and Ruby still performs the division. An overridden route helper prevents partial inlining.

FastErb can move literal string attributes such as `data: { turbo_frame: "_top" }` outside a loop. A compiled partial retains frozen literal options. Inline ERB builds them once per template invocation. Dynamic attributes and interpolated strings still evaluate for every row.

The [native route helper](../ext/fast_erb/paths.h) handles simple integer paths when the stock request context and defaults match. Mounted paths and custom options stay with Rails. The [currency writer](../ext/fast_erb/numbers.h) formats bounded positive amounts and zero when converting through integer cents reproduces the original float. Values needing rounding follow the decimal conversion path. SQL decimal values with scale at most two can be formatted directly for supported layouts.

## Work that also occurs without partials

| Component | Optimized case | When Rails takes over |
| --- | --- | --- |
| [Output buffer](../ext/fast_erb/native.c) | Escape ordinary UTF-8 strings and append small integers directly. ARM64 builds can scan long strings with NEON. | Custom conversions, other encodings, and unsupported buffer types. |
| [Tags and links](../lib/fast_erb/tags.rb) | Write supported attributes and integer dimensions directly. For block links with a plain string URL, prepare keys before Rails captures the block. | Custom builders, unsupported keys and nonstandard URL handling. |
| [Image calls](../lib/fast_erb/image_call.rb) | Compile fixed attributes once. The [runtime](../lib/fast_erb/images.rb) resolves the current source and applies live defaults. | Dynamic options, unsupported source expressions and helper overrides. |
| [Routes](../lib/fast_erb/paths.rb) | Reuse the literal prefix before a single terminal parameter. Numeric IDs can skip segment escaping. | Other route shapes use the original formatter. Non-numeric values still use Rails' segment escaper. |
| [Numbers](../lib/fast_erb/numbers.rb) | Reuse verified, immutable formatting rules for common currency, precision, percentage, and delimiter calls. | Unsupported options, custom backends, unusual formats, and non-finite numbers. |
| [Dates](../lib/fast_erb/dates.rb) and [translations](../lib/fast_erb/translations.rb) | Use verified date formats and plain text entries from the current Simple backend. | HTML keys, interpolation, custom localization, or incompatible catalogs. |
| [Turbo](../lib/fast_erb/turbo_helpers.rb) | Build common frame and stream tags with string IDs and skip redundant format updates. | Model identifiers, custom options, and morph behavior follow Turbo's normal handling. |
| [Active Record](../ext/fast_erb/attributes.h) | Read indexed columns into the existing lazy attribute cache. Copy ordinary strings for the standard string type and call the type deserializer for other supported reads. | Missing columns, writes, materialized attributes, and unsupported result rows. |

### Escaping and mutable state

The [native buffer](../lib/fast_erb/buffer.rb) checks the stock Rails methods and safety behavior before installation. Its escaped writer handles ampersands, angle brackets, and both quote characters. Safe buffers retain the Rails distinction between trusted and untrusted content. Explicit raw ERB expressions retain their existing semantics. Application code remains responsible for the safety of values marked as HTML-safe.

A compiled program can live across requests. Output buffers, user records, and rendered strings belong to the current render. The [attribute tests](../test/attributes_test.rb) exercise mutable strings, in-place edits, dirty tracking, missing fields, aliases, and preloading. The [rendering tests](../test/fast_erb_test.rb) also exercise parallel rendering and template errors.

## Compatibility and rollout

The [Railtie](../lib/fast_erb.rb) installs the compiler and prepends modules to framework classes when Action View loads. FastErb uses private Rails APIs. The dependency range accepted by Bundler is wider than the combinations measured here.

| Integration | Reference version | Scope |
| --- | --- | --- |
| CRuby | 3.2.2 on macOS arm64 | Native code requires a compatible build. Ruby-only operation is tested separately. |
| Rails | 8.1.2 and 8.1.3 | Template and route signatures, method owners and an isolated attribute layout probe. |
| turbo-rails | 2.0.22 and 2.0.23 | Frame and stream helpers check method signatures separately. |
| I18n | 1.14.8 and 1.15.2 | Date and translation paths check the backend and method signatures. Number formatting also checks converter and catalog behavior. |

Partial event subscribers, annotated templates, custom resolvers, and renderer overrides can disable loop optimizations. Changing view paths, locale, or notification subscriptions inside an inlined field getter is unsupported. Method overrides installed after initialization may invalidate earlier checks.

Before rollout, compare representative HTML, Turbo Frame, and Turbo Stream responses with the gem disabled and enabled in separate processes. Include requests that exercise authorization, locale changes, custom types, and monitoring integrations. Compare allocation counts and tail latency under realistic traffic. If a mismatch appears, restart with `FAST_ERB_DISABLE=1` and isolate the smallest failing template or helper call.
