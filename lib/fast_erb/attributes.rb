# frozen_string_literal: true

module FastErb
  module Attributes
    def self.install!
      return unless defined?(NativeAttributes) && ENV["FAST_ERB_DISABLE_ATTRIBUTES"] != "1"

      ActiveSupport.on_load(:active_record) do
        next unless ActiveRecord::VERSION::STRING == "8.1.2"
        next unless defined?(ActiveRecord::Result::IndexedRow) && defined?(ActiveModel::LazyAttributeSet)

        row = ActiveRecord::Result::IndexedRow
        set = ActiveModel::LazyAttributeSet
        next unless row.instance_method(:fetch).source_location&.first&.end_with?("/active_record/result.rb")
        next unless set.instance_method(:fetch_value).source_location&.first&.end_with?("/attribute_set/builder.rb")

        NativeAttributes.register_indexed_row(row, FastErb::Attributes.stock_string_type)
        set.prepend(NativeAttributes)
      end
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
