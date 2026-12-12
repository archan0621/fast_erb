# frozen_string_literal: true

require_relative "app"
require "digest"
require "json"

SAMPLES = Integer(ENV.fetch("SAMPLES", 30))
WARMUPS = Integer(ENV.fetch("WARMUPS", 3))
raise "invalid sample count" unless SAMPLES.positive? && WARMUPS >= 0

# Keep counters request-local even when Rack dispatches multiple requests at once.
ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
  stats = Thread.current[:orders_stats]
  stats[:queries] += 1 if stats && !event.payload[:cached] && event.payload[:sql].match?(/\ASELECT .* FROM "(orders|customers|tenants)"/i)
end
ActiveSupport::Notifications.subscribe("cache_read.active_support") do |event|
  stats = Thread.current[:orders_stats]
  stats[:hits] += 1 if stats && event.payload[:hit]
end
ActiveSupport::Notifications.subscribe("cache_read_multi.active_support") do |event|
  stats = Thread.current[:orders_stats]
  stats[:hits] += event.payload.fetch(:hits).length if stats
end
ActiveSupport::Notifications.subscribe("process_action.action_controller") do |event|
  Thread.current[:orders_stats][:view_ms] = event.payload.fetch(:view_runtime)
end

def verify!(response, actor, format, page, changed_cents)
  body = response.body
  raise "HTTP #{response.status}" unless response.status == 200
  case format
  when :stream
    raise "missing stream" unless response.content_type.start_with?("text/vnd.turbo-stream.html") &&
                                  body.start_with?('<turbo-stream action="update" target="orders"><template>')
  when :frame
    raise "bad frame" unless body.include?('<turbo-frame id="orders">') && !body.include?("<!DOCTYPE")
    body = body.sub(/(<meta name="csrf-token" content=")[\w-]{86}(" \/>)/, '\1TOKEN\2')
    raise "frame token missing" unless body.include?('name="csrf-token" content="TOKEN"')
  when :html
    raise "missing layout" unless body.start_with?("<!DOCTYPE html>")
  end

  first = (actor.tenant * 2 + page - 1) * PAGE_SIZE + 1
  ids = (first...(first + PAGE_SIZE)).to_a
  expected = ids.map { |id| [id.to_s, (id == PAGE_SIZE + 1 ? changed_cents : id * 105).to_s] }
  raise "wrong page or stale price" unless body.scan(/<article id="order_(\d+)" data-cents="(\d+)">/) == expected
  label = actor.locale == :en ? "Order" : "주문"
  raise "locale mismatch" unless body.scan(/<h2>(.*?)<\/h2>/).flatten == ids.map { |id| "#{label} ##{id}" }
  raise "customer mismatch" unless body.scan(/Customer &lt;(\d+)&gt; &amp; Co/).flatten.map(&:to_i) == ids
  raise "route mismatch" unless body.scan(%r{href="/orders/(\d+)"}).flatten.map(&:to_i) == ids
  allowed = actor.role == :admin ? ids : []
  emails = allowed.map do |id|
    changed = id == PAGE_SIZE + 1 && changed_cents != id * 105
    "private-#{id}#{changed ? "-#{changed_cents}" : ""}@example.org"
  end
  raise "private field mismatch" unless body.scan(/private-[\d-]+@example.org/) == emails
  Digest::SHA256.hexdigest(body)
end

def request(kind, sample, actor, cents, format: :html, page: 2, cache: nil, hits: nil)
  headers = { "orders.actor" => actor, "orders.cache_mode" => cache, "orders.lazy" => kind == :n_plus_one,
              "HTTP_HOST" => "example.org", "HTTP_ACCEPT" => format == :stream ? "text/vnd.turbo-stream.html" : "text/html" }
  headers["HTTP_TURBO_FRAME"] = "orders" if format == :frame
  stats = Thread.current[:orders_stats] = { queries: 0, hits: 0 }
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
  response = Rack::MockRequest.new(Rails.application).get("http://example.org/orders?page=#{page}", headers)
  stats[:rack_ms] = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - start
  digest = verify!(response, actor, format, page, cents)
  expected = kind == :n_plus_one ? PAGE_SIZE + 1 : 2
  expected = stats[:hits] == 1 ? 1 : 3 if cache == :page
  raise "#{kind} expected #{expected} queries, got #{stats}" unless stats[:queries] == expected
  raise "#{kind} cache mismatch #{stats}" if hits && stats[:hits] != hits
  stats.merge(kind: kind, sample: sample, actor: actor.to_h, format: format, page: page,
              content_type: response.content_type, bytes: response.body.bytesize, digest: digest)
ensure
  Thread.current[:orders_stats] = nil
end

seed!
admin = Actor.new(0, :admin, :en)
viewer = Actor.new(1, :viewer, :ko)
records = []
cents = (PAGE_SIZE + 1) * 105
(-WARMUPS...SAMPLES).each do |i|
  records << request(:n_plus_one, i, admin, cents)
  records << request(:preloaded, i, admin, cents)
  Rails.cache.clear
  records << request(:cold, i, admin, cents, cache: :row, hits: 0)
  records << request(:warm, i, admin, cents, cache: :row, hits: PAGE_SIZE)
  records << request(:bulk_cold, i, admin, cents, cache: :bulk, hits: 0)
  records << request(:bulk_warm, i, admin, cents, cache: :bulk, hits: PAGE_SIZE)
  records << request(:page_cold, i, admin, cents, cache: :page, hits: 0)
  records << request(:page_warm, i, admin, cents, cache: :page, hits: 1)
  raise "preload or cache changed the page" unless records.last(8).map { |r| r[:digest] }.uniq.one?
  cents += 1
  Tenant.revise_order!(PAGE_SIZE + 1, cents, Time.utc(2025) + WARMUPS + i + 1)
  records << request(:invalidated, i, admin, cents, cache: :row, hits: PAGE_SIZE - 1)
  records << request(:bulk_changed, i, admin, cents, cache: :bulk, hits: PAGE_SIZE - 1)
  records << request(:page_changed, i, admin, cents, cache: :page, hits: 0)
  records << request(:fresh, i, admin, cents)
  raise "invalidated cache mismatch" unless records.last(4).map { |r| r[:digest] }.uniq.one?
  records << request(:frame, i, viewer, cents, format: :frame, page: 1)
  records << request(:stream, i, admin, cents, format: :stream)
end

# Rotate actors on each thread to catch state retained by that thread.
# The cached and uncached batches must return the same responses.
def concurrent_requests(actors, cents, kind, cache: nil)
  ready = Queue.new
  go = Queue.new
  threads = actors.each_index.map do |n|
    Thread.new do
      ready << true
      go.pop
      (-WARMUPS...SAMPLES).map do |i|
        actor = actors[(i + n) % actors.size]
        format = %i[html frame stream][(i + n) % 3]
        request(kind, i, actor, cents, format: format, cache: cache)
      end
    end
  end
  threads.size.times { ready.pop }
  threads.size.times { go << true }
  threads.flat_map(&:value)
end

actors = [admin, Actor.new(0, :viewer, :en), Actor.new(0, :admin, :ko), viewer]
Rails.cache.clear
uncached = concurrent_requests(actors, cents, :concurrent)
records.concat(uncached)
{ shared_cache: :row, shared_bulk: :bulk, shared_page: :page }.each do |kind, cache|
  cached = concurrent_requests(actors, cents, kind, cache: cache)
  raise "shared cache changed the response" unless uncached.zip(cached).all? { |a, b| a[:digest] == b[:digest] }
  records.concat(cached)
end

puts JSON.generate(ruby: RUBY_DESCRIPTION, rails: Rails.version, turbo: Gem.loaded_specs["turbo-rails"].version.to_s,
                   native: !!(defined?(FastErb::Buffer) && FastErb::Buffer.native?),
                   compiler: ActionView::Template::Handlers::ERB.erb_implementation.name, page_size: PAGE_SIZE,
                   samples: SAMPLES, warmups: WARMUPS, threads: actors.size, records: records)
