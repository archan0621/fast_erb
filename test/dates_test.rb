# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class FastErbDatesTest < Minitest::Test
  def setup
    @view = UsersController.new.view_context
    @stock = @view.method(:time_tag).super_method
    @now = Time.utc(2026, 12, 12, 23, 59, 59)
  end

  def test_stock_catalog_uses_strftime_and_preserves_output
    I18n.l(@now)
    assert_equal FastErb::Dates::Localize, @view.method(:l).owner
    assert_equal FastErb::Dates::TimeTag, @view.method(:time_tag).owner
    assert_equal "%d %b %H:%M", FastErb::Dates.pattern(@now, :short)
    values = [
      Date.new(-44, 2, 1), Date.new(2024, 2, 29), @now, @now.getlocal("+05:45"),
      Time.utc(-44, 2, 1), Time.utc(12345, 12, 31).getlocal("-03:30"), @now.getlocal("+00:00"),
      @now.in_time_zone("Asia/Seoul"), DateTime.new(2026, 7, 17, 3, 2, 1, "-04:00"),
      Time.utc(2025, 11, 2, 5, 59).in_time_zone("America/New_York"),
      Time.utc(2025, 11, 2, 6, 1).in_time_zone("America/New_York")
    ]
    values.each do |obj|
      assert_equal I18n.localize(obj), @view.l(obj)
      [:short, :long, :default, "%a %A %b %B %p %Z %z"].each do |fmt|
        expected = I18n.localize(obj, format: fmt)
        assert_equal expected, @view.l(obj, format: fmt)
        assert_equal expected, @view.localize(obj, format: fmt)
        assert_equal expected.encoding, @view.l(obj, format: fmt).encoding
        assert_equal @stock.call(obj, format: fmt), @view.time_tag(obj, format: fmt)
      end
      assert_equal @stock.call(obj), @view.time_tag(obj)
      assert @view.time_tag(obj).html_safe?
    end
  end

  def test_options_blocks_and_errors
    assert_equal "missing", @view.l(nil, default: "missing")
    assert_raises(ArgumentError) { @view.l(nil) }
    assert_raises(I18n::MissingTranslationData) { @view.l(@now, format: :nonexistent) }
    assert_equal I18n.localize(@now, locale: :en), @view.l(@now, locale: :en)
    assert_equal @stock.call(@now, "custom <text>"), @view.time_tag(@now, "custom <text>")
    assert_equal @stock.call(@now) { @view.tag.b("block") }, @view.time_tag(@now) { @view.tag.b("block") }
    attrs = { format: :short, datetime: "<custom>", class: "time", data: { turbo_frame: "_top" } }
    expected = attrs.dup
    assert_equal @stock.call(@now, expected), @view.time_tag(@now, attrs)
    assert_equal expected, attrs
    assert_raises(FrozenError) { @view.time_tag(@now, { format: :short }.freeze) }
  end

  def test_custom_time
    def @now.strftime(format) = "fmt=#{format}"
    assert_equal I18n.localize(@now, format: :long), @view.l(@now, format: :long)
    assert_equal @stock.call(@now), @view.time_tag(@now)
  end

  def test_content_tag_customization_after_first_call
    @view.time_tag(@now)
    def @view.content_tag(...) = "custom:#{super}".html_safe
    assert_equal @stock.call(@now), @view.time_tag(@now)
  end

  def test_custom_formatter_never_supplies_raw_html
    @view.time_tag(@now)
    def @now.singleton_methods(*) = []
    def @now.strftime(*) = "<script>unsafe()</script>"
    def @now.iso8601 = %q{"onerror="bad"}
    def @now.utc? = false
    assert_equal @stock.call(@now), @view.time_tag(@now)
    refute_includes @view.time_tag(@now), "<script>"
    assert_includes @view.time_tag(@now), "&quot;"
  end

  def test_changed_catalog_and_backend
    previous = I18n.backend
    I18n.backend = I18n::Backend::Simple.new
    @view.l(@now)
    assert_equal I18n.l(@now, format: :short), @view.l(@now, format: :short)
    I18n.backend.store_translations(:en, time: { formats: { short: "<year> %Y" } })
    assert_equal "<year> 2026", @view.l(@now, format: :short)
    assert_equal @stock.call(@now, format: :short), @view.time_tag(@now, format: :short)
    I18n.backend.reload!
    assert_equal I18n.l(@now, format: :short), @view.l(@now, format: :short)
    custom = Class.new(I18n::Backend::Simple) do
      def localize(*) = "custom & localized"
    end
    I18n.backend = custom.new
    assert_equal "custom & localized", @view.l(@now, format: :short)
    assert_equal @stock.call(@now), @view.time_tag(@now)
  ensure
    I18n.backend = previous
  end

  def test_switching_locales_with_different_month_names
    previous = I18n.backend
    enforce = I18n.enforce_available_locales
    I18n.enforce_available_locales = false
    I18n.backend = I18n::Backend::Simple.new
    @view.l(@now)
    I18n.backend.store_translations(:ko, time: { formats: { short: "%b %d일" } },
      date: { abbr_month_names: [nil, *(1..12).map { |i| "#{i}월" }] })
    I18n.with_locale(:ko) do
      assert_equal "12월 12일", @view.l(@now, format: :short)
      assert_equal @stock.call(@now, format: :short), @view.time_tag(@now, format: :short)
    end
    assert_equal I18n.l(@now, format: :short), @view.l(@now, format: :short)
  ensure
    I18n.backend = previous
    I18n.enforce_available_locales = enforce
  end
end
