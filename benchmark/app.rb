# frozen_string_literal: true

ENV["RAILS_ENV"] ||= "production"
require "bundler/setup"
require "action_controller/railtie"
require "action_view/railtie"
require "turbo-rails"
require "fast_erb" if ENV["FAST_ERB"] == "1"

class BenchmarkApp < Rails::Application
  config.root = __dir__
  config.load_defaults 8.1
  config.eager_load = false
  config.enable_reloading = false
  config.logger = ActiveSupport::Logger.new(File::NULL)
  config.log_level = :info
  config.secret_key_base = SecureRandom.hex(64)
  config.action_dispatch.show_exceptions = :none
  config.hosts = ["example.org"]
end

Rails.application.initialize!
Rails.application.routes.draw do
  get "/users", to: "users#index"
  get "/users/:id", to: "users#show", as: :user
end

User = Data.define(:id, :name, :description, :email, :role, :active)

class ApplicationController < ActionController::Base
end

class UsersController < ApplicationController
  prepend_view_path File.join(__dir__, "views")
  class_attribute :rows

  def index
    @users = rows
    respond_to do |format|
      format.html
      format.turbo_stream
    end
  end
end

module Workload
  HEADERS = {
    html: { "HTTP_ACCEPT" => "text/html" },
    frame: { "HTTP_ACCEPT" => "text/html", "HTTP_TURBO_FRAME" => "users" },
    stream: { "HTTP_ACCEPT" => "text/vnd.turbo-stream.html" }
  }.freeze

  def self.users(count, revision)
    Array.new(count) do |i|
      id = revision * count + i + 1
      User.new(id, "사용자 #{id} & Co", %(<test> "프로필" '#{id}'), "u#{id}@example.org",
               id % 11 == 0 ? "admin" : "member", id.odd?)
    end
  end

  def self.request(kind)
    Rack::MockRequest.new(Rails.application).get("http://example.org/users", HEADERS.fetch(kind).merge("HTTP_HOST" => "example.org"))
  end
end
