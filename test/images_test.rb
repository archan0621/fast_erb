# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class ImagesTest < Minitest::Test
  OPTIONS = { class: "icon", loading: "lazy", width: 96, height: 48 }.freeze

  def setup
    @view = UsersController.new.view_context
  end

  def test_static_prefix_preserves_attribute_order_and_escaping
    [OPTIONS, { width: "80", height: 50, alt: %q{A "'<&> café}, title: "", id: "demo" }, {}].each do |options|
      prefix = FastErb::Images.prefix(options)
      assert_predicate prefix, :frozen?
      ["/icons/a.svg?x=1&y=2", "https://example.org/a.png?a=\"b\"", "asset.png", "data:image/png;base64,AA=="].each do |src|
        result = FastErb::Images.render(@view, src, prefix) { flunk "static path missed" }
        expected = @view.image_tag(src, options)
        assert_equal expected, result
        assert_equal expected.encoding, result.encoding
        assert_predicate result, :html_safe?
      end
    end
  end

  def test_unhandled_options_use_rails
    [{ src: "other" }, { size: "30x45" }, { skip_pipeline: true }, { class: ["tag"] },
     { alt: "safe".html_safe }, { "title" => "test" }, { width: nil }, { data: { level: 1 } },
     { srcset: [["one.png", "1x"]] }].each do |opts|
      assert_nil FastErb::Images.prefix(opts)
    end
    prefix = FastErb::Images.prefix(OPTIONS)
    object = Object.new
    assert_same object, FastErb::Images.render(@view, object, prefix) { |value| value }
  end

  def test_defaults_are_live_and_explicit_values_win
    helper = ActionView::Helpers::AssetTagHelper
    previous = [helper.image_loading, helper.image_decoding]
    [{}, OPTIONS, { decoding: "sync", loading: "" }].each do |opts|
      prefix = FastErb::Images.prefix(opts)
      [[nil, nil], ["eager", "async"], ["lazy", nil]].each do |loading, decoding|
        helper.image_loading, helper.image_decoding = loading, decoding
        expected = @view.image_tag("/test.jpg", opts)
        assert_equal expected, FastErb::Images.render(@view, "/test.jpg", prefix) { flunk "default missed" }
      end
    end
  ensure
    helper.image_loading, helper.image_decoding = previous
  end

  def test_resolution_occurs_once_and_preserves_safe_values_and_errors
    calls = []
    @view.define_singleton_method(:resolve_asset_source) do |type, value, skip|
      calls << [type, value, skip]
      raise ArgumentError, "invalid" if value == "invalid"
      value
    end
    prefix = FastErb::Images.prefix(OPTIONS)
    source = %q{/url?value="abc"&x=1}.html_safe
    html = FastErb::Images.render(@view, source, prefix) { flunk "resolver missed" }
    assert_equal [["image", source, nil]], calls
    assert_equal @view.image_tag(source, OPTIONS), html
    calls.clear
    assert_raises(ArgumentError) { FastErb::Images.render(@view, "invalid", prefix) { flunk "resolver retried" } }
    assert_equal 1, calls.size
  end

  def test_overrides_delegate_before_resolving_source
    prefix = FastErb::Images.prefix(OPTIONS)
    FastErb::Images.render(@view, "/a", prefix) { flunk "static path missed" }
    def @view.tag(*) = "custom tag"
    assert_equal "custom tag", FastErb::Images.render(@view, "/a", prefix) { |src| @view.image_tag(src, OPTIONS) }
    def @view.image_tag(src, _) = "custom #{src}"
    assert_equal "custom /a", FastErb::Images.render(@view, "/a", prefix) { |src| @view.image_tag(src, OPTIONS) }
  end

  def test_invalid_attributes_and_unsafe_urls
    refute FastErb::Images.prefix(alt: "\xff".dup.force_encoding("UTF-8"))
    opts = { class: 'a "b"&<>', title: ' loading="x', width: 15 }
    prefix = FastErb::Images.prefix(opts)
    ["/a?x=1&y=2", "https://example.org/é?a='<x>'", '/a?x="z"'.html_safe].each do |url|
      expected = @view.image_tag(url, opts)
      actual = FastErb::Images.render(@view, url, prefix) { flunk "unexpected fallback" }
      assert_equal expected, actual
    end
  end

  def test_private_validation_override_after_warmup
    prefix = FastErb::Images.prefix(OPTIONS)
    FastErb::Images.render(@view, "/a", prefix) { flunk "static path missed" }
    @view.singleton_class.class_eval do
      private

      def check_for_image_tag_errors(options)
        options[:title] = "checked"
      end
    end
    rendered = FastErb::Images.render(@view, "/a", prefix) { |src| @view.image_tag(src, OPTIONS) }
    assert_includes rendered, 'title="checked"'
  end

  def test_custom_builder_is_respected
    FastErb::Images.render(@view, "/a", FastErb::Images.prefix(OPTIONS)) { flunk "static path missed" }
    builder = @view.tag
    def builder.tag_options(*) = ' role="custom"'
    prefix = FastErb::Images.prefix(OPTIONS)
    assert_equal '<img role="custom" />', FastErb::Images.render(@view, "/a", prefix) { |src| @view.image_tag(src, OPTIONS) }
  end
end
