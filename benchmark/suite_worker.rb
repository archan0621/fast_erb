# frozen_string_literal: true

require_relative "app"
require_relative "cases"
require "json"
require "digest"
require "tmpdir"
require "fileutils"

def prepare_records(count)
  require "active_record"
  ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
  ActiveRecord::Base.connection.create_table(:bench_rows) do |t|
    t.string :name, :description, :email, :role
    t.boolean :active
  end
  Object.const_set(:BenchRow, Class.new(ActiveRecord::Base))
  BenchRow.insert_all!(Workload.users(count, 0).map(&:to_h))
end

def rows_for(kind, count, revision)
  if %w[localize time_tag].include?(kind)
    return Array.new(count) { |i| Time.at(1_700_000_000 + (revision * count + i) * 3600).utc }
  end
  return Workload.users(count, revision) unless kind.start_with?("ar_")

  prepare_records(count) unless defined?(BenchRow)
  BenchRow.update_all(["role = ?", "member #{revision}"])
  # Load fresh model instances. Include first attribute reads/typecasts in view time.
  BenchRow.order(:id).load
end

count = Integer(ENV.fetch("ROWS", 8400))
samples = Integer(ENV.fetch("SAMPLES", 21))
warmups = Integer(ENV.fetch("WARMUPS", 3))
abort "invalid count" unless count.positive? && samples.positive? && warmups >= 0
cases = ENV.fetch("CASES", Cases::VIEWS.keys.join(",")).split(",")
ms = nil
ActiveSupport::Notifications.subscribe("process_action.action_controller") { |e| ms = e.payload.fetch(:view_runtime) }
results = []
I18n.backend.store_translations(:en, bench: { label: "사용자 > " })
engine_paths = UsersController.view_paths.to_a.drop(1)
Dir.mktmpdir do |dir|
  cases.each do |kind|
    warn "#{ENV['FAST_ERB']} #{kind}" if ENV["VERBOSE"]
    path = File.join(dir, kind)
    FileUtils.cp_r(File.join(__dir__, "views"), path)
    File.write(File.join(path, "users/index.html.erb"), Cases::VIEWS.fetch(kind) { Cases::COMBINED.fetch(kind) })
    File.write(File.join(path, "users/_mixed_row.html.erb"), Cases::MIXED_ROW)
    UsersController.view_paths = [path, *engine_paths]
    (-warmups...samples).each do |i|
      UsersController.rows = rows_for(kind, count, i + warmups)
      ms = nil
      allocated = GC.stat(:total_allocated_objects)
      gc = GC.stat(:time)
      cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond)
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
      response = Workload.request(:html)
      wall = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - start
      cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID, :float_millisecond) - cpu
      objects = GC.stat(:total_allocated_objects) - allocated
      raise "bad #{kind}" unless response.status == 200 && ms&.positive? && response.body.bytesize > count &&
                                response.body.start_with?("<!DOCTYPE html>")
      results << { kind: kind, sample: i, view_ms: ms, rack_ms: wall, cpu_ms: cpu, objects: objects, gc_ms: GC.stat(:time) - gc,
                   bytes: response.body.bytesize, content_type: response.content_type, digest: Digest::SHA256.hexdigest(response.body) }
    end
  end
end
puts JSON.generate(rows: count, samples: samples, warmups: warmups, ruby: RUBY_DESCRIPTION, rails: Rails.version,
                   yjit: !!(defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?),
                   active_record: (ActiveRecord::VERSION::STRING if defined?(ActiveRecord::Base)),
                   native_attributes: !!(defined?(FastErb::NativeAttributes) && defined?(ActiveModel::LazyAttributeSet) &&
                                         ActiveModel::LazyAttributeSet < FastErb::NativeAttributes),
                   turbo: Gem.loaded_specs["turbo-rails"].version.to_s, native: !!(defined?(FastErb::Buffer) && FastErb::Buffer.native?),
                   compiler: ActionView::Template::Handlers::ERB.erb_implementation.name, records: results)
