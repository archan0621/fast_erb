# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class CompatibilityTest < Minitest::Test
  def setup
    @view = UsersController.new.view_context
  end

  def test_installed_integrations
    status = FastErb.integration_status
    assert_equal :installed, status[:compiler]
    assert_equal :available, status[:multi_local]
    assert_equal :installed, status[:routes]
    assert_equal :installed, status[:native_routes] if FastErb::Buffer.native?
    assert_equal :disabled, status[:native_routes] if ENV["FAST_ERB_DISABLE_NATIVE"] == "1"
    assert FastErb::NamedPartial.compatible?
    assert_equal FastErb::Translations::PlainText, @view.method(:translate).owner
    assert_equal FastErb::Dates::Localize, @view.method(:localize).owner
    assert_equal FastErb::TurboHelpers::StreamFormats, @view.turbo_stream.method(:initialize).owner
    helper = ActionDispatch::Routing::RouteSet::NamedRouteCollection::UrlHelper::OptimizedUrlHelper
    assert_equal FastErb::Paths::SingleSegment, helper.instance_method(:optimized_helper).owner
  end

  def test_missing_overridden_and_incompatible_methods_are_rejected
    klass = Class.new do
      def render(value, formats: nil, &block) = value
    end
    check = FastErb::Compatibility
    assert check.signature?(klass, :render, :req, :formats, :block)
    refute check.signature?(klass, :render, :req, :layout, :block)
    refute check.signature?(klass, :render, :req, :formats)
    refute check.signature?(klass, :removed)
    klass.prepend(Module.new { def render(value, formats: nil, &block) = value })
    refute check.signature?(klass, :render, :req, :formats, :block)
  end

  def test_partial_turbo_api_is_left_alone
    builder = Class.new do
      def initialize(context) = @context = context
      def update(target, custom:) = [target, custom]
    end
    FastErb::TurboHelpers.install_streams(builder)
    assert_equal ["id", 7], builder.new(@view).update("id", custom: 7)
    assert_equal builder, builder.instance_method(:initialize).owner
    refute builder < FastErb::TurboHelpers::Streams
  end

  def test_unknown_internal_layouts_are_not_used
    refute FastErb::Attributes.compatible_layout?(Class.new, Class.new) if defined?(FastErb::Attributes)
    assert_nil FastErb::Paths.numeric_prefix(Object.new)
    route = ActionDispatch::Journey::Route.allocate
    route.instance_variable_set(:@path_formatter, ActionDispatch::Journey::Format.allocate)
    assert_nil FastErb::Paths.plan(route, :id)
  end
end
