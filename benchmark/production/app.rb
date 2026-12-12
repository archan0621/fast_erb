# frozen_string_literal: true

ENV["RAILS_ENV"] = "production"
require "bundler/setup"
require "tmpdir"
require "fileutils"

# Each worker owns a fresh database. A file allows all pool connections to see
# the same fixtures, unlike separate SQLite :memory: databases.
root = Dir.mktmpdir("fast-erb-orders")
at_exit { FileUtils.remove_entry(root) }
ENV["DATABASE_URL"] = "sqlite3:#{root}/orders.sqlite3"
require "action_controller/railtie"
require "action_view/railtie"
require "active_record/railtie"
require "turbo-rails"
require "fast_erb" if ENV["FAST_ERB"] == "1"

class OrdersApp < Rails::Application
  config.root = __dir__
  config.load_defaults 8.1
  config.eager_load = true
  config.enable_reloading = false
  config.cache_store = :memory_store
  config.action_controller.perform_caching = true
  config.logger = ActiveSupport::Logger.new(File::NULL)
  config.log_level = :info
  config.secret_key_base = SecureRandom.hex(64)
  config.action_dispatch.show_exceptions = :none
  config.hosts = ["example.org"]
  config.i18n.available_locales = %i[en ko]
end

Rails.application.initialize!
Rails.application.routes.draw { resources :orders, only: %i[index show] }
I18n.backend.store_translations(:en, sales: { order: "Order" })
I18n.backend.store_translations(:ko, sales: { order: "주문" })

Actor = Data.define(:tenant, :role, :locale)
PAGE_SIZE = Integer(ENV.fetch("PAGE_SIZE", 50))
raise "PAGE_SIZE must be positive" unless PAGE_SIZE.positive?

class Customer < ActiveRecord::Base
end

class Order < ActiveRecord::Base
  belongs_to :customer
end

# All fixture writes go through this transaction. A real app needs to
# invalidate the revision on every write affecting the rendered list.
class Tenant < ActiveRecord::Base
  def self.revise_order!(order_id, cents, timestamp)
    transaction do
      order = Order.find(order_id)
      order.update!(cents: cents, updated_at: timestamp)
      order.customer.update!(email: "private-#{order.id}-#{cents}@example.org", updated_at: timestamp)
      update_counters(order.tenant, orders_revision: 1)
    end
  end
end

class ApplicationController < ActionController::Base
end

class OrdersController < ApplicationController
  prepend_view_path File.join(__dir__, "views")

  def index
    # Fixtures stand in for the principal supplied by authentication middleware.
    @actor = request.env.fetch("orders.actor")
    @cache_mode = request.env["orders.cache_mode"]
    @fragment_key = ->(order) { [@cache_mode, @actor.tenant, @actor.role, I18n.locale, order, order.customer] }
    scope = Order.where(tenant: @actor.tenant).order(:id)
    scope = scope.strict_loading.preload(:customer) unless request.env["orders.lazy"]
    page = Integer(params.fetch(:page))
    @orders = scope.limit(PAGE_SIZE).offset((page - 1) * PAGE_SIZE)
    if @cache_mode == :page
      revision = Tenant.where(id: @actor.tenant).pick(:orders_revision)
      @page_key = [:orders_page, @actor.tenant, @actor.role, @actor.locale, request.script_name,
                   page, PAGE_SIZE, revision]
    end
    I18n.with_locale(@actor.locale) { render :index }
  end
end

def seed!
  ActiveRecord::Base.connection_pool.with_connection do |db|
    db.create_table(:tenants) { |t| t.integer :orders_revision, default: 0, null: false }
    Tenant.insert_all!([{ id: 0 }, { id: 1 }])
    db.create_table(:customers) do |t|
      t.string :name, :email
      t.datetime :updated_at
    end
    db.create_table(:orders) do |t|
      t.integer :tenant, :customer_id, :cents
      t.datetime :updated_at
    end
    ids = (1..(PAGE_SIZE * 4))
    Customer.insert_all!(ids.map do |id|
      { id: id, name: "Customer <#{id}> & Co", email: "private-#{id}@example.org", updated_at: Time.utc(2025) }
    end)
    Order.insert_all!(ids.map do |id|
      { id: id, tenant: (id - 1) / (2 * PAGE_SIZE), customer_id: id, cents: id * 105, updated_at: Time.utc(2025) }
    end)
  end
end
