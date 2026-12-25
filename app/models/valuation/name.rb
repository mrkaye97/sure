class Valuation::Name
  def initialize(valuation_kind, accountable_type)
    @valuation_kind = valuation_kind
    @accountable_type = accountable_type
  end

  # Returns the stable English name persisted for this valuation type.
  def to_s
    case valuation_kind
    when "opening_anchor"
      opening_anchor_name
    when "current_anchor"
      current_anchor_name
    else
      recon_name
    end
  end

  # Returns the name for a reconciliation that a provider sync left
  # behind (see Account::CurrentBalanceManager#preserve_anchor_as_reconciliation_if_stale).
  def synced_name
    case accountable_type
    when "Property", "Investment", "Vehicle", "OtherAsset" then "Synced value"
    when "Loan" then "Synced principal"
    else "Synced balance"
    end
  end

  private
    attr_reader :valuation_kind, :accountable_type

    # Selects the persisted name for an opening balance valuation.
    def opening_anchor_name
      case accountable_type
      when "Property", "Vehicle"
        "Original purchase price"
      when "Loan"
        "Original principal"
      when "Investment", "OtherAsset"
        "Opening account value"
      else
        "Opening balance"
      end
    end

    # Selects the persisted name for a provider-managed current valuation.
    def current_anchor_name
      case accountable_type
      when "Property", "Vehicle"
        "Current market value"
      when "Loan"
        "Current loan balance"
      when "Investment", "OtherAsset"
        "Current account value"
      else
        "Current balance"
      end
    end

    # Selects the persisted name for a manual reconciliation valuation.
    def recon_name
      case accountable_type
      when "Property", "Investment", "Vehicle", "OtherAsset"
        "Manual value update"
      when "Loan"
        "Manual principal update"
      else
        "Manual balance update"
      end
    end
end
