# frozen_string_literal: true

require "json"
require "rbconfig"

def run(enabled, worker)
  warn "Running #{enabled ? 'FastErb' : 'stock Rails'}..."
  data = IO.popen({ "FAST_ERB" => enabled ? "1" : "0" }, [RbConfig.ruby, File.join(__dir__, worker)], &:read)
  abort "worker failed" unless $?.success?
  JSON.parse(data, symbolize_names: true)
end

def percentile(records, field, percent)
  sorted = records.map { |r| r.fetch(field) }.sort
  sorted.fetch((sorted.size * percent / 100.0).ceil - 1)
end

worker = ARGV.include?("--suite") ? "suite_worker.rb" : "worker.rb"
stock = run(false, worker)
fast = run(true, worker)
abort "compiler was not switched" unless fast[:compiler] == "FastErb::Compiler" && stock[:compiler] != fast[:compiler]
fields = %i[kind sample content_type bytes digest]
unless stock[:records].map { |r| r.values_at(*fields) } == fast[:records].map { |r| r.values_at(*fields) }
  abort "stock and optimized responses diverged"
end

puts stock.except(:records, :compiler)
puts "All #{stock[:records].size} response pairs match. FastErb native buffer #{fast[:native].inspect}" if worker == "suite_worker.rb"
puts "All #{stock[:records].size} response pairs match (masked CSRF token normalized)." if worker == "worker.rb"
puts "kind         engine   view p50    p95    p99    Rack p50    p95    CPU p50    objects p50"
latency_ok = true
speedup_ok = true
stock[:records].map { |r| r[:kind] }.uniq.sort.each do |kind|
  medians = [stock, fast].map do |run|
    samples = run[:records].select { |r| r[:kind] == kind && r[:sample] >= 0 }
    view = [50, 95, 99].map { |p| percentile(samples, :view_ms, p) }
    rack = [50, 95].map { |p| percentile(samples, :rack_ms, p) }
    cpu = percentile(samples, :cpu_ms, 50)
    objects = percentile(samples, :objects, 50)
    printf "%-12s %-8s %7.2f %7.2f %7.2f %10.2f %7.2f %10.2f %12d\n",
           kind, run.equal?(stock) ? "stock" : "fast", *view, *rack, cpu, objects
    latency_ok = false if run.equal?(fast) && (view[1] > 30 || rack[1] > 30)
    view.first
  end
  printf "  %.2fx view speedup\n", medians.first / medians.last
  speedup_ok = false if medians.first < 10 * medians.last
end
File.write(ENV["REPORT"], JSON.pretty_generate(stock: stock, fast: fast) + "\n") if ENV["REPORT"]
abort "Missed 30ms p95 (view or Rack)" if (ARGV.include?("--check") || ARGV.include?("--check-latency")) && !latency_ok
abort "Missed 10x median speedup" if ARGV.include?("--check") && !speedup_ok
