class Valuation::Name
  def initialize(valuation_kind, accountable_type)
    @valuation_kind = valuation_kind
    @accountable_type = accountable_type
  end

  # Returns the stable English name persisted for this valuation type.
  def to_s
    case valuation_kind
    when "opening_anchor"
      investment? ? "Opening account value" : "Opening balance"
    when "current_anchor"
      investment? ? "Current account value" : "Current balance"
    else
      investment? ? "Manual value update" : "Manual balance update"
    end
  end

  # Returns the name for a reconciliation that a provider sync left
  # behind (see Account::CurrentBalanceManager#preserve_anchor_as_reconciliation_if_stale).
  def synced_name
    investment? ? "Synced value" : "Synced balance"
  end

  private
    attr_reader :valuation_kind, :accountable_type

    def investment?
      accountable_type == "Investment"
    end
end
