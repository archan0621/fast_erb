# frozen_string_literal: true

require "rails"
require "active_job/railtie"
require "action_cable/engine"
require_relative "../app"
require "tmpdir"
require "json"

ActionCable.server.config.cable = { "adapter" => "test" }
CABLE = ActionCable.server.pubsub
ActiveJob::Base.queue_adapter = :test
JOBS = ActiveJob::Base.queue_adapter
JOBS.perform_enqueued_jobs = true
CHANNEL = Turbo::StreamsChannel

# Model pre-authorized memberships. No network connections or actual subscribers.
PER_GROUP = Integer(ENV.fetch("PER_GROUP", 16))
SAMPLES = Integer(ENV.fetch("SAMPLES", 30))
raise "counts must be positive" unless PER_GROUP.positive? && SAMPLES.positive?
GROUPS = %w[north south].product(%w[staff viewer], %w[en ko]).to_h do |parts|
  stream = ["orders", *parts].join(":")
  [stream, Array.new(PER_GROUP) { |i| "#{stream}:private:#{i}" }]
end
MODES = %i[private reuse_html shared private_jobs shared_jobs].freeze
ActiveSupport::Notifications.subscribe("render_template.action_view") { Thread.current[:renders] += 1 }

def publish(mode, revision)
  GROUPS.each do |stream, recipients|
    _, tenant, role, locale = stream.split(":")
    options = { template: "ticket", layout: false, locals: { tenant: tenant, role: role, revision: revision } }
    I18n.with_locale(locale) do
      case mode
      when :private
        recipients.each { |id| CHANNEL.broadcast_replace_to(id, target: "ticket", **options) }
      when :reuse_html
        html = ApplicationController.render(formats: [:html], **options)
        recipients.each { |id| CHANNEL.broadcast_replace_to(id, target: "ticket", html: html) }
      when :shared
        CHANNEL.broadcast_replace_to(stream, target: "ticket", **options)
      when :private_jobs
        recipients.each { |id| CHANNEL.broadcast_replace_later_to(id, target: "ticket", **options) }
      when :shared_jobs
        CHANNEL.broadcast_replace_later_to(stream, target: "ticket", **options)
      end
    end
  end
end

def measure(mode, revision)
  CABLE.clear
  JOBS.performed_jobs.clear
  Thread.current[:renders] = 0
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
  publish(mode, revision)
  ms = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - started

  # Expand captured publications into the modeled recipient list outside timing.
  shared = %i[shared shared_jobs].include?(mode)
  deliveries = {}
  messages = []
  GROUPS.each do |stream, recipients|
    _, tenant, role, locale = stream.split(":")
    ([stream] + recipients).each do |name|
      payloads = CABLE.broadcasts(name)
      raise "unexpected publication on #{name}" unless payloads.size == ((name == stream) == shared ? 1 : 0)
      next if payloads.empty?
      payload = payloads.first
      messages << payload
      body = JSON.parse(payload)
      raise "wrong stream" unless body.include?('action="replace" target="ticket"')
      raise "wrong audience" unless body.include?("#{tenant}/#{locale}/#{revision} &amp; Co")
      raise "role mismatch" unless body.include?("staff-only") == (role == "staff")
      (shared ? recipients : [name]).each { |id| deliveries[id] = payload }
    end
  end
  renders = Thread.current[:renders]
  jobs = JOBS.performed_jobs.size
  raise "incorrect render count" unless renders == GROUPS.size * (%i[private private_jobs].include?(mode) ? PER_GROUP : 1)
  raise "incorrect job count" unless jobs == (%i[private_jobs shared_jobs].include?(mode) ? messages.size : 0)
  stats = { mode: mode, sample: revision, ms: ms, renders: renders, jobs: jobs, messages: messages.size,
            adapter_bytes: messages.sum(&:bytesize), modeled_bytes: deliveries.values.sum(&:bytesize) }
  [stats, deliveries]
end

I18n.available_locales = %i[en ko]
records = []
Dir.mktmpdir do |dir|
  File.write(File.join(dir, "ticket.html.erb"), <<~ERB)
    <article id="ticket"><%= tenant %>/<%= I18n.locale %>/<%= revision %> <%= "& Co" %>
      <% if role == "staff" %><small>staff-only</small><% end %>
    </article>
  ERB
  ApplicationController.prepend_view_path(dir)
  (-3...SAMPLES).each do |revision|
    expected = nil
    MODES.rotate(revision).each do |mode|
      stats, deliveries = measure(mode, revision)
      expected ||= deliveries
      raise "payloads differ for #{mode}" unless expected == deliveries
      records << stats
    end
  end
end

# Exercise the real debouncer separately from the rendering timings.
CABLE.clear
JOBS.performed_jobs.clear
stream = GROUPS.keys.first
debouncer = CHANNEL.refresh_debouncer_for(stream, request_id: "batch")
10.times { CHANNEL.broadcast_refresh_later_to(stream, request_id: "batch") }
debouncer.wait
refresh = CABLE.broadcasts(stream)
raise "refresh did not coalesce" unless refresh.size == 1 && JOBS.performed_jobs.size == 1 &&
  JSON.parse(refresh.first).include?('request-id="batch" action="refresh"')

report = { ruby: RUBY_DESCRIPTION, rails: Rails.version, turbo: Gem.loaded_specs.fetch("turbo-rails").version.to_s,
           compiler: ActionView::Template::Handlers::ERB.erb_implementation.name, per_group: PER_GROUP,
           groups: GROUPS.size, samples: SAMPLES, refresh_bytes: refresh.first.bytesize, records: records }
File.write(ENV["REPORT"], JSON.pretty_generate(report) + "\n") if ENV["REPORT"]
puts report.except(:records)
puts "mode            renders  jobs  messages  adapter bytes  modeled bytes   p50 ms   p95 ms"
MODES.each do |mode|
  rows = records.select { |r| r[:mode] == mode && r[:sample] >= 0 }
  times = rows.map { |r| r[:ms] }.sort
  percentiles = [0.5, 0.95].map { |p| times[(times.size * p).ceil - 1] }
  printf "%-15s %7d %5d %9d %14d %14d %8.2f %8.2f\n", mode,
         *rows.first.values_at(:renders, :jobs, :messages, :adapter_bytes, :modeled_bytes), *percentiles
end
