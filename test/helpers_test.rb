# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class HelpersTest < Minitest::Test
  def setup
    @view = UsersController.new.view_context
  end

  def test_frames_preserve_escaping_capture_and_options
    frame = @view.method(:turbo_frame_tag)
    assert_equal FastErb::TurboHelpers::Frames, frame.owner
    [nil, false, 4, "", "한글", %q{a"'&<>}, '"'.html_safe, ["a", "b"]].each do |target|
      [{}, { src: "/foo", target: "_top" }, { data: { action: "click" } }].each do |options|
        block = ->(tag) { tag.span("unsafe <>") }
        expected = frame.super_method.call(target, **options, &block)
        assert_equal expected, frame.call(target, **options, &block)
        assert_equal frame.super_method.call(target, **options), frame.call(target, **options)
      end
    end
    id = +"old"
    actual = frame.call(id) { id.replace("new"); "a<b" }
    assert_equal '<turbo-frame id="old">a&lt;b</turbo-frame>', actual
    builder = @view.tag
    def builder.turbo_frame(**) = "custom".html_safe
    assert_equal "custom", @view.turbo_frame_tag("users")
  end

  def test_stream_block_actions_and_custom_builder
    builder = @view.turbo_stream
    action = builder.method(:action)
    assert_equal FastErb::TurboHelpers::BlockActions, builder.method(:update).owner
    [:replace, :update].product(["a&b", %q{'"<>}, "한글", "safe".html_safe]).each do |name, target|
      expected = action.call(name, target) { "<unsafe>" }
      assert_equal expected, builder.public_send(name, target) { "<unsafe>" }
      assert_equal action.call(name, target, method: :morph) { "text" },
                   builder.public_send(name, target, method: :morph) { "text" }
    end
    def builder.turbo_stream_action_tag(*) = "custom".html_safe
    assert_equal "custom", builder.update("x") { "text" }
    def builder.action(*) = "custom action".html_safe
    assert_equal "custom action", builder.replace("x") { "text" }
  end

  def test_stream_actions_preserve_all_markup
    stream = @view.turbo_stream.method(:turbo_stream_action_tag)
    assert_equal FastErb::TurboHelpers::Streams, stream.owner
    targets = [nil, false, 42, "users", %q{"'&<>}, '"<b>'.html_safe, ["item", 4]]
    targets.product(%i[update remove refresh append before replace], [nil, :morph]).each do |target, action, method|
      options = { target: target, template: "<b>content</b>", method: method }
      expected = stream.super_method.call(action, **options)
      assert_equal expected, stream.call(action, **options)
    end
    assert_includes @view.turbo_stream.replace("users") { "<unsafe>" }, "&lt;unsafe&gt;"
  end

  def test_translations_preserve_html_interpolation_blocks_and_changes
    previous = I18n.backend
    I18n.backend = I18n::Backend::Simple.new
    I18n.backend.store_translations(:en, title: "A & B", title_html: "<b>text</b>", hello: "Hi %{user}")
    refute_predicate @view.t(:title), :html_safe?
    assert_predicate @view.t(:title_html), :html_safe?
    assert_equal "Hi Bob", @view.t(:hello, user: "Bob")
    assert_equal "X", @view.t("missing", default: "X")
    assert_equal ["A & B", :title], @view.t(:title) { |text, key| [text, key] }
    @view.t("title").replace("local change")
    assert_equal "A & B", @view.translate("title")
    I18n.backend.store_translations(:en, title: "New")
    assert_equal "New", @view.t("title")
  ensure
    I18n.backend = previous
  end
end
