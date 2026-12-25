class Balance::SyncCache
  # start_date skips entries before it; only safe when the caller seeds balances from a persisted prior day.
  def initialize(account, start_date: nil)
    @account = account
    @start_date = start_date
  end

  # Every entry the calculation uses, in date order: settled, without split
  # parents or future-dated ones, which must not affect the balance until
  # their date arrives (see Entry#scheduled?).
  def entries
    @entries ||= entries_scope.to_a
  end

  def get_valuation(date)
    entries_by_date[date]&.find { |e| e.valuation? }
  end

  def get_holdings_value(date)
    holdings_value_by_date[date] || 0
  end

  def get_entries(date)
    entries_by_date[date]&.select { |e| e.transaction? || e.trade? } || []
  end

  private
    attr_reader :account

    def entries_by_date
      @entries_by_date ||= entries.group_by(&:date)
    end

    def holdings_value_by_date
      @holdings_value_by_date ||= account.holdings.group(:date).sum(:amount)
    end

    # An amortized charge counts whole on its own date, not through its monthly
    # parts, because that is when the money left the account.
    def entries_scope
      scope = account.entries.excluding_pending
        .merge(Entry.excluding_split_parents.or(Entry.amortized))
        .where("entries.parent_entry_id IS NULL OR entries.parent_entry_id NOT IN (?)", account.entries.amortized.select(:id))
        .where(date: ..Date.current).includes(:entryable).order(:date)
      @start_date ? scope.where(date: @start_date..) : scope
    end
end
