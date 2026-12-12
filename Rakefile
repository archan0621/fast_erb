# frozen_string_literal: true

require "rake/testtask"
require "rbconfig"

desc "Compile the optional MRI extension in this checkout"
task :compile do
  Dir.chdir("ext/fast_erb") do
    ruby "extconf.rb"
    sh ENV.fetch("MAKE", "make"), "clean"
    sh ENV.fetch("MAKE", "make")
  end
end

Rake::TestTask.new do |task|
  task.pattern = "test/*_test.rb"
  task.warning = false
end

task default: [:compile, :test]
