# frozen_string_literal: true

# Each case is a real Rails action with an HTML ERB view. Inline the original
# fixture mechanically to compare partial dispatch against identical HTML.
module Cases
  def self.inline(name)
    File.read(File.join(__dir__, "views/users/#{name}.html.erb")).gsub(
      /<%= render "users\/(\w+)", \w+: @?\w+ %>/
    ) { inline("_#{$1}") }
  end

  PLAIN = inline("index").sub("users.each", "@users.each")
  LINK = '<%= link_to user.name, "/users/#{user.id}", data: {turbo_frame: "_top"} %>'
  CURRENCY = '<%= number_to_currency(user.id) %>'
  HELPERS = PLAIN.sub('<a href="/users/<%= user.id %>" data-turbo-frame="_top"><%= user.name %></a>', LINK)
                 .sub("<%= user.role %>", CURRENCY)
  raise "invalid comparison" if PLAIN.include?("render ") || !HELPERS.include?(LINK) || !HELPERS.include?(CURRENCY)

  def self.loop(body)
    "<% @users.each do |user| %>#{body}\n<% end %>"
  end

  VIEWS = {
    "plain" => PLAIN,
    "escape" => loop("<%= user.description %><%= user.name %><%= user.email %>"),
    "integer" => loop('<article id="item_<%= user.id %>"><%= user.id %></article>'),
    "links" => loop(LINK),
    "routes" => loop(%q{<%= link_to user.name, user_path(user.id) %>}),
    "translate" => loop(%q{<%= t("bench.label") %><%= user.id %>}),
    "localize" => loop(%q{<%= l(user, format: :short) %>}),
    "time_tag" => loop("<%= time_tag(user) %>"),
    "currency" => loop(CURRENCY),
    "decimal" => loop("<%= number_to_currency(user.id / 100.0) %>"),
    "delimit" => loop("<%= number_with_delimiter(user.id) %>"),
    "tags" => loop('<%= tag.span(user.name, class: "name") %><%= content_tag(:b, user.email) %>'),
    "helpers" => HELPERS,
    "frames" => loop('<%= turbo_frame_tag "user_#{user.id}" do %><%= user.name %><% end %>'),
    "streams" => loop('<%= turbo_stream.update "user_#{user.id}" do %><%= user.name %><% end %>'),
    "collection" => '<%= render partial: "users/user", collection: @users %>',
    "mixed" => loop('<%= render "users/mixed_row", user: user %>'),
    "ar_fields" => PLAIN,
    "ar_relation" => File.read(File.join(__dir__, "views/users/index.html.erb"))
  }.freeze
  MIXED_ROW = "<section>#{LINK} #{CURRENCY}</section>"
  COMBINED = {
    "priced" => loop('<%= render "users/priced_user", user: user %>'),
    "priced_inline" => loop(File.read(File.join(__dir__, "views/users/_priced_user.html.erb")))
  }.freeze
end
