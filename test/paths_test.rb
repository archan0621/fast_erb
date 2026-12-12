# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class PathsTest < Minitest::Test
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
