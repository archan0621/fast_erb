# frozen_string_literal: true

# Exercise the public view APIs against a pristine Rails process. Taking the
# super_method of link_to alone would still call the patched TagBuilder.
if ENV["FAST_ERB_TAG_PROBE"] == "1"
  require_relative "../benchmark/app"
  require "json"

  class TagProbe
    def initialize
      @view = UsersController.new.view_context
      @results = {}
    end

    def record(label)
      html = yield
      @results[label] = [html.b.unpack1("H*"), html.encoding.name, html.class.name, html.html_safe?]
    rescue StandardError => e
      @results[label] = [e.class.name, e.message]
    end

    def run
      v = @view
      inputs = [
        "plain", "'\"<>&", "한글 🚀", " ", "", ("a" * 1030) + "<>" * 1000,
        "<b>ok</b>".html_safe, %q{"unsafe-attribute"}.html_safe, nil, false, 23,
        "x".encode("US-ASCII"), "é".encode("ISO-8859-1"), "\xFF".dup.force_encoding("UTF-8")
      ]
      string = +"<changed>"
      def string.to_s = "<override>"
      inputs << string
      safe = +%q{"hello"}
      def safe.html_safe? = true
      inputs << safe
      inputs.each_with_index do |value, i|
        record("block-text-#{i}") { v.link_to("/a", title: "item") { value } }
        record("block-url-#{i}") { v.link_to(value, class: "entry") { "<item>" } } if String === value
        record("link-#{i}") { v.link_to(value, "/test?a=\"&b='") }
        record("href-#{i}") { v.link_to("link", value) } if String === value
        record("attr-#{i}") { v.link_to("link", "/", data: { turbo_frame: value }) }
        record("content-#{i}") { v.content_tag(:b, value, class: "a&b") }
        record("title-#{i}") { v.tag.span("abc", title: value, data: { turbo_action: "replace" }) }
        record("raw-#{i}") { v.tag.div(value, escape: false) }
      end

      opts = [
        {}, { class: "a" }, { id: "a", class: "b", title: "'<&" },
        { href: "other" }, { href: nil }, { "href" => "override", href: "last" },
        { "class" => "overridden", class: "final" }, { method: :delete, remote: true },
        { data: { turbo_frame: "_top", action: "click->start", turbo_confirm: %q{"quoted"} } },
        { "data" => { "turbo_frame" => "top" } }, { data: { turbo: false, info: { foo: 1 } } },
        { data: { count: 12, "tags" => ["<x>"] } }, { data: { turbo_frame: nil } },
        { aria: { label: "test", hidden: true, describedby: %w[a b] } },
        { "x\">" => "val", disabled: true, autofocus: false }, { data: "text" },
        { class: ["test", { hidden: false, visible: true }] }, { class: /abc/ },
        { style: "color:red", loading: "lazy", target: "_top", data: { controller: "frame" } }
      ]
      opts.each_with_index do |attrs, i|
        record("block-attrs-#{i}") { v.link_to("/x?x=1&y=2", attrs) { v.tag.em("<text>") } }
        record("link-attrs-#{i}") { v.link_to("<test>", "/test", attrs) }
        record("tag-attrs-#{i}") { v.tag.span("<test>", **attrs) }
        record("attrs-#{i}") { v.tag.attributes(attrs) }
      end

      record("textarea") { v.tag.textarea("abc", id: "text") }
      record("br") { v.tag.br(class: "spacing") }
      record("invalid-tag") { v.content_tag("x onclick=alert(1)", "unsafe") }
      record("link-block") { v.link_to("/a", class: "box") { v.tag.b("<box>") } }
      record("link-block-mutation") do
        label = +"before"
        v.link_to("/a?q=1&x=2", class: label) { label.replace(%q{"after&}); "<unsafe>" }
      end
      record("link-block-unsafe-buffer") do
        v.link_to("/a") { "<unsafe>".html_safe.tap(&:upcase!) }
      end
      record("link-block-snapshot") do
        url = +"/before"
        data = { turbo_frame: "content" }
        attrs = { class: "original", data: data }
        v.link_to(url, attrs) do
          attrs.clear
          data[:turbo_frame] = %q{"changed&}
          data[:values] = [1, 2]
          url.replace("/after?i=1&j=2")
          v.concat(v.tag.strong("<hello>"))
          v.concat(" & ")
          v.concat(v.link_to("/b") { "inner" })
        end
      end
      record("link-block-error") do
        calls = 0
        begin
          v.link_to("/x", class: "title") { calls += 1; raise "stop" }
        rescue RuntimeError => e
          "#{calls}:#{e.message}:#{v.output_buffer}"
        end
      end
      [-1, 0, 17, 2**65, 3.5, nil, "auto"].each_with_index do |dimension, i|
        record("dimensions-#{i}") { v.tag.img(width: dimension, height: dimension, alt: "x&y") }
        record("link-image-#{i}") do
          v.link_to("/view", class: "entry") do
            v.image_tag("/assets/preview.png", width: dimension, height: 18, alt: "<&>")
          end
        end
      end
      record("tag-block") { v.tag.div(id: "outer") { v.tag.b("foo") } }
      record("turbo") { v.turbo_frame_tag("frame", target: "_top") { v.tag.b("abc") } }
      record("long-attrs") { v.link_to("가" * 300, "/path?a=1&b=2", title: "<>" * 1500) }
      record("compact") { GC.compact; v.link_to("ok", "/p", data: { turbo_frame: "foo" }) }

      # Custom hooks may appear after a view has already built links.
      def v.url_for(options) = "/prefix#{options}"
      record("custom-url") { v.link_to("label", "/foo") }
      record("custom-url-block") { v.link_to("/foo") { "label" } }
      def v.content_tag(...) = "wrapped:#{super}".html_safe
      record("custom-tag") { v.link_to("label", "/foo") }
      record("custom-tag-block") { v.link_to("/foo") { "label" } }

      builder = v.tag
      def builder.tag_options(*) = ' title="extra"'
      record("custom-builder") { v.tag.span("label", class: "x") }
      @results
    end
  end

  results = TagProbe.new.run
  puts JSON.generate(results: results, tag_path: ActionView::Helpers::TagHelper::TagBuilder.instance_method(:content_tag_string).owner.name,
                     link_path: ActionView::Helpers::UrlHelper.instance_method(:link_to).owner.name)
  exit
end

require "json"
require "minitest/autorun"
require "rbconfig"

class FastErbTagsTest < Minitest::Test
  def probe(enabled, native)
    env = { "FAST_ERB_TAG_PROBE" => "1", "FAST_ERB" => enabled ? "1" : "0",
            "FAST_ERB_DISABLE_NATIVE" => native ? "0" : "1" }
    result = IO.popen(env, [RbConfig.ruby, File.expand_path(__FILE__)], &:read)
    assert $?.success?, "tag probe failed"
    JSON.parse(result)
  end

  def test_tag_and_link_equivalence
    expected = probe(false, false)
    [false, true].each do |native|
      actual = probe(true, native)
      if native && File.file?(File.expand_path("../ext/fast_erb/native.#{RbConfig::CONFIG['DLEXT']}", __dir__))
        assert_equal "FastErb::NativeLinks", actual["link_path"]
        assert_equal "FastErb::NativeTags", actual["tag_path"]
      end
      expected["results"].each do |label, result|
        assert_equal result, actual["results"].fetch(label), label
      end
    end
  end
end
