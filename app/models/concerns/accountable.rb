module Accountable
  extend ActiveSupport::Concern

  TYPES = %w[Depository Investment CreditCard]

  # Define empty hash to ensure all accountables have this defined
  SUBTYPES = {}.freeze

  def self.from_type(type)
    return nil unless TYPES.include?(type)
    type.constantize
  end

  included do
    include Enrichable

    has_one :account, as: :accountable, touch: true
  end

  class_methods do
    def classification
      raise NotImplementedError, "Accountable must implement #classification"
    end

    def icon
      raise NotImplementedError, "Accountable must implement #icon"
    end

    def color
      raise NotImplementedError, "Accountable must implement #color"
    end

    # Given a subtype, look up the label for this accountable type
    def subtype_label_for(subtype, format: :short)
      return nil if subtype.nil?

      self::SUBTYPES.dig(subtype, format == :long ? :long : :short)
    end

    # Convenience method for getting the short label
    def short_subtype_label_for(subtype)
      subtype_label_for(subtype, format: :short)
    end

    # Convenience method for getting the long label
    def long_subtype_label_for(subtype)
      subtype_label_for(subtype, format: :long)
    end

    def subtype_options_for_select
      self::SUBTYPES.keys.map { |subtype| [ long_subtype_label_for(subtype), subtype ] }
    end

    def favorable_direction
      classification == "asset" ? "up" : "down"
    end

    def singular_display_name
      name == "Depository" ? "Cash" : name.titleize
    end

    def display_name
      name == "Depository" ? "Cash" : name.titleize.pluralize
    end

    # Sums the balances of all active accounts of this type.
    def balance_money(family)
      family.accounts.active.where(accountable_type: name).sum(:balance)
    end
  end

  def singular_display_name
    self.class.singular_display_name
  end

  def display_name
    self.class.display_name
  end

  def balance_display_name
    "account value"
  end

  def opening_balance_display_name
    "opening balance"
  end

  def icon
    self.class.icon
  end

  def color
    self.class.color
  end

  def classification
    self.class.classification
  end
end
