# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"
require "nokogiri"

class FormRoundTripTest < Minitest::Test
  class CheckoutController < ActionController::Base
    protect_from_forgery with: :exception

    FORM = <<~'ERB'
      <%= turbo_frame_tag "checkout" do %>
        <%= form_with url: "/checkout", scope: :cart, data: { turbo_frame: "checkout" } do |f| %>
          <% if @error %><p role="alert"><%= @error %></p><% end %>
          <%= f.text_field :name, value: @name %>
          <%= f.fields_for :address do |address| %>
            <%= address.text_field :city, value: @city %>
          <% end %>
          <%= f.submit "Save & continue" %>
        <% end %>
      <% end %>
    ERB

    def edit
      render inline: FORM
    end

    def update
      @name = params.require(:cart).fetch(:name)
      @city = params.dig(:cart, :address, :city)
      if @city.blank?
        @error = "Missing city for #{@name}"
        render inline: FORM, formats: [:html], status: 422
      else
        render turbo_stream: turbo_stream.replace("checkout", method: :morph) { helpers.tag.p("#{@name} — #{@city}") }
      end
    end
  end

  def setup
    # Use the application's cookie and CSRF middleware without replacing
    # routes on the shared Rails app.
    endpoint = lambda do |env|
      action = env["REQUEST_METHOD"] == "GET" ? :edit : :update
      CheckoutController.action(action).call(env)
    end
    stack = ActionDispatch::MiddlewareStack.new
    stack.use ActionDispatch::Cookies
    stack.use ActionDispatch::Session::CookieStore, key: "_form_round_trip"
    app = stack.build(endpoint)
    @session = ActionDispatch::Integration::Session.new(lambda do |env|
      app.call(Rails.application.env_config.merge(env))
    end)
    @session.host! "example.org"
  end

  def form
    doc = Nokogiri::HTML.fragment(@session.response.body)
    assert_empty doc.css("script")
    doc.at_css("turbo-frame#checkout form[data-turbo-frame=checkout]")
  end

  def submit(token, city)
    @session.post "/checkout", params: {
      authenticity_token: token, cart: { name: %q{"><script>bad()</script>}, address: { city: city } }
    }, headers: { "Accept" => "text/vnd.turbo-stream.html, text/html", "Turbo-Frame" => "checkout" }
  end

  def test_turbo_form_validation_resubmission_and_escaping
    @session.get "/checkout"
    assert_equal 200, @session.response.status
    token = form.at_css('input[name="authenticity_token"]')["value"]
    refute_empty token
    submit(token, "")
    assert_equal 422, @session.response.status
    fields = form
    assert_equal %q{"><script>bad()</script>}, fields.at_css('input[name="cart[name]"]')["value"]
    assert fields.at_css('input[name="cart[address][city]"]')
    assert_includes fields.at_css('[role="alert"]').text, "Missing city"
    submit(fields.at_css('input[name="authenticity_token"]')["value"], "Seoul & Busan")
    assert_equal 200, @session.response.status
    assert_equal "text/vnd.turbo-stream.html", @session.response.media_type
    doc = Nokogiri::HTML.fragment(@session.response.body)
    assert_empty doc.css("script")
    output = doc.at_css('turbo-stream[action="replace"][target="checkout"][method="morph"] template p')
    assert_equal %q{"><script>bad()</script> — Seoul & Busan}, output.text
  end

  def test_rejects_token_from_another_session
    @session.get "/checkout"
    token = form.at_css('input[name="authenticity_token"]')["value"]
    @session.reset!
    assert_raises(ActionController::InvalidAuthenticityToken) { submit(token, "Seoul") }
  end
end
