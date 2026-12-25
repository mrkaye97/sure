class Trade < ApplicationRecord
  include Entryable, Monetizable

  monetize :price
  monetize :fee

  belongs_to :security
  belongs_to :category, optional: true
  # The acquisition a sale says it sold from. Set by the user, never by a
  # provider, so it stays editable on a linked sale.
  belongs_to :lot_source_entry, class_name: "Entry", optional: true

  # Use the same activity labels as Transaction
  ACTIVITY_LABELS = Transaction::ACTIVITY_LABELS.dup.freeze

  # The labels that mean the asset went somewhere else you own rather than
  # being bought or sold.
  #
  # Deliberately NOT `Transaction::INTERNAL_MOVEMENT_LABELS`, which also holds
  # "Exchange". On cash that means a currency exchange and is internal; on a
  # security the label covers currency or security exchanges, and a
  # security-for-security exchange can
  # dispose of an appreciated asset.
  #
  # The two errors are not symmetrical. Listing a movement that was not a sale
  # is visible and correctable; erasing a realized gain is neither — it simply
  # is not there. So only labels that unambiguously preserve ownership are
  # excluded, and an ambiguous one is left where the user can see it.
  INTERNAL_MOVEMENT_LABELS = %w[Transfer Sweep\ In Sweep\ Out].freeze

  # Kept as the provider-facing label for direct wallet transfers. Cost-basis
  # calculations use INTERNAL_MOVEMENT_LABELS so API-created sweeps follow the
  # same ownership-preserving rule.
  TRANSFER_LABEL = "Transfer".freeze

  # The activity badge's "None" sends an empty string.
  normalizes :investment_activity_label, with: ->(label) { label.presence }

  validates :qty, presence: true
  validates :price, :currency, presence: true
  validates :investment_activity_label, inclusion: { in: ACTIVITY_LABELS }, allow_nil: true

  validate :lot_source_entry_must_be_a_lot_choice, if: -> { lot_source_entry_id_changed? && lot_source_entry_id }
  before_validation :drop_lot_source_entry, if: -> { lot_source_entry_id && !lot_source_entry_id_changed? && qty && !disposal? }

  # Trade types for categorization
  def buy?
    qty.positive?
  end

  def sell?
    qty.negative?
  end

  # A sale that can name the lot it sold from.
  def disposal?
    sell? && !internal_movement?
  end

  # A negative quantity that left for another account you own. It looks exactly
  # like a sale — same sign, same shape — and only the label tells them apart.
  def internal_movement?
    INTERNAL_MOVEMENT_LABELS.include?(investment_activity_label)
  end

  # The acquisitions this sale can name as the lot it sold from: buys and
  # transfers-in of its security, in its account, that the replay applies
  # before it (an earlier date, or the same date and entered no later: a
  # purchase stamped with the sale's own created_at replays first, see
  # Holding::PortfolioCache#trades), leaving out a lot sales dated before it had already
  # emptied. Only a sale in an account that sells by fifo has any, since under
  # average a sale relieves every lot pro rata. The choice the sale already
  # holds is always among them, so an edit keeps it, and is replayed only
  # while it names a lot that is still open; a new choice must be open by then.
  def lot_choices
    return Entry.none unless disposal? && entry&.account&.cost_basis_fifo?

    acquisitions = entry.account.entries
      .where(entryable_type: "Trade", entryable_id: Trade.where(security_id: security_id).where("qty > 0").select(:id))
    before_sale = acquisitions
      .where("(entries.date, entries.created_at) <= (:date, :created_at)",
             date: entry.date, created_at: entry.created_at || Time.current)
      .where.not(id: lots_emptied_before_sale)
    before_sale.or(acquisitions.where(id: attribute_in_database(:lot_source_entry_id))).chronological
  end

  class << self
    def build_name(type, qty, ticker)
      prefix = type == "buy" ? "Buy" : "Sell"
      "#{prefix} #{qty.to_d.abs} shares of #{ticker}"
    end
  end

  def unrealized_gain_loss
    return nil unless qty.positive?
    current_price = security.current_price
    return nil if current_price.nil?

    current_value = current_price * qty.abs
    cost_basis = price_money * qty.abs + fee_money

    Trend.new(current: current_value, previous: cost_basis)
  end

  # Set by callers that list many sales: what this sale took from each lot, as
  # HoldingLotDisposal.readable_by_sale gives it, or nil where there is no
  # readable record: the basis then comes from the holding snapshot, or under
  # fifo is unknown. Clears the memo, so a sale measured before the preload
  # does not keep its old figure.
  def preloaded_lot_disposals=(value)
    @preloaded_lot_disposals = value
    remove_instance_variable(:@realized_gain_loss) if defined?(@realized_gain_loss)
  end

  # Set by callers that list many sales: the holdings this sale's basis is read
  # from. Authoritative once set, so an empty list means there is no position
  # to measure against, not that one should be looked up.
  def preloaded_holdings=(value)
    @preloaded_holdings = value
    remove_instance_variable(:@realized_gain_loss) if defined?(@realized_gain_loss)
  end

  # Each disposal's basis position, for a whole set in one query: per trade,
  # its security's latest holding on or before the trade date. Loading the
  # accounts' holdings instead reads a row per security per day of their whole
  # history, which on a long-lived brokerage account is hundreds of thousands.
  def self.preload_basis_holdings(trades)
    return if trades.empty?

    wanted = [ trades.map { |t| t.entry.id }, trades.map { |t| t.entry.account_id },
               trades.map(&:security_id), trades.map { |t| t.entry.date } ]
    holdings = Holding.find_by_sql([ <<~SQL.squish, *wanted ])
      SELECT basis.*, wanted.entry_id AS basis_for_entry_id
      FROM unnest(ARRAY[?]::uuid[], ARRAY[?]::uuid[], ARRAY[?]::uuid[], ARRAY[?]::date[])
        AS wanted(entry_id, account_id, security_id, date)
      CROSS JOIN LATERAL (
        SELECT holdings.* FROM holdings
        WHERE holdings.account_id = wanted.account_id
          AND holdings.security_id = wanted.security_id
          AND holdings.date <= wanted.date
        ORDER BY holdings.date DESC
        LIMIT 1
      ) AS basis
    SQL

    by_entry = holdings.index_by { |holding| holding["basis_for_entry_id"] }
    trades.each { |trade| trade.preloaded_holdings = Array(by_entry[trade.entry.id]) }
  end

  # What #realized_gain_loss reads, for a whole set of sales: each sale's
  # basis snapshot and the lots each fifo sale consumed. The count of queries is fixed only for sales priced from a lot
  # record or a snapshot that stores its cost basis; a sale whose snapshot
  # stores none replays its trades on its own (Holding#avg_cost_before), a few
  # queries each.
  def self.preload_realized_gains(trades)
    return if trades.empty?

    preload_basis_holdings(trades)
    lot_disposals = HoldingLotDisposal.readable_by_sale(trades)
    trades.each { |trade| trade.preloaded_lot_disposals = lot_disposals[trade.entry.id] }
  end

  # Calculates realized gain/loss for sell trades based on avg_cost at time of sale
  # Returns nil for buy trades or when cost basis cannot be determined
  def realized_gain_loss
    return @realized_gain_loss if defined?(@realized_gain_loss)

    @realized_gain_loss = calculate_realized_gain_loss
  end

  # Trades are always excluded from expense budgets
  # They represent portfolio management, not living expenses
  def excluded_from_budget?
    true
  end


  private

    # Acquisitions whose lot is now empty and was emptied before this sale:
    # no sale dated on or after it took anything from the lot.
    #
    # A transfer out consumes lots without recording a disposal, so once one
    # replays at or after this sale an empty lot no longer says when it was
    # emptied. Nothing is excluded then: a lot that turns out to be empty
    # falls back to the account's method when the sale replays.
    def lots_emptied_before_sale
      later_transfers_out = on_or_after_sale(
        entry.account.entries.where(entryable_type: "Trade",
          entryable_id: Trade.where(security_id: security_id, investment_activity_label: INTERNAL_MOVEMENT_LABELS)
                             .where("qty < 0").select(:id))
      )
      return HoldingLot.none.select(:source_entry_id) if later_transfers_out.exists?

      later_disposals = on_or_after_sale(
        HoldingLotDisposal.joins(:sale_entry).where(account_id: entry.account_id).where.not(lot_source_entry_id: nil)
      )
      HoldingLot.derived.where(account_id: entry.account_id, qty: 0)
        .where.not(source_entry_id: later_disposals.select(:lot_source_entry_id))
        .select(:source_entry_id)
    end

    # Entries replay by date, then in the order they were entered (see
    # Holding::PortfolioCache#trades), so a same-day entry made earlier has
    # already run by the time this sale does. `scope` must expose `entries`.
    def on_or_after_sale(scope)
      if entry.persisted?
        scope.where("(entries.date, entries.created_at, entries.id) >= (:date, :created_at, :id)",
                    date: entry.date, created_at: entry.created_at, id: entry.id)
      else
        scope.where("(entries.date, entries.created_at) >= (:date, :created_at)",
                    date: entry.date, created_at: Time.current)
      end
    end

    # Only a disposal names a lot: an edit that turns it into a buy or an
    # internal movement lets the stored lot go. A lot named in the same edit
    # is left for lot_source_entry_must_be_a_lot_choice to refuse.
    def drop_lot_source_entry
      self.lot_source_entry_id = nil
    end

    def lot_source_entry_must_be_a_lot_choice
      errors.add(:lot_source_entry, :invalid) unless lot_choices.exists?(id: lot_source_entry_id)
    end

    # The position the disposal is measured against: the latest snapshot for
    # this security on or before the disposal's date.
    #
    # Uses preloaded holdings when the caller set them, and treats a
    # defined-but-empty preload as authoritative rather than falling back to a
    # query. The answer never depends on the order the caller's array happens
    # to be in: two snapshots on the latest date (another currency, as a
    # security remap can leave) resolve to the account's currency, then the
    # lower id, the same rule as Trade.preload_basis_holdings.
    # Not memoised: `realized_gain_loss` already is, and a memo here would hold
    # a holding selected before a caller set `@preloaded_holdings`.
    def basis_holding
      if defined?(@preloaded_holdings)
        candidates = (@preloaded_holdings || []).select { |h| h.security_id == security_id && h.date <= entry.date }
        latest = candidates.map(&:date).max
        tied = candidates.select { |h| h.date == latest }
        tied.one? ? tied.first : tied.min_by { |h| [ h.currency == entry.account.currency ? 0 : 1, h.id ] }
      else
        entry.account.holdings
          .where(security_id: security_id)
          .where("date <= ?", entry.date)
          .order(date: :desc)
          .first
      end
    end

    def lot_disposals
      return @preloaded_lot_disposals if defined?(@preloaded_lot_disposals)

      HoldingLotDisposal.readable_by_sale([ self ])[entry.id]
    end

    # The cost of the lots this sale consumed, :unknown when one of them has
    # no cost, or nil when there is no record covering the whole sale.
    def disposed_lots_cost
      disposals = lot_disposals
      return nil if disposals.blank? || disposals.sum(BigDecimal("0"), &:qty) != qty.abs
      return :unknown if disposals.any? { |disposal| disposal.unit_cost.nil? }

      Money.new(disposals.sum(BigDecimal("0")) { |disposal| disposal.qty * disposal.unit_cost }, disposals.first.currency)
    end

    # The position's average cost just before the sale, applied to the units
    # sold. A sale that closes the position leaves a snapshot with nothing held
    # and no basis, so the cost has to come from the trades before the sale.
    # Average cost does not move on a sale, so where the snapshot has a figure
    # it is the same one. Where it has none, the replay up to the sale is the
    # figure, and also the right one when trades fall between the snapshot's
    # date and the sale, so the history is replayed once rather than through
    # the snapshot's date first.
    def snapshot_cost
      holding = basis_holding
      return unless holding

      avg_cost = holding.stored_avg_cost || holding.avg_cost_before(entry)
      avg_cost * qty.abs if avg_cost
    end

    def calculate_realized_gain_loss
      return nil unless sell?
      # Moving an asset to another account you own realises nothing. Without
      # this the cost basis is compared against the day's price and the
      # difference is booked as a gain the user never made.
      return nil if internal_movement?

      # Under fifo the snapshot is the open lots' mean after the sale, not the
      # cost of the lots it consumed, so without a record covering the sale the
      # gain is unknown rather than priced off the snapshot.
      cost_basis = disposed_lots_cost || (snapshot_cost unless entry.account.cost_basis_fifo?)

      return nil unless cost_basis.is_a?(Money)

      # A disposal's fee is what selling cost, so it comes off the proceeds.
      Trend.new(current: price_money * qty.abs - fee_money, previous: cost_basis)
    end
end
