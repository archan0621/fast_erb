# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"
require "tmpdir"

class NamedPartialTest < Minitest::Test
  SHORT = 'render "entries/entry", entry: entry, mode: mode'
  LONG = 'render partial: "entries/entry", locals: { entry: entry, mode: mode }'
  HTML = 'render partial: "entries/entry", formats: [:html], locals: { entry: entry, mode: mode }'

  def setup
    @dir = Dir.mktmpdir
    Dir.mkdir(File.join(@dir, "entries"))
    @view = UsersController.new.view_context
    @view.lookup_context.prepend_view_paths([@dir])
    @rows = ["<one>", "two &", "café"]
    write('<%= entry %>:<%= mode %>:<%= local_assigns.keys.join(",") %>|')
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def write(source, name = "entry.html")
    File.write(File.join(@dir, "entries/_#{name}.erb"), source)
  end

  def render(call, result = { entries: @rows })
    source = "<% result[:entries].each do |entry| %><%= #{call} %><% end %>"
    @view.render(inline: source, locals: { result: result, mode: "A&B" })
  end

  def test_template_reused_while_locals_and_iteration_remain_live
    reads = 0
    result = Hash.new { reads += 1; @rows }
    hits = 0
    tracer = TracePoint.new(:call) do |event|
      hits += 1 if event.defined_class == FastErb::NamedPartial && event.method_id == :body
    end
    [SHORT, LONG, HTML, HTML.sub("formats: [:html], ", "") + ", formats: [:html]"].each do |call|
      actual = tracer.enable { render(call, result) }
      assert_equal "&lt;one&gt;:A&amp;B:entry,mode|two &amp;:A&amp;B:entry,mode|café:A&amp;B:entry,mode|", actual
    end
    assert_equal 12, hits
    assert_equal 4, reads
    assert_empty render(SHORT, { entries: [] })
  end

  def test_format_scope_and_nested_lookup
    write('<%= formats.first %>:<%= render "entries/detail" %>|')
    write("HTML", "detail.html")
    write("STREAM", "detail.turbo_stream")
    write("OTHER", "entry.turbo_stream")
    @view.formats = [:turbo_stream, :html]
    assert_equal "html:HTML|" * 3, render(HTML)
    assert_equal [:turbo_stream, :html], @view.formats
    assert_equal "OTHER" * 3, render(LONG)
  end

  def test_literal_locals_keep_types_escaping_and_dispatch
    write('<%= entry %>:<%= mode %>:<%= count.class %>:<%= rate %>:<%= unit.class %>|')
    hits = 0
    tracer = TracePoint.new(:call) do |event|
      hits += 1 if event.defined_class == FastErb::NamedPartial && event.method_id == :body
    end
    [SHORT, LONG, HTML].each do |source|
      call = source.sub("mode: mode", %q{mode: "a,b:c<&", count: -2, rate: 0.25, unit: :kg})
      actual = tracer.enable { render(call, { entries: ["x", "y"] }) }
      assert_equal "x:a,b:c&lt;&amp;:Integer:0.25:Symbol|y:a,b:c&lt;&amp;:Integer:0.25:Symbol|", actual
    end
    assert_equal 6, hits
  end

  def test_literal_strings_have_the_same_lifetime_as_in_rails
    write('<% mode << "!" unless mode.frozen? %><%= mode %>|')
    call = SHORT.sub("mode: mode", "mode: 'alpha,beta'")
    expected = ActiveSupport::Notifications.subscribed(->(*) {}, "render_partial.action_view") { render(call) }
    assert_equal expected, render(call)
    assert_equal expected, render(call)
    refute_includes expected, "!!"
  end

  def test_only_simple_literals_are_eligible
    [%q{"#{lookup}"}, %q{"#@value"}, %q{"a" + "b"}, "other.name", "[]", ":foo.to_s",
     "entry, entry: :duplicate", "1; raise", "1, **defaults"].each do |value|
      call = LONG.sub("mode: mode") { "mode: #{value}" }
      assert_nil FastErb::NamedPartial.expression(call, "plan"), value
    end
    assert_equal "1::entry,mode|" * 3, render(SHORT.sub("entry: entry, mode: mode", 'entry: 1, mode: ""'))
  end

  def test_subscribers_get_each_event
    events = []
    ActiveSupport::Notifications.subscribed(->(e) { events << e.payload[:locals] }, "render_partial.action_view") do
      render(SHORT)
    end
    assert_equal @rows, events.map { |locals| locals[:entry] }
  end

  def test_strict_locals_custom_renderer_and_helper_arguments
    write('<%# locals: (entry:, mode:) %><%= entry %>')
    assert_equal "&lt;one&gt;two &amp;café", render(SHORT)
    calls = 0
    @view.define_singleton_method(:current_mode) { calls += 1; "mode" }
    render(SHORT.sub("mode: mode", "mode: current_mode"))
    assert_equal 3, calls
    @view.define_singleton_method(:render) do |*args, &block|
      args.first == "entries/entry" ? "custom" : super(*args, &block)
    end
    assert_equal "custom" * 3, render(SHORT)
  end

  def test_changed_lookup_context_falls_back_for_remaining_rows
    write('<%= entry.call %>')
    write("alternate", "entry.html+mobile")
    rows = [-> { @view.lookup_context.variants = [:mobile]; "original" }, -> { raise "stale template" }]
    assert_equal "originalalternate", render(SHORT, { entries: rows })
  end

  def test_no_cross_request_state_and_no_block_replay
    write('<%= link_to "/?x=1&y=2", class: "pill" do %><%= entry %><% end %>')
    @rows.each do |value|
      result = render(HTML, { entries: [value] })
      assert_equal %(<a class="pill" href="/?x=1&amp;y=2">#{ERB::Util.h(value)}</a>), result
    end
  end

  def test_error_does_not_replay_rows
    write('<% entry.call %>')
    visits = []
    rows = [-> { visits << 1 }, -> { visits << 2; raise "failure" }]
    assert_raises(ActionView::Template::Error) { render(HTML, { entries: rows }) }
    assert_equal [1,2], visits
  end
end
