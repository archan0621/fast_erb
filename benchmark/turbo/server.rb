# frozen_string_literal: true

require "json"
require "rbconfig"

def run(enabled)
  output = IO.popen({ "FAST_ERB" => enabled ? "1" : "0" }, [RbConfig.ruby, File.join(__dir__, "fixtures.rb")], &:read)
  abort "fixture worker failed" unless $?.success?
  JSON.parse(output, symbolize_names: true)
end

stock = run(false)
fast = run(true)
abort "compiler mismatch" unless fast[:compiler] == "FastErb::Compiler" && stock[:compiler] != fast[:compiler]
pairs = ->(data) { data[:records].map { |r| r.values_at(:sample, :kind, :bytes, :type, :digest) } }
abort "responses diverged" unless pairs.call(stock) == pairs.call(fast)
puts "#{fast[:records].size} pairs match. All times in ms."
puts "case         engine    view p50  Rack p50  Rack p95  objects    bytes     gzip"
[stock, fast].each do |data|
  data[:records].reject { |r| r[:sample].negative? }.group_by { |r| r[:kind] }.each do |name, rows|
    pct = ->(key, p = 0.5) { rows.map { |r| r[key] }.sort.fetch((rows.size * p).ceil - 1) }
    printf "%-12s %-7s %9.3f %9.3f %9.3f %8d %8d %8d\n", name, data == stock ? "Rails" : "FastErb",
           pct[:view_ms], pct[:rack_ms], pct[:rack_ms, 0.95], pct[:objects], pct[:bytes], pct[:gzip]
  end
end
File.write(ENV["REPORT"], JSON.pretty_generate(stock: stock, fast: fast) + "\n") if ENV["REPORT"]
