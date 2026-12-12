# frozen_string_literal: true

require_relative "app"
require "json"
require "digest"

count = Integer(ENV.fetch("ROWS", "8400"))
samples = Integer(ENV.fetch("SAMPLES", "30"))
warmups = Integer(ENV.fetch("WARMUPS", "3"))
abort "expected positive rows and samples" unless count.positive? && samples.positive? && warmups >= 0

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
end

# Rails reports view_runtime around controller rendering, including layout.
view_ms = nil
ActiveSupport::Notifications.subscribe("process_action.action_controller") do |event|
  view_ms = event.payload.fetch(:view_runtime)
end

records = []
kinds = Workload::HEADERS.keys
(-warmups...samples).each do |i|
  # New data for every iteration. Neither input creation nor hashing is timed.
  revision = i + warmups
  UsersController.rows = Workload.users(count, revision)
  kinds.rotate(revision).each do |kind|
    view_ms = nil
    allocations = GC.stat(:total_allocated_objects)
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond)
    started = clock
    response = Workload.request(kind)
    elapsed = clock - started
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond) - cpu
    allocations = GC.stat(:total_allocated_objects) - allocations

    body = response.body
    raise "bad #{kind} response" unless response.status == 200 && view_ms&.positive?
    raise "incomplete output" unless body.scan('<tr id="user_').length == count &&
                                     body.include?(%Q(id="user_#{(revision + 1) * count}"))
    case kind
    when :html
      raise "missing layout" unless body.start_with?("<!DOCTYPE html>") && body.include?('<turbo-frame id="users">')
    when :frame
      raise "missing frame" unless body.include?('<turbo-frame id="users">') && !body.include?("<!DOCTYPE")
      # Only the random, masked token differs across processes/requests.
      body = body.sub(/(<meta name="csrf-token" content=")[\w-]{86}(" \/>)/, '\1TOKEN\2')
      raise "missing CSRF token" unless body.include?('name="csrf-token" content="TOKEN"')
    when :stream
      raise "missing stream" unless response.content_type.start_with?("text/vnd.turbo-stream.html") &&
                                    body.start_with?('<turbo-stream action="update" target="users"><template>')
    end
    records << { kind: kind, sample: i, view_ms: view_ms, rack_ms: elapsed, cpu_ms: cpu,
                 objects: allocations, bytes: response.body.bytesize, content_type: response.content_type,
                 digest: Digest::SHA256.hexdigest(body) }
  end
end

puts JSON.generate(ruby: RUBY_DESCRIPTION, rails: Rails.version, turbo: Gem.loaded_specs["turbo-rails"].version.to_s,
                   native: !!(defined?(FastErb::Buffer) && FastErb::Buffer.native?),
                   yjit: !!(defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?), rows: count, warmups: warmups,
                   samples: samples, compiler: ActionView::Template::Handlers::ERB.erb_implementation.name,
                   records: records)
