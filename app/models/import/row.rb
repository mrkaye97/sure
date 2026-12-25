class Import::Row < ApplicationRecord
  belongs_to :import, counter_cache: true

  validates :amount, numericality: true, allow_blank: true
  validates :currency, presence: true

  validate :date_valid
  validate :required_columns
  validate :currency_is_valid
  validate :trade_activity_valid, if: -> { import.is_a?(TradeImport) }

  scope :ordered, -> { order(:source_row_number, :id) }

  def date_iso
    raise Import::InvalidRowDataError, Import.blank_date_error_message if date.blank?

    Date.strptime(date, import.date_format).iso8601
  end

  def signed_amount
    if import.type == "TradeImport"
      price.to_d * apply_trade_signage_convention(qty.to_d)
    else
      apply_transaction_signage_convention(amount.to_d)
    end
  end

  def update_and_sync(params)
    assign_attributes(params)
    save!(validate: false)
    import.sync_mappings
  end

  private
    # In the Sure system, positive quantities == "inflows"
    def apply_trade_signage_convention(value)
      value * (import.signage_convention == "inflows_positive" ? 1 : -1)
    end

    # In the Sure system, positive amounts == "outflows", so we must reverse signage
    def apply_transaction_signage_convention(value)
      if import.amount_type_strategy == "signed_amount"
        value * (import.signage_convention == "inflows_positive" ? -1 : 1)
      elsif import.amount_type_strategy == "custom_column"
        legacy_identifier = import.amount_type_inflow_value
        selected_identifier =
          if import.amount_type_identifier_value.present?
            import.amount_type_identifier_value
          else
            legacy_identifier
          end

        inflow_treatment =
          if import.amount_type_inflow_value.in?(%w[inflows_positive inflows_negative])
            import.amount_type_inflow_value
          elsif import.signage_convention.in?(%w[inflows_positive inflows_negative])
            import.signage_convention
          else
            "inflows_positive"
          end

        if entity_type == selected_identifier
          value * (inflow_treatment == "inflows_positive" ? -1 : 1)
        else
          value * (inflow_treatment == "inflows_positive" ? 1 : -1)
        end
      else
        raise "Unknown amount type strategy for import: #{import.amount_type_strategy}"
      end
    end

    def trade_activity_valid
      return if entity_type.blank?

      unless TradeImport::ACCEPTED_LABELS.include?(entity_type.strip.downcase)
        errors.add(:entity_type, :unsupported_trade_activity)
        return
      end

      if TradeImport.amount_label_for(entity_type) && amount.blank?
        errors.add(:amount, :required_for_trade_activity)
      end
    end

    def required_columns
      import.required_column_keys.each do |required_key|
        next if required_key.in?(%i[qty price]) && income_trade_row?

        errors.add(required_key, "is required") if self[required_key].blank?
      end
    end

    # Income and fee rows import with no quantity or price, so neither is required.
    def income_trade_row?
      import.is_a?(TradeImport) && TradeImport.amount_label_for(entity_type).present?
    end

    def date_valid
      return if date.blank?

      parsed_date = Date.strptime(date, import.date_format) rescue nil

      if parsed_date.nil?
        errors.add(:date, "must exactly match the format: #{import.date_format}")
        return
      end

      min_date = Entry.min_supported_date
      max_date = Date.current

      if parsed_date < min_date || parsed_date > max_date
        errors.add(:date, "must be between #{min_date} and #{max_date}")
      end
    end

    def currency_is_valid
      errors.add(:currency, "must be USD") if currency.present? && currency != "USD"
    end
end
