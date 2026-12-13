# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class ImageCallTest < Minitest::Test
  def setup
    @view = UsersController.new.view_context
  end

  def test_compiled_nested_helper_runs_with_current_source_and_ordered_attributes
    source = <<~'ERB'
      <% items.each do |item| %><%= link_to item[:url], class: "preview" do %><%= image_tag item[:src],
        class: "icon", width: 96, height: 72, alt: 'A "B" <C> & D', loading: "lazy" %><% end %><% end %>
    ERB
    items = [{ url: "/?x=1&y=2", src: "/icons/a.png?a=1&b=2" }, { url: "/b", src: "/icons/b.png" }]
    expected = items.map do |item|
      @view.link_to(item[:url], class: "preview") do
        @view.image_tag(item[:src], class: "icon", width: 96, height: 72, alt: 'A "B" <C> & D', loading: "lazy")
      end
    end.join + "\n"
    calls = 0
    trace = TracePoint.new(:call) do |e|
      calls += 1 if e.method_id == :render && e.defined_class == FastErb::Images.singleton_class
    end
    result = trace.enable { @view.render(inline: source, locals: { items: items }) }
    assert_equal expected, result
    assert_equal 2, calls
  end

  def test_unsupported_ruby_keeps_original_call
    [
      'image_tag item[:src], class: css',
      'image_tag item[:src], alt: "#{title}"',
      'image_tag item[:src], alt: "a\\nb"',
      'image_tag item[:src], size: "16x16"',
      'image_tag item[:src], alt: "a", alt: "b"',
      'image_tag item[:src], srcset: variants',
      'image_tag item[:src], width: 010',
      'image_tag item[:src], **attrs',
      'image_tag next_url(1), class: "icon"',
      'image_tag item[:src], loading: "lazy"; other'
    ].each { |code| assert_nil FastErb::ImageCall.expression(code), code }
  end

  def test_keyword_override_and_source_evaluation
    reads = 0
    @view.define_singleton_method(:source_url) { reads += 1; "/path" }
    @view.define_singleton_method(:image_tag) { |src, width:, alt:| "#{src} #{width} #{alt}" }
    result = @view.render(inline: '<%= image_tag(source_url, width: 12, alt: "é <") %>')
    assert_equal "/path 12 é &lt;", result
    assert_equal 1, reads
  end

  def test_live_data_and_error_behavior
    src = '<%= image_tag item[:src], width: 100, alt: "Café" %>'
    item = { src: "/a.png" }
    ["/a.png", "/b.png?q=1&k=2"].each do |path|
      item[:src] = path
      assert_equal @view.image_tag(path, width: 100, alt: "Café"), @view.render(inline: src, locals: { item: item })
    end
    assert_raises(ActionView::Template::Error) { @view.render(inline: src, locals: { item: { src: nil } }) }
  end
end
