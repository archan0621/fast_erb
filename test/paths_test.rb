# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class PathsTest < Minitest::Test
  def request_view
    controller = UsersController.new
    request = ActionDispatch::Request.new(Rack::MockRequest.env_for("https://example.org/"))
    request.routes = Rails.application.routes
    controller.set_request!(request)
    controller.view_context
  end

  def test_request_paths_keep_mounts_options_and_encoding
    view = request_view
    assert_equal "/users/1", view.user_path(1)
    assert_equal "/users/-2", view.user_path(-2)
    if FastErb::Buffer.native?
      assert_kind_of Array, view.instance_variable_get(:@_fast_erb_path_context)
    end
    path = view.user_path(42)
    assert_equal Encoding::UTF_8, path.encoding
    path << "/local"
    assert_equal "/users/42", view.user_path(42)
    assert_equal "/users/42.json?q=x#top", view.user_path(42, format: :json, q: "x", anchor: "top")
    assert_equal "https://example.org/users/42", view.user_url(42)
    assert_equal "/users/42/", view.user_path(42, trailing_slash: true)
    assert_equal "/users/a%2Fb", view.user_path("a/b")
    view.request.script_name = "/tenant-a"
    assert_equal "/tenant-a/users/42", view.user_path(42)
    assert_equal "/users/42", request_view.user_path(42)
    view.request.script_name = "/tenant-b/"
    assert_equal "/tenant-b/users/42", view.user_path(42)
    view.request.script_name = ""
    assert_equal "/users/42", view.user_path(42)
  end

  def test_request_paths_follow_overridden_url_options
    view = request_view
    3.times { assert_equal "/users/10", view.user_path(10) }
    controller = view.controller
    def controller.url_options
      super.merge(script_name: "/custom")
    end
    assert_equal "/custom/users/10", view.user_path(10)
    def view.url_options
      super.merge(script_name: "/override")
    end
    assert_equal "/override/users/10", view.user_path(10)
    other_view = request_view
    def other_view.url_options
      super.merge(params: { account: "new" })
    end
    3.times { assert_equal "/users/10?account=new", other_view.user_path(10) }
  end

  def test_simple_paths_and_nonstandard_ids
    @routes = Rails.application.routes
    helper = @routes.url_helpers
    route = @routes.named_routes[:user]
    [1, -2, "1.2", "a/b?c=d", "a & b", "한글 🎁", "a\nb", "a#%27", :symbol].each do |value|
      expected = route.format(id: value.to_param)
      actual = helper.user_path(value)
      assert_equal expected, actual
      assert_equal expected.encoding, actual.encoding
    end
    assert_raises(ActionController::UrlGenerationError) { helper.user_path("") }
    assert_equal "/users/4.json?sort=name#top", helper.user_path(4, format: :json, sort: :name, anchor: "top")
    assert_equal "/app/users/5", helper.user_path(5, script_name: "/app")
    assert_equal "https://example.org/users/6", helper.user_url(6, host: "example.org", protocol: :https)
  end

  def test_nested_optional_segments_are_unchanged
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      get "/:account/blog/:id", to: "users#show", as: :entry
      get "/files/:id(/preview)", to: "users#show", as: :file
      get "/items/:id/edit", to: "users#show", as: :edit_item
    end
    assert_equal "/a/blog/2", routes.url_helpers.entry_path("a", 2)
    assert_equal "/items/42/edit", routes.url_helpers.edit_item_path(42)
    assert_equal routes.named_routes[:file].format(id: "4"), routes.url_helpers.file_path(4)
  end
end
