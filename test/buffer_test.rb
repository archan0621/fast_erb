# frozen_string_literal: true

ENV["FAST_ERB"] = "1"
require_relative "../benchmark/app"
require "minitest/autorun"

class BufferTest < Minitest::Test
  def setup
    ActionView::Base # trigger the Action View load hook for standalone test runs
  end

  def write_with_rails(buffer, name, value)
    write = buffer.method(name)
    write = write.super_method if FastErb::Buffer.native? && write.owner == FastErb::NativeBuffer
    write.call(value)
  end

  def test_native_selection
    if ENV["FAST_ERB_DISABLE_NATIVE"] == "1" || RUBY_ENGINE != "ruby"
      refute FastErb::Buffer.native?
    elsif FastErb::Buffer.native?
      assert_equal FastErb::NativeBuffer, ActionView::OutputBuffer.instance_method(:append=).owner
    else
      skip "Run ruby extconf.rb && make in ext/fast_erb to test native writes"
    end
  end

  def test_escaped_and_raw_writes_match_rails
    unsafe = "<broken>".html_safe
    unsafe.upcase!
    values = [nil, false, true, 0, -238, 44, (1 << 62) - 1, -(1 << 62), 10**50, 1.25, :hello,
              "<>&\"'", "사용자 👀 &\u0000\n", "<strong>ok</strong>".html_safe, unsafe, "x>y".b]
    FastErb::Buffer::WRITES.each do |name|
      expected = ActionView::OutputBuffer.new
      actual = ActionView::OutputBuffer.new
      values.each do |v|
        write_with_rails(expected, name, v)
        assert_same actual, actual.public_send(name, v)
        assert_equal expected.raw_buffer, actual.raw_buffer
        assert_equal expected.encoding, actual.encoding
      end
      assert actual.to_s.html_safe?
    end
  end

  def test_custom_string_conversions_and_aliases
    trusted = +"<p>&"
    trusted.define_singleton_method(:html_safe?) { true }
    nil_like = +"<p>&"
    nil_like.define_singleton_method(:nil?) { true }
    converted = +"initial"
    converted.define_singleton_method(:to_s) { "<converted>" }
    subclass = Class.new(String) do
      def to_s = "override &"
    end
    special = "<strong>unsafe</strong>".html_safe
    special.define_singleton_method(:html_safe?) { false }
    [trusted, nil_like, converted, subclass.new("abc"), special].each do |value|
      FastErb::Buffer::WRITES.each do |method|
        expected = ActionView::OutputBuffer.new
        actual = ActionView::OutputBuffer.new
        write_with_rails(expected, method, value)
        actual.public_send(method, value)
        assert_equal expected.raw_buffer, actual.raw_buffer
      end
    end
  end

  def test_capture_and_aliasing
    output = ActionView::OutputBuffer.new("a<b")
    assert_equal "one&amp;2", output.capture { output << "one&"; output.concat(2) }
    output.append = output.raw_buffer
    assert_equal "a<ba&lt;b", output.to_s
    output.raw_buffer.freeze
    assert_raises(FrozenError) { output << "x" }
  end

  def test_boundary_lengths_and_byte_values
    strings = ["a" * 31, (0..255).to_a.pack("C*").force_encoding("UTF-8")]
    [0, 1, 15, 16, 31, 32, 33, 63, 64, 65, 171, 1023, 1024, 1025, 8192].each do |len|
      %w[& < > " '].each do |s|
        strings << "x" * len + s + "y" * 65
        strings << s * len
      end
    end
    random = Random.new(159)
    100.times { strings << random.bytes(random.rand(0..4096)).force_encoding("UTF-8") }
    strings.each do |input|
      expected = ActionView::OutputBuffer.new
      actual = ActionView::OutputBuffer.new
      write_with_rails(expected, :append=, input)
      actual.append = input
      assert_equal expected.raw_buffer, actual.raw_buffer
      assert_equal expected.raw_buffer.valid_encoding?, actual.raw_buffer.valid_encoding?
    end
  end

  def test_non_utf8_and_replacement_raw_buffer
    ["<hey>".encode("UTF-16LE"), "<ß>".encode("ISO-8859-1"), "a\xFF<".b].each do |input|
      [true, false].each do |binary|
        result = [true, false].map do |reference|
          buf = ActionView::OutputBuffer.new("기존")
          buf.force_encoding("ASCII-8BIT") if binary
          reference ? write_with_rails(buf, :append=, input) : buf.public_send(:append=, input)
          [buf.raw_buffer, buf.encoding]
        rescue Encoding::CompatibilityError => error
          [error.class, error.message]
        end
        assert_equal result.first, result.last
      end
    end

    buf = ActionView::OutputBuffer.new
    buf.raw_buffer.define_singleton_method(:<<) { |s| super("specific:#{s}") }
    buf << "<unsafe>"
    assert_equal "specific:&lt;unsafe&gt;", buf.raw_buffer
  end
end
