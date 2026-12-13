source "https://rubygems.org"

gemspec
rails = ENV.fetch("RAILS_VERSION", "~> 8.1.0")
gem "railties", rails
gem "turbo-rails", ENV.fetch("TURBO_RAILS_VERSION", "~> 2.0")
gem "i18n", ENV.fetch("I18N_VERSION", "~> 1.14")
gem "minitest"
gem "activerecord", rails, require: false
gem "sqlite3", "2.9.0", require: false
gem "actioncable", rails, require: false
gem "activejob", rails, require: false
