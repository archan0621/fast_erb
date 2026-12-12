# frozen_string_literal: true

require "json"
require "rbconfig"

def run(enabled)
  output = IO.popen({ "FAST_ERB" => enabled ? "1" : "0" }, [RbConfig.ruby, File.join(__dir__, "worker.rb")], &:read)
  abort "orders worker failed" unless $?.success?
  JSON.parse(output, symbolize_names: true)
end

def percentiles(records, metric)
  values = records.map { |r| r.fetch(metric) }.sort
  [0.50, 0.95].map { |fraction| values.fetch((values.size * fraction).ceil - 1) }
end

stock = run(false)
fast = run(true)
abort "compiler did not change" unless fast[:compiler] == "FastErb::Compiler" && stock[:compiler] != fast[:compiler]
fields = %i[kind sample actor format page content_type bytes digest]
abort "record count differs" unless stock[:records].size == fast[:records].size
stock[:records].zip(fast[:records]).each do |a, b|
  abort "response mismatch #{a.inspect} / #{b.inspect}" unless a.values_at(*fields) == b.values_at(*fields)
end

puts fast.except(:records)
puts "#{fast[:records].size} request pairs match"
puts "case          engine    SELECTs    view p50      p95    Rack p50      p95 (ms)"
groups = [stock, fast].map { |d| d[:records].reject { |r| r[:sample].negative? }.group_by { |r| r[:kind] } }
groups.first.keys.each do |kind|
  groups.each_with_index do |data, i|
    rows = data.fetch(kind)
    counts = rows.map { |row| row[:queries] }.uniq.sort.join("/")
    printf "%-13s %-9s %7s %11.2f %8.2f %11.2f %8.2f\n", kind, i.zero? ? "stock" : "fast", counts,
           *percentiles(rows, :view_ms), *percentiles(rows, :rack_ms)
  end
end
File.write(ENV["REPORT"], JSON.pretty_generate(stock: stock, fast: fast) + "\n") if ENV["REPORT"]

# Row and collection caches and lazy association reads are comparison
# groups. Apply the budget to the two recommended configurations only.
if ARGV.include?("--check")
  checked = %w[preloaded fresh frame stream concurrent page_cold page_warm page_changed shared_page]
  slow = checked.select { |kind| percentiles(groups.last.fetch(kind), :rack_ms).last > 30 }
  abort "Rack p95 exceeded 30 ms in #{slow.join(', ')}" unless slow.empty?
end
