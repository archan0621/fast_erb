# frozen_string_literal: true

require "ripper"

module FastErb
  # A partial may inline ordinary link and number expressions when arguments
  # depend only on its local or literals. Any control flow, bare helper inside
  # an argument, block, assignment or access to the view uses Rails' _run.
  module HelperCall
    NUMBERS = %i[number_to_currency number_to_percentage number_with_precision number_with_delimiter].freeze

    def self.parse(code, local)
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
      helper if arguments.all? { |node| argument?(node, local) }
    end

    def self.argument?(node, local)
      case node
      in [:vcall, [:@ident, ^local, _]]
        true
      in [:call, [:vcall, [:@ident, ^local, _]], [:@period, ".", _], [:@ident, _, _]]
        true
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
      else false
      end
    end

    def self.standard?(view, name)
      if name == :link_to
        defined?(NativeLinks) && view.method(:link_to).owner == NativeLinks && Tags.standard_link?(view)
      else
        view.method(name).owner == ActionView::Helpers::NumberHelper &&
          view.method(:delegate_number_helper_method).owner == Numbers::Helpers
      end
    rescue NameError
      false
    end
  end
end
