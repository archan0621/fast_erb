# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"
require "active_record"

class AttributesTest < Minitest::Test
  class Label < ActiveRecord::Type::String
    def deserialize(value)
      "label-#{super}"
    end
  end

  class Record < ActiveRecord::Base
    self.abstract_class = true
    establish_connection(adapter: "sqlite3", database: ":memory:")
  end

  class Team < Record
    has_many :people
  end

  class Person < Record
    belongs_to :team
    attribute :label, Label.new
    alias_attribute :nickname, :name
    def name
      "Dr. #{super}"
    end
  end

  def setup
    @view = UsersController.new.view_context
    db = Record.connection
    unless db.table_exists?(:people)
      db.create_table(:teams) { |t| t.string :title }
      db.create_table(:people) do |t|
        t.string :name, :description, :email, :role, :label
        t.boolean :active
        t.references :team
      end
    end
    Team.delete_all
    Person.delete_all
    team = Team.create!(title: "Engineering")
    3.times { |i| Person.create!(name: "A&#{i}", active: i.odd?, label: "X", team: team) }
  end

  def test_loaded_columns_missing_columns_and_defaults
    if FastErb::Buffer.native? && ENV["FAST_ERB_DISABLE_ATTRIBUTES"] != "1"
      assert_equal FastErb::NativeAttributes, ActiveModel::LazyAttributeSet.instance_method(:fetch_value).owner
    end
    row = Person.select(:id, :name, :label, :active, :role).first
    assert_equal "Dr. A&0", row.name
    assert_equal "A&0", row[:name]
    assert_equal "A&0", row.read_attribute(:nickname)
    assert_equal "label-X", row.label
    2.times { assert_equal false, row.active }
    2.times { assert_nil row.role }
    assert_raises(ActiveModel::MissingAttributeError) { row.email }
    assert_equal "missing-email", row.read_attribute(:email) { |field| "missing-#{field}" }
    assert_nil row.read_attribute(:nonexistent)
  end

  def test_preserves_type_deserialization_mutation_and_dirty_tracking
    row = Person.first
    row[:name] << "!"
    assert_predicate row, :name_changed?
    row.active = true
    assert_equal true, row.active
    assert_equal [false, true], row.changes.fetch("active")
    assert_equal "A&0!", row.attributes["name"]
    row.reload
    assert_equal "Dr. A&0", row.name
    assert_equal false, row.active
    assert_equal "label-X", row.label
    assert_includes row.accessed_fields, "label"
  end

  def test_string_copy_preserves_encoding_and_original
    original = "긴 문자열 & 이름 " * 10
    Person.first.update!(name: original)
    row = Person.first
    # Reading through read_attribute_before_type_cast would materialize the
    # attribute before the first fetch, skipping the lazy path under test.
    attrs = row.instance_variable_get(:@attributes)
    raw = attrs.instance_variable_get(:@values).fetch("name").freeze
    name = row[:name]
    assert_equal original, name
    assert_equal raw.encoding, name.encoding
    refute_same raw, name
    assert_same name, row.read_attribute(:nickname)
    name.replace("other")
    assert_equal original, raw
    assert_equal original, row.name_was
    assert_equal original, row.reload[:name]
  end

  def test_unloaded_relation_preload_and_query_count
    relation = Person.includes(:team).order(:id)
    sql = []
    callback = ->(event) { sql << event.payload[:sql] if event.payload[:sql].start_with?("SELECT") }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      html = @view.render(inline: '<% people.each do |person| %><%= render "users/user", user: person %><% end %>',
                          locals: { people: relation })
      assert_equal 3, html.scan('id="user_').length
      assert_includes html, "Dr. A&amp;0"
      assert_equal ["Engineering"] * 3, relation.map { |row| row.team.title }
    end
    assert_equal 2, sql.size, sql.inspect
  end
end
