# frozen_string_literal: true

require_relative "../app"
require "digest"
require "zlib"
require "json"

Row = Data.define(:id, :name, :status)
COUNT = Integer(ENV.fetch("ROWS", 1000))
BATCH = Integer(ENV.fetch("BATCH", 100))
CHANGE = COUNT / 2 + 1
abort "positive sizes required" unless COUNT > 1 && BATCH.positive?

def rows(start, count)
  Array.new(count) { |n| Row.new(start + n, "주문 <#{start + n}> & Co", "open") }
end

# Immutable fixtures stand in for already authorized, preloaded rows. The
# single changed status and the appended rows form separate equivalence groups.
INITIAL = rows(1, COUNT).freeze
UPDATED = INITIAL.dup.tap { |a| a[CHANGE - 1] = a[CHANGE - 1].with(status: "paid") }.freeze
EXTRA = rows(COUNT + 1, BATCH).freeze
SIDEBAR = rows(COUNT + BATCH + 1, COUNT * 3).freeze

class BoardsController < ApplicationController
  prepend_view_path File.join(__dir__, "views")

  def show
    @kind = params.fetch(:kind)
    @change = CHANGE
    @extra = EXTRA
    @rows = @kind == "initial" ? INITIAL : UPDATED
    # Compare the same Frame request made to a view that always renders
    # its sidebar and one that limits work to the requested frame.
    @sidebar = SIDEBAR if @kind == "siblings" || turbo_frame_request_id != "board"
    render :show
  end
end
Rails.application.routes.draw { get "/boards/:kind", to: "boards#show" }
FRAMES = %w[initial siblings scoped].freeze
CASES = %w[siblings scoped update morph replace status individual batch].freeze
def request(kind)
  env = { "HTTP_HOST" => "example.org", "HTTP_ACCEPT" => "text/vnd.turbo-stream.html" }
  if FRAMES.include?(kind)
    env.merge!("HTTP_ACCEPT" => "text/html", "HTTP_TURBO_FRAME" => "board")
  end
  Rack::MockRequest.new(Rails.application).get("http://example.org/boards/#{kind}", env)
end

def normalized(response, kind)
  raise "HTTP #{response.status}" unless response.status == 200
  html = response.body
  if FRAMES.include?(kind)
    raise "frame" unless html.include?('<turbo-frame id="board">') && html.include?('name="board-version"')
    raise "siblings" unless html.include?("<aside>") == (kind == "siblings")
    html = html.sub(/(<meta name="csrf-token" content=")[\w-]{86}(" \/>)/, '\1TOKEN\2')
    raise "missing token" unless html.include?('name="csrf-token" content="TOKEN"')
  else
    raise "stream" unless response.content_type.start_with?("text/vnd.turbo-stream.html")
    raise "wrong action count" unless html.scan("<turbo-stream ").size == (kind == "individual" ? BATCH : 1)
  end
  html
end

if ARGV.include?("--bodies")
  # HTTP fixtures for a local browser run. Never persist session material.
  bodies = (CASES + ["initial"]).to_h { |kind| [kind, normalized(request(kind), kind)] }
  puts JSON.generate(rows: COUNT, batch: BATCH, change: CHANGE, bodies: bodies,
                     asset: File.join(Gem.loaded_specs.fetch("turbo-rails").full_gem_path, "app/assets/javascripts/turbo.js"))
  exit
end

samples = Integer(ENV.fetch("SAMPLES", 30))
warmups = Integer(ENV.fetch("WARMUPS", 3))
abort "bad sample count" unless samples.positive? && warmups >= 0
view = nil
ActiveSupport::Notifications.subscribe("process_action.action_controller") { |e| view = e.payload[:view_runtime] }
records = []
(-warmups...samples).each do |i|
  CASES.rotate(i).each do |kind|
    view = nil
    before = GC.stat(:total_allocated_objects)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
    response = request(kind)
    wall = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - start
    objects = GC.stat(:total_allocated_objects) - before
    html = normalized(response, kind)
    raise "missing timer" unless view&.positive?
    records << { kind: kind, sample: i, view_ms: view, rack_ms: wall, objects: objects,
                 bytes: response.body.bytesize, gzip: Zlib.gzip(response.body).bytesize,
                 type: response.content_type, digest: Digest::SHA256.hexdigest(html) }
  end
end
puts JSON.generate(rails: Rails.version, ruby: RUBY_DESCRIPTION, turbo_rails: Gem.loaded_specs["turbo-rails"].version.to_s,
                   compiler: ActionView::Template::Handlers::ERB.erb_implementation.name,
                   rows: COUNT, batch: BATCH, samples: samples, warmups: warmups, records: records)
