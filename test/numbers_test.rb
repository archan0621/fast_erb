# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"
require "tmpdir"

class FastErbNumbersTest < Minitest::Test
  METHODS = {
    number_to_currency: :number_to_currency,
    number_with_precision: :number_to_rounded,
    number_to_percentage: :number_to_percentage,
    number_with_delimiter: :number_to_delimited
  }.freeze

  def setup
    @view = UsersController.new.view_context
    delegate = @view.method(:delegate_number_helper_method)
    assert_equal FastErb::Numbers::Helpers, delegate.owner
    @stock = delegate.super_method
    assert_equal ActionView::Helpers::NumberHelper, @stock.owner
    @stock.call(:number_to_currency, 1, {}) # Initialize Rails' lazy translations.
  end

  def compare(helper, value, options = {})
    expected = @stock.call(METHODS.fetch(helper), value, options)
    actual = @view.public_send(helper, value, options)
    signature = ->(s) { [s, s.class, s&.encoding, s&.html_safe?] }
    assert_equal signature.call(expected), signature.call(actual), [helper, value, options].inspect
  end

  def test_integers_and_decimal_boundaries
    assert FastErb::Numbers.currency_format
    values = [
      0, -1, 999, -1000, 100_000, 123_456_789, -10**40, -0.0, 0.005, -0.005, -0.00499, -0.5,
      1.995, 9_999.9999, 1e-17, 1e20, Float::MAX, Float::MIN, BigDecimal("-0"),
      BigDecimal("-0.00499"), BigDecimal("-0.005"), BigDecimal("9007199254740993.125")
    ]
    METHODS.each_key do |helper|
      values.each do |value|
        compare(helper, value)
        compare(helper, value, precision: 0)
        compare(helper, value, precision: 4)
      end
    end
  end

  def test_nonfinite_and_non_numeric_input_preserve_safety
    values = [
      nil, false, Rational(1, 3), Float::NAN, Float::INFINITY, -Float::INFINITY,
      BigDecimal("NaN"), BigDecimal("Infinity"), "123.99", "<img>", "<strong>".html_safe
    ]
    METHODS.each_key do |helper|
      values.each { |value| compare(helper, value) }
      assert_raises(ActionView::Helpers::NumberHelper::InvalidNumberError) do
        @view.public_send(helper, "<img>", raise: true)
      end
    end
  end

  def test_options_and_escaping
    compare(:number_to_currency, -1234.567, unit: "<script>", negative_format: "<%u %n>", separator: "&")
    compare(:number_to_currency, 1234, unit: "<em>Won</em>".html_safe)
    compare(:number_to_currency, 1234, "precision" => 1)
    compare(:number_to_currency, 1234, locale: :en)
    compare(:number_with_delimiter, 1234567, delimiter_pattern: /(\d)(?=(\d\d)+(?!\d))/, delimiter: "<")
    compare(:number_with_precision, 159, significant: true, precision: 2)
    compare(:number_to_percentage, 0.50, strip_insignificant_zeros: true)
    compare(:number_to_percentage, 0.55, round_mode: :down)
    compare(:number_to_currency, 12.00, precision: nil)
  end

  def test_bigdecimal_settings
    BigDecimal.save_rounding_mode do
      BigDecimal.mode(BigDecimal::ROUND_MODE, BigDecimal::ROUND_HALF_EVEN)
      compare(:number_to_currency, BigDecimal("-0.005"))
      compare(:number_to_currency, 1.125)
      compare(:number_with_precision, -1.125, precision: 2)
    end
  end

  def test_currency_cents_and_rounding_boundaries
    # Many exact cent inputs, including 0.29, do not multiply back to a
    # whole number in binary arithmetic. Adjacent values must still round.
    [0, 1, 29, 58, 99, 100, 110, 99999, 100000, 100001, 99999999, 100000000].each do |cents|
      amount = cents / 100.0
      [amount, amount.prev_float, amount.next_float, -amount, amount.to_d(0)].each do |value|
        compare(:number_to_currency, value)
      end
    end
    BigDecimal.save_rounding_mode do
      [BigDecimal::ROUND_CEILING, BigDecimal::ROUND_DOWN, BigDecimal::ROUND_HALF_EVEN].each do |mode|
        BigDecimal.mode(BigDecimal::ROUND_MODE, mode)
        [0.29, 0.29.prev_float, 0.29.next_float, 1.005, 2.675, 999.995,
         BigDecimal("0.010"), BigDecimal("12345.60"), BigDecimal("999.999")].each do |value|
          compare(:number_to_currency, value)
        end
      end
    end
  end

  def test_currency_uses_custom_float_conversion
    original = Float.instance_method(:to_d)
    Float.define_method(:to_d) { |*| BigDecimal("9.87") }
    assert_equal "$9.87", @view.number_to_currency(1.23)
    compare(:number_to_currency, 1.23)
  ensure
    Float.define_method(:to_d, original)
  end

  def test_backend_changes_and_reload
    original = I18n.backend
    I18n.backend = I18n::Backend::Simple.new
    assert_equal "$1.00", @view.number_to_currency(1)
    assert FastErb::Numbers.currency_format
    I18n.backend.store_translations(:en, number: { currency: { format: { unit: "€" } } })
    assert_equal "€1.00", @view.number_to_currency(1)
    I18n.reload!
    assert_equal "$1.00", @view.number_to_currency(1)
  ensure
    I18n.backend = original
  end

  def test_custom_locale
    previous_backend = I18n.backend
    previous_enforcement = I18n.enforce_available_locales
    I18n.backend = I18n::Backend::Simple.new
    I18n.enforce_available_locales = false
    I18n.backend.store_translations(:ko, number: { currency: { format: { unit: "₩", precision: 0 } } })
    I18n.with_locale(:ko) do
      compare(:number_to_currency, 1234)
      assert_equal "₩1,234", @view.number_to_currency(1234)
    end
  ensure
    I18n.backend = previous_backend
    I18n.enforce_available_locales = previous_enforcement
  end

  def test_immutable_korean_and_prefix_currency_layouts
    original = I18n.backend
    enforcement = I18n.enforce_available_locales
    I18n.enforce_available_locales = false
    I18n.backend = I18n::Backend::Simple.new
    I18n.backend.eager_load!
    # Load real YAML so that the I18n backend can freeze its format records.
    defaults = ActiveSupport::NumberHelper::NumberConverter::DEFAULTS
    sections = defaults.slice(:format, :precision, :percentage)
    sections[:format] = sections[:format].merge(round_mode: "default")
    currency = defaults[:currency][:format].except(:negative_format).merge(precision: 0)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "currency.yml")
      locales = { ko: ["원", "%n%u"], prefix: ["₩", "%u%n"], spaced: ["USD", "%n %u"] }
      translations = locales.to_h do |key, (unit, format)|
        settings = sections.merge(currency: { format: currency.merge(unit: unit, format: format) })
        [key, { number: settings }]
      end
      File.write(path, translations.deep_stringify_keys.to_yaml)
      I18n.backend.load_translations(path)
      %i[ko prefix spaced ko].each do |locale|
        I18n.with_locale(locale) do
          assert FastErb::Numbers.currency_format
          [0, 1, -1, 1234, 10**15, -0.4999, -0.5, -0.55, 1234.29, BigDecimal("1234.50"), BigDecimal("1234.567")].each do |value|
            compare(:number_to_currency, value)
            compare(:number_to_currency, value, precision: 2)
          end
        end
      end
      I18n.with_locale(:ko) do
        assert_equal "-1,234원", @view.number_to_currency(-1234)
        I18n.backend.store_translations(:ko, number: { currency: { format: { unit: "₩", format: "%u%n" } } })
        assert_equal "₩1,234", @view.number_to_currency(1234)
      end
    end
  ensure
    I18n.backend = original
    I18n.enforce_available_locales = enforcement
  end

  def test_custom_backend
    original = I18n.backend
    I18n.backend = Class.new(I18n::Backend::Simple) do
      def translate(locale, key, options = {})
        value = super
        key == :"number.currency.format" ? value.merge(unit: "USD ") : value
      end
    end.new
    2.times { assert_equal "USD 1.00", @view.number_to_currency(1) }
  ensure
    I18n.backend = original
  end
end
