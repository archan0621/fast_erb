# frozen_string_literal: true

require "json"
require "rbconfig"
require "digest"
if ARGV.first != "worker"
  results = %w[0 1].map do |enabled|
    data = IO.popen({"FAST_ERB" => enabled}, [RbConfig.ruby, __FILE__, "worker"], &:read)
    abort "worker failed" unless $?.success?
    JSON.parse(data)
  end
  abort "incorrect engines" unless results.map { |r| r["compiler"] == "FastErb::Compiler" } == [false,true]
  pairs = results.map { |r| r["records"].map { |s| s.values_at("kind","count","i","type","digest") } }
  abort "response mismatch" unless pairs.first == pairs.last
  puts "#{pairs.first.size} matching responses, native=#{results.last["native"]}"
  puts "case rows engine view50 view95 Rack50 Rack95 objects50"
  results.each_with_index do |result, index|
    result["records"].reject { |s| s["i"].negative? }.group_by { |s| [s["kind"],s["count"]] }.sort.each do |key, samples|
      pct = ->(field,p) { samples.map { |s| s[field] }.sort.fetch((samples.size*p).ceil-1).round(3) }
      puts [*key, %w[Rails FastErb][index], *%w[view rack].flat_map { |field| [pct[field,0.5],pct[field,0.95]] },pct["objects",0.5]].join(" ")
    end
  end
  File.write(ENV["REPORT"], JSON.generate(results)) if ENV["REPORT"]
  exit
end

require_relative "../app"
Entry = Data.define(:id,:name,:label,:image,:open)
class EntriesController < ApplicationController
  prepend_view_path File.join(__dir__, "views")
  class_attribute :entries
  def show
    @kind = params.fetch(:kind)
    @result = { entries: entries }
    render :show, locals: { payload: @result, mode: @kind }
  end
end
Rails.application.routes.draw do
  get "/lists/:kind", to: "entries#show"
  get "/entries/:id", to: "entries#show", as: :entry
end
view = nil
ActiveSupport::Notifications.subscribe("process_action.action_controller") { |e| view = e.payload[:view_runtime] }
samples = Integer(ENV.fetch("SAMPLES",100))
raise unless samples.positive?
records = []
cases = %w[shorthand explicit append indexed].product([0,1,10,30])
(-8...samples).each do |i|
  cases.rotate(i).each do |kind,count|
    EntriesController.entries = Array.new(count) do |j|
      id = (i+10)*100+j
      Entry.new(id, "Item <#{id}> & \"Sample\"", "Alpha & Beta", "/photos/#{id}.jpg", id.even?)
    end
    env = {"HTTP_HOST"=>"example.org","HTTP_ACCEPT"=>kind == "append" ? "text/vnd.turbo-stream.html" : "text/html"}
    view = nil
    alloc = GC.stat(:total_allocated_objects)
    start = Process.clock_gettime(:CLOCK_MONOTONIC,:float_millisecond)
    response = Rack::MockRequest.new(Rails.application).get("http://example.org/lists/#{kind}", env)
    rack = Process.clock_gettime(:CLOCK_MONOTONIC,:float_millisecond)-start
    objects = GC.stat(:total_allocated_objects)-alloc
    html = response.body
    raise "invalid response" unless response.status == 200 && view && html.scan("<img ").size == count
    raise "order" unless html.scan(%r{/photos/(\d+)\.jpg}).flatten.map(&:to_i) == EntriesController.entries.map(&:id)
    raise "escaping" if count > 0 && (!html.include?("&lt;") || html.include?("Item <"))
    if kind == "append"
      raise "actions" unless html.scan(/<turbo-stream action="(\w+)" target="(\w+)"/) == [%w[append entries],%w[replace more]]
    end
    records << {kind: kind,count: count,i: i,view: view,rack: rack,objects: objects,type: response.content_type,digest: Digest::SHA256.hexdigest(html)}
  end
end
puts JSON.generate(compiler: ActionView::Template::Handlers::ERB.erb_implementation.name,
  native: !!(defined?(FastErb::Buffer) && FastErb::Buffer.native?),ruby: RUBY_DESCRIPTION,rails: Rails.version,records: records)
