# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"
require "tmpdir"

class FastErbTest < Minitest::Test
  LOOP = '<% rows.each do |item| %><%= render "users/item", item: item %><% end %>'

  def setup
    @dir = Dir.mktmpdir
    Dir.mkdir(File.join(@dir, "users"))
    @view = new_view
    @rows = Workload.users(3, 1)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def new_view
    view = UsersController.new.view_context
    view.lookup_context.prepend_view_paths([@dir])
    view
  end

  def partial(source, name = "item", format = "html")
    File.write(File.join(@dir, "users/_#{name}.#{format}.erb"), source)
  end

  def render(source = LOOP, rows: @rows, view: @view)
    view.render(inline: source, locals: { rows: rows })
  end

  # Listening forces the ordinary Rails path and also verifies event delivery.
  def reference(source = LOOP, rows: @rows)
    events = []
    result = ActiveSupport::Notifications.subscribed(->(event) { events << event.payload }, "render_partial.action_view") do
      render(source, rows: rows)
    end
    refute_empty events unless rows.empty?
    result
  end

  def test_installed_and_fast_path_really_executed
    assert_equal FastErb::Compiler, ActionView::Template::Handlers::ERB.erb_implementation
    partial("<%= item.name %>")
    assert_equal @rows.map { |r| ERB::Util.h(r.name) }.join, render
    template = @view.lookup_context.find_template("users/item", [], true, [:item])
    assert template.instance_variable_get(FastErb::Partial::CACHE)
    refute template.instance_variable_get(:@compiled)
    assert_equal reference, render
  end

  def test_escaping_and_special_values
    partial(%q{<i data-value="<%= item %>"><%= item %></i>})
    values = [nil, false, true, 0, 1.25, "'\"&><", "💚 한글", "<b>ok</b>".html_safe, "</i><script>"]
    assert_equal reference(rows: values), render(rows: values)
    assert_includes render(rows: values), "&lt;script&gt;"
    assert_includes render(rows: values), "<b>ok</b>"
  end

  def test_nested_partial_with_conflicting_local_and_mutable_data
    partial('<%= render "users/inner", children: item %>')
    partial('<%= render "users/leaf", template: children %>', "inner")
    partial("<%= template.name %>", "leaf")
    assert_equal reference, render
    assert_equal "새 이름", render(rows: [@rows.first.with(name: "새 이름")])
  end

  def test_trimming_literals_and_relative_paths
    partial(%q{line ' \ #{literal} <%%= hidden %> <%= item.name %>})
    @view.lookup_context.prefixes = ["users"]
    source = <<~'ERB'
      앞
      <% rows.each do |item| -%>
        한글 '\' #{v} <%= render 'item', item: item -%>
        끝
      <% end -%>
      뒤
    ERB
    assert_equal reference(source), render(source)
  end

  def test_empty_array_never_looks_up_missing_partial
    assert_equal "", render(rows: [])
    assert_raises(ActionView::Template::Error) { render }
  end

  def test_errors_roll_back_partial_and_never_retry
    partial("미완성 <%= item.name %>")
    source = "앞<% begin %>#{LOOP}<% rescue => e %>rescued<% end %>뒤"
    calls = 0
    row = Object.new
    row.define_singleton_method(:name) { calls += 1; raise "failed" }
    assert_equal "앞rescued뒤", render(source, rows: [row])
    assert_equal 1, calls
    error = assert_raises(ActionView::Template::Error) { render(rows: [row]) }
    assert_equal "failed", error.cause.message
    assert_equal "_item.html.erb", File.basename(error.file_name)
    assert_equal "1", error.line_number
    assert_equal 2, calls
  end

  def test_fallback_for_helper_with_side_effects_and_raw_output
    partial("<% @seen = (@seen || 0) + 1 %><%= tag.b(item.name) %><%== item.description %>")
    assert_equal reference, render
    assert_equal 6, @view.instance_variable_get(:@seen)
  end

  def test_fallback_for_strict_locals
    partial("<%# locals: (item:, title: 'default') %><%= title %> <%= item.name %>")
    assert_equal reference, render
  end

  def test_render_override
    partial("<%= item.name %>")
    @view.view_renderer.singleton_class.prepend(Module.new do
      def render_partial(...)
        "wrapped:#{super}".html_safe
      end
    end)
    assert_equal 3, render.scan("wrapped:").size
  end

  def test_runtime_lookup_changes
    partial("regular <%= item.name %>")
    partial("mobile <%= item.name %>", "item", "html+mobile")
    assert_includes render, "regular"
    @view.lookup_context.variants = [:mobile]
    assert_includes render, "mobile"
    assert_equal reference, render
    @view.lookup_context.disable_cache { assert_equal reference, render }
  end

  def test_non_array_and_bare_helper_evaluated_once
    partial("<%= item.id %>")
    times = 0
    data = @rows
    @view.define_singleton_method(:things) { times += 1; data }
    assert_equal "456", render(LOOP.sub("rows.each", "things.each"))
    assert_equal 1, times
    assert_equal "456", render(rows: @rows.each)
  end

  def test_parallel_rendering_does_not_share_output
    partial("<%= item.name %>")
    threads = 6.times.map do |i|
      Thread.new do
        view = new_view
        rows = Workload.users(12, i)
        5.times.map { render(rows: rows, view: view) }
      end
    end
    threads.each_with_index do |thread, i|
      expected = Workload.users(12, i).map { |row| ERB::Util.h(row.name) }.join
      assert_equal [expected], thread.value.uniq
    end
  end

  def test_instance_variable_loop_preserves_read_order_and_no_output_cache
    calls = []
    row = Object.new
    row.define_singleton_method(:name) { calls << :name; "revision #{calls.size}" }
    @view.instance_variable_set(:@users, [row, row])
    partial("<%= item.name %>|")
    source = LOOP.sub("rows.each", "@users.each")
    assert_equal "revision 1|revision 2|", render(source)
    assert_equal "revision 3|revision 4|", render(source)
    assert_equal [:name] * 4, calls
  end

  def test_unrecognized_loop_body_stays_on_rails
    partial("<%= item.id %>")
    source = LOOP.sub("<% end %>", "<%= item.name %><% end %>")
    assert_equal reference(source), render(source)
    source = '<%= render partial: "users/item", collection: rows %>'
    assert_equal "456", render(source)
  end

  def test_notification_subscribers_receive_each_nested_event
    partial('<%= render "users/inner", inner: item %>')
    partial("<%= inner.id %>", "inner")
    assert_equal "456", render
    events = []
    subscriber = ->(event) { events << File.basename(event.payload.fetch(:identifier)) }
    ActiveSupport::Notifications.subscribed(subscriber, "render_partial.action_view") do
      assert_equal "456", render
    end
    assert_equal %w[_inner.html.erb _item.html.erb] * 3, events
  end

  def test_localized_child_is_resolved_for_each_request
    partial('<%= render "users/leaf", x: item %>')
    partial("default", "leaf")
    partial("한국어", "leaf", "ko.html")
    assert_equal "default" * 3, render
    korean_view = new_view
    korean_view.lookup_context.send(:_set_detail, :locale, [:ko])
    assert_equal "한국어" * 3, render(view: korean_view)
    assert_equal "default" * 3, render
  end

  def test_nested_exception_with_reserved_internal_names
    partial('<%= render "users/fail", template: item %>')
    partial("before\n<%= template.missing %>", "fail")
    error = assert_raises(ActionView::Template::Error) { render }
    assert_kind_of NoMethodError, error.cause
    assert_equal "_fail.html.erb", File.basename(error.file_name)
    assert_equal "2", error.line_number
    assert_includes error.sub_template_message, "_item.html.erb"
  end

  def test_turbo_and_layouts
    UsersController.rows = @rows
    Workload::HEADERS.each_key do |kind|
      response = Workload.request(kind)
      assert_equal 200, response.status
      expected = ActiveSupport::Notifications.subscribed(->(*) {}, "render_partial.action_view") { Workload.request(kind) }
      assert_equal expected.content_type, response.content_type
      mask = /(<meta name="csrf-token" content=")[\w-]{86}(" \/>)/
      assert_equal expected.body.sub(mask, '\1TOKEN\2'), response.body.sub(mask, '\1TOKEN\2')
    end
  end

  def test_alternate_render_spellings
    partial("<%= item.name %>")
    expected = reference
    ['render "users/item", item:', 'render("users/item", item: item)',
     'render partial: "users/item", locals: { item: item }',
     'render(partial: "users/item", locals: { item: })'].each do |call|
      assert_equal expected, render("<% rows.each do |item| %><%= #{call} %><% end %>")
    end
  end

  def test_partial_link_and_number_expressions_and_override
    partial(%q{<%= link_to item.name, "/users/#{item.id}", data: { turbo_frame: "_top" } %><%= number_to_currency(item.id) %>})
    assert_equal reference, render
    def @view.link_to(*)
      "custom-#{@virtual_path}"
    end
    assert_equal reference, render
    assert_includes render, "custom-users/_item"
  end

  def test_named_route_with_multibyte_label_and_price
    partial(<<~'ERB')
      <%= link_to "주문 #{item.name}", user_path(item.id), data: { turbo_frame: "_top" } %>
      <%= number_to_currency(item.id / 100.0) %>
    ERB
    # These route helpers use the controller request to resolve script_name.
    controller = UsersController.new
    controller.set_request!(ActionDispatch::Request.new(Rack::MockRequest.env_for("http://example.org/")))
    @view = controller.view_context
    @view.lookup_context.prepend_view_paths([@dir])
    result = render
    assert_includes result, 'href="/users/4"'
    assert_includes result, "주문 사용자 4 &amp; Co"
    assert_includes result, "$0.04"
    template = @view.lookup_context.find_template("users/item", [], true, [:item])
    assert template.instance_variable_get(FastErb::Partial::CACHE)
    refute template.instance_variable_get(:@compiled) if FastErb::Buffer.native?
    assert_equal reference, result

    def @view.user_path(id) = "/#{@virtual_path}/#{id}"
    assert_includes render, 'href="/users/_item/4"'
  end

  def test_no_helper_inlining_with_arbitrary_ruby
    ['link_to @title, "/"', 'link_to item.name, path(item)', 'link_to item.name, "#{other}"',
     'number_to_currency(item.id) if enabled', 'number_to_currency(item.id); do_something',
     'number_to_currency(item.id) { yield }', 'link_to item.name, "/", data: {action:}',
     'link_to item.name, user_path(@account)', 'link_to item.name, user_path(item.id, subdomain: tenant)',
     'number_to_currency(item.id / divisor)', 'number_to_currency(item.id / call())'].each do |code|
      assert_nil FastErb::HelperCall.parse(code, "item")
    end
  end

  def test_only_static_link_options_are_shared
    partial(<<~'ERB')
      <%= link_to("상품", "/cart", class: "cart primary", data: { turbo_frame: "cart" }) %>
      <%= link_to item.name, "/show", data: { turbo_frame: "user_#{item.id}" } %>
      <%= link_to item.name, "/other", title: "a\"b & c" %>
    ERB
    actual = render
    assert_equal reference, actual
    @rows.each { |row| assert_includes actual, %(data-turbo-frame="user_#{row.id}") }
    assert_includes actual, 'title="a&quot;b &amp; c"'
    template = @view.lookup_context.find_template("users/item", [], true, [:item])
    literals = template.instance_variable_get(FastErb::Partial::CACHE).last
    assert_equal [{ class: "cart primary", data: { turbo_frame: "cart" } }], literals
    assert_predicate literals.first.fetch(:data), :frozen?
    assert_predicate literals.first.dig(:data, :turbo_frame), :frozen?
  end

  def test_inline_links_retain_dynamic_attributes_and_custom_keyword_calls
    source = <<~'ERB'
      <% rows.each do |item| %>
        <%= link_to "장바구니", "/cart", data: { turbo_frame: "cart" } %>
        <%= link_to(item.name, "/show", data: { turbo_frame: "details" }) %>
        <%= link_to item.name, "/user", data: { turbo_frame: "user_#{item.id}" } %>
      <% end %>
    ERB
    actual = render(source)
    assert_equal ["cart", "details", "user_4", "cart", "details", "user_5", "cart", "details", "user_6"],
                 actual.scan(/data-turbo-frame="([^"]*)"/).flatten
    def @view.link_to(name, url, data:)
      data[:turbo_frame] << "-changed"
      super(name, url, data: data)
    end
    assert_equal actual.gsub(/(data-turbo-frame="[^"]*)"/, '\1-changed"'), render(source)
  end

  def test_collection_spacers_counters_and_alias
    partial("[<%= item.id %>]")
    partial("|", "divider")
    source = '<%= render partial: "users/item", collection: rows, spacer_template: "users/divider" %>'
    assert_equal "[4]|[5]|[6]", render(source)
    partial("<%= row_counter %>/<%= row_iteration.size %>=<%= row.id %>;", "record")
    assert_equal "0/3=4;1/3=5;2/3=6;", render('<%= render partial: "users/record", collection: rows, as: :row %>')
  end

  def test_custom_helper_changes_the_variant_during_iteration
    partial('<% lookup_context.variants = [:mobile] %>first')
    partial("other", "item", "html+mobile")
    assert_equal "firstotherother", render
  end
end
