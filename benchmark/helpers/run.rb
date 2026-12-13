# frozen_string_literal: true

require "json"
require "digest"
require "tmpdir"
require "rbconfig"

unless ARGV.first == "worker"
  runs = %w[0 1].map do |enabled|
    out = IO.popen({ "FAST_ERB" => enabled }, [RbConfig.ruby, __FILE__, "worker"], &:read)
    abort "worker failed" unless $?.success?
    JSON.parse(out, symbolize_names: true)
  end
  abort "compiler mismatch" unless runs.map { |r| r[:compiler] == "FastErb::Compiler" } == [false, true]
  pairs = runs.map { |r| r[:records].map { |s| s.values_at(:kind, :count, :sample, :digest) } }
  abort "output mismatch" unless pairs.first == pairs.last
  puts "#{pairs.first.size} identical render pairs. Native = #{runs.last[:native]}"
  puts "engine case rows view50 view95 objects50"
  runs.each do |result|
    measured = result[:records].reject { |s| s[:sample].negative? }
    measured.group_by { |s| s.values_at(:kind, :count) }.sort.each do |key, samples|
      pct = ->(field, p) { samples.map { |s| s[field] }.sort.fetch((samples.size * p).ceil - 1).round(3) }
      puts [result[:compiler], *key, pct[:ms, 0.5], pct[:ms, 0.95], pct[:objects, 0.5]].join(" ")
    end
  end
  File.write(ENV["REPORT"], JSON.generate(runs)) if ENV["REPORT"]
  exit
end

require_relative "../app"

# Generate matching templates from independent link and image choices.
# Direct HTML is only an output control for these known root-relative URLs.
def templates
  link = '<%= link_to item[:url], class: "preview", data: { turbo_frame: "_top" } do %>'
  anchor = '<a class="preview" data-turbo-frame="_top" href="<%= item[:url] %>">'
  image = '<%= image_tag item[:src], class: "icon", width: 96, height: 72, loading: "lazy" %>'
  img = '<img class="icon" width="96" height="72" loading="lazy" src="<%= item[:src] %>" />'
  both = link + image + "<% end %>"
  body = ->(markup) { '<div class="<%= style %>">' + markup + '</div>' }
  loop_body = ->(markup) { '<% data[:items].each do |item| %>' + markup + '<% end %>' }
  call = '<%= render partial: "items/item", locals: { item: item, style: style, scale: 2, unit: :px } %>'
  {
    "_item" => body.call(both),
    "literal" => loop_body.call(call.sub("style: style", 'style: "tile"')),
    "variable" => loop_body.call(call.sub(", scale: 2, unit: :px", "")),
    "inline" => loop_body.call(body.call(both)),
    "dynamic" => loop_body.call(body.call(both.sub('width: 96', 'width: item[:width]'))),
    "link" => loop_body.call(body.call(link + img + "<% end %>")),
    "image" => loop_body.call(body.call(anchor + image + "</a>")),
    "direct" => loop_body.call(body.call(anchor + img + "</a>"))
  }
end

samples = Integer(ENV.fetch("SAMPLES", 100))
sizes = ENV.fetch("SIZES", "1,30,100").split(",").map { |s| Integer(s) }.uniq
abort "invalid samples or sizes" unless samples.positive? && !sizes.empty? && sizes.min >= 0
records = []
Dir.mktmpdir do |dir|
  Dir.mkdir(File.join(dir, "items"))
  sources = templates
  sources.each { |name, source| File.write(File.join(dir, "items", "#{name}.html.erb"), source) }
  view = UsersController.new.view_context
  view.lookup_context.prepend_view_paths([dir])
  cases = sources.keys.reject { |key| key.start_with?("_") }
  (-10...samples).each do |sample|
    sizes.rotate(sample).each do |count|
      rows = Array.new(count) do |j|
        id = (sample + 11) * (sizes.max + 1) + j
        { url: "/items/#{id}?a=1&b=2", src: "/thumb/#{id}.png?a=3&b=4", width: 96 }
      end
      locals = { data: { items: rows }, style: "tile" }
      reference = nil
      cases.rotate(sample).each do |kind|
        path = "items/#{kind}"
        start = GC.stat(:total_allocated_objects)
        t = Process.clock_gettime(:CLOCK_MONOTONIC, :float_millisecond)
        html = view.render(template: path, locals: locals, formats: [:html])
        ms = Process.clock_gettime(:CLOCK_MONOTONIC, :float_millisecond) - t
        objects = GC.stat(:total_allocated_objects) - start
        reference ||= html
        raise "markup mismatch in #{kind}" unless html == reference
        raise "row order" unless html.scan(%r{/thumb/(\d+)\.png}).flatten == rows.map { |r| r[:src][/\d+/] }
        raise "escaping" unless html.scan("&amp;").size == 2 * count
        records << { kind: kind, count: count, sample: sample, ms: ms, objects: objects,
                     digest: Digest::SHA256.hexdigest(html) }
      end
    end
  end
end
puts JSON.generate(compiler: ActionView::Template::Handlers::ERB.erb_implementation.name,
                   native: !!(defined?(FastErb::Buffer) && FastErb::Buffer.native?),
                   ruby: RUBY_DESCRIPTION, rails: Rails.version, samples: samples, warmups: 10,
                   version: Gem.loaded_specs.fetch("fast_erb").version.to_s, records: records)
