# frozen_string_literal: true

module FastErb
  module Attributes
    def self.install!
      return unless defined?(NativeAttributes) && ENV["FAST_ERB_DISABLE_ATTRIBUTES"] != "1"

      ActiveSupport.on_load(:active_record) do
        next unless defined?(ActiveRecord::Result::IndexedRow) && defined?(ActiveModel::LazyAttributeSet)

        row = ActiveRecord::Result::IndexedRow
        set = ActiveModel::LazyAttributeSet
        next unless Compatibility.signature?(row, :fetch, :req) &&
                    Compatibility.signature?(set, :fetch_value, :req, :block) &&
                    FastErb::Attributes.compatible_layout?(row, set)
        next unless row.instance_method(:fetch).source_location&.first&.end_with?("/active_record/result.rb")
        next unless set.instance_method(:fetch_value).source_location&.first&.end_with?("/attribute_set/builder.rb")

        NativeAttributes.register_indexed_row(row, FastErb::Attributes.stock_string_type)
        set.prepend(NativeAttributes)
      end
    end

    # The C reader uses these ivars. Exercise a detached row and the
    # additional-type override without touching a database or an app model.
    def self.compatible_layout?(row, set)
      return false unless row.instance_method(:initialize).source_location&.first&.end_with?("/active_record/result.rb") &&
                          set.instance_method(:initialize).source_location&.first&.end_with?("/attribute_set/builder.rb")
      return false unless Compatibility.signature?(row, :initialize, :req, :req) &&
                          Compatibility.signature?(set, :initialize, :req, :req, :req, :req, :opt)
      indexes = { "n" => 0 }
      values = ["42"]
      record = row.new(indexes, values)
      types = { "n" => ActiveModel::Type::String.new }
      extra = { "n" => ActiveModel::Type::Integer.new }
      attrs = set.new(record, types, extra, {})
      record.instance_variable_get(:@column_indexes).equal?(indexes) &&
        record.instance_variable_get(:@row).equal?(values) &&
        attrs.instance_variable_get(:@values).equal?(record) &&
        attrs.instance_variable_get(:@types).equal?(types) &&
        attrs.instance_variable_get(:@additional_types).equal?(extra) &&
        attrs.instance_variable_get(:@attributes).instance_of?(Hash) &&
        attrs.fetch_value("n") == 42 && attrs.instance_variable_get(:@casted_values) == { "n" => 42 }
    rescue NameError, ArgumentError, TypeError
      false
    end

    def self.stock_string_type
      type = ActiveModel::Type::String
      return unless String.method(:new).owner == Class && String.instance_method(:initialize).source_location.nil?
      return unless %i[deserialize cast].all? do |name|
        method = type.instance_method(name)
        method.owner == ActiveModel::Type::Value && method.source_location&.first&.end_with?("/active_model/type/value.rb")
      end
      cast = type.instance_method(:cast_value)
      type if cast.owner == type && cast.source_location&.first&.end_with?("/active_model/type/string.rb")
    end
  end
end
