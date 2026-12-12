# frozen_string_literal: true

require "ripper"

module FastErb
  # A partial may inline ordinary link and number expressions when arguments
  # depend only on its local or literals. Any control flow, bare helper inside
  # an argument, block, assignment or access to the view uses Rails' _run.
  module HelperCall
    NUMBERS = %i[number_to_currency number_to_percentage number_with_precision number_with_delimiter].freeze

    def self.parse(code, local, literals = nil, inline_index: nil)
      return if code.include?("\n") || !code.match?(/\A\s*(?:link_to|number_)/)
      statements = Ripper.sexp(code)&.last
      return unless statements&.size == 1

      case statements.first
      in [:command, [:@ident, name, _], [:args_add_block, arguments, false]]
      in [:method_add_arg, [:fcall, [:@ident, name, _]], [:arg_paren, [:args_add_block, arguments, false]]]
      else return
      end
      helper = name.to_sym
      return unless helper == :link_to || NUMBERS.include?(helper)
      helpers = [helper]
      return unless arguments.instance_of?(Array)
      if literals && helper == :link_to && arguments.size == 3
        variable = inline_index ? "__fast_erb_links[#{inline_index}]" : "_literals[#{literals.size}]"
        code = hoist_attributes(code, arguments.last, literals, variable)
      end
      if helper == :link_to && arguments.size >= 2
        # A named route needs the same receiver as link_to. Ripper reports
        # byte offsets, including when the link label contains Unicode.
        case arguments[1]
        in [:method_add_arg, [:fcall, [:@ident, route, [1, offset]]],
            [:arg_paren, [:args_add_block, [param], false]]] if route.end_with?("_path")
          return unless field?(param, local)
          helpers << route.to_sym
          unless inline_index
            code = code.dup
            code.bytesplice(offset, 0, "_view.")
          end
          arguments[1] = param
        else
          # A string URL or an ordinary local needs no rewrite.
        end
      end
      return unless arguments.all? { |node| argument?(node, local) }
      [helpers, inline_index ? code.strip : "_view.#{code.strip}"]
    end

    # Only hoist literal string attributes. Interpolated values, escaped
    # strings and dynamic options must still be evaluated for every row.
    def self.hoist_attributes(code, node, literals, variable)
      return code unless node.is_a?(Array) && node.first == :bare_assoc_hash
      pairs = node.last
      options = literal_options(pairs, Tags::NAMES)
      return code unless options
      offset = pairs.first[1][2][1]
      tail = code.byteslice(offset..)
      # Preserve the closing parenthesis of a parenthesized helper call.
      return code unless tail.match?(/\A[\w\s:,'".{}-]+\)?\s*\z/)
      suffix = tail.rstrip.end_with?(")") ? ")" : ""
      literals << options
      code.byteslice(0, offset) + variable + suffix
    end

    def self.literal_options(pairs, names)
      result = {}
      pairs.each do |pair|
        case pair
        in [:assoc_new, [:@label, "data:", _], [:hash, [:assoclist_from_args, nested]]] if names.equal?(Tags::NAMES)
          result[:data] = literal_options(nested, Tags::DATA)
          return unless result[:data]
        in [:assoc_new, [:@label, label, _], [:string_literal, [:string_content, [:@tstring_content, text, _]]]]
          key = label.delete_suffix(":").to_sym
          return unless names.key?(key) && !%i[method href].include?(key) && text.match?(/\A[\w .:-]+\z/)
          result[key] = text.freeze
        else return
        end
      end
      result.freeze if result.size == pairs.size
    end

    def self.field?(node, local)
      case node
      in [:vcall, [:@ident, ^local, _]] |
         [:call, [:vcall, [:@ident, ^local, _]], [:@period, ".", _], [:@ident, _, _]]
        true
      else false
      end
    end

    def self.argument?(node, local)
      case node
      in [:binary, field, :/, [:@float | :@int, _, _]]
        field?(field, local)
      in [:@int | :@tstring_content, _, _]
        true
      in [:string_literal, [:string_content, *parts]]
        parts.all? { |part| argument?(part, local) }
      in [:string_embexpr, [expression]]
        argument?(expression, local)
      in [:bare_assoc_hash, pairs]
        pairs.all? { |pair| argument?(pair, local) }
      in [:hash, [:assoclist_from_args, pairs]]
        pairs.all? { |pair| argument?(pair, local) }
      in [:assoc_new, [:@label, _, _], value]
        argument?(value, local)
      else field?(node, local)
      end
    end

    def self.standard?(view, name)
      if name == :link_to
        defined?(NativeLinks) && view.method(:link_to).owner == NativeLinks && Tags.standard_link?(view)
      elsif name.end_with?("_path")
        routes = view._routes
        routes && view.method(name).owner == routes.named_routes.path_helpers_module &&
          view.method(name).source_location&.first&.end_with?("/routing/route_set.rb")
      else
        view.method(name).owner == ActionView::Helpers::NumberHelper &&
          view.method(:delegate_number_helper_method).owner == Numbers::Helpers
      end
    rescue NameError
      false
    end
  end
end
