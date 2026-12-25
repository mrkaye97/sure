# Realised profit and loss over time: what a set of investment accounts
# actually crystallised, and in which month.
#
# This is not a return figure. A return answers "how did the money perform";
# this answers "what was realised, and when".
#
# Two rules, each taken from code that already applies it:
#
# 1. A transfer out is not a sale. Both carry a negative `qty`, so a bare
#    `qty < 0` filter books the market value of a position the user moved
#    between their own accounts as a realised gain. Trade::
#    INTERNAL_MOVEMENT_LABELS lists the labels that preserve ownership, and it
#    is deliberately narrower than Transaction's: "Exchange" on a security can
#    dispose of an appreciated asset, so it stays in.
#
# 2. A disposal with no measurable gain is not a zero gain.
#    Trade#realized_gain_loss returns nil when the cost basis is unknown; folding that to
#    0 drags a total toward zero with no sign that anything is missing. Those
#    disposals are excluded and counted.
#
# A disposal is a sell trade on an entry that is not excluded: an excluded
# entry is left out of reports, as InvestmentStatement::Totals and the
# Reports card's realised list leave it out. The gain is the one
# Trade#realized_gain_loss gives: in an account that sells by fifo, the cost
# of the lots the sale consumed; otherwise the holding's average cost at the
# time of the sale. A fifo sale whose stored lots do not add up to its
# position (HoldingLot.in_partition) has no readable record of what it
# consumed, so its gain is unknown and it is excluded, as the
# Reports card leaves it out, rather than priced off the snapshot.
#
class Portfolio::RealizedGains
  # One calendar month of realised activity. `losses` is a positive
  # magnitude; `net` carries the sign.
  Bucket = Data.define(:month, :gains, :losses, :trade_count) do
    def net
      gains - losses
    end
  end

  attr_reader :accounts, :period, :active_until_dates

  # `active_until_dates` is `{ account_id => last_active_date }` for disabled
  # accounts, the shape Balance::ChartSeriesBuilder takes as
  # `account_active_until_dates`: a disposal after that date does not count.
  # Values may be anything with `to_date` (a Date or an ISO string): the
  # builder accepts both, as it hands them to SQL as JSON.
  def initialize(accounts:, period:, active_until_dates: {})
    @accounts = Array(accounts)
    @period = period
    @active_until_dates = (active_until_dates || {}).compact.transform_keys(&:to_s).transform_values(&:to_date)
  end

  # Months with realised activity, oldest first. A month with no disposals is
  # absent rather than a zero: an empty month and a break-even month are
  # different facts.
  def buckets
    @buckets ||= measured_rows
      .group_by { |row| row[:date].beginning_of_month }
      .sort_by(&:first)
      .map { |month, rows| build_bucket(month, rows) }
  end

  def total_gains
    @total_gains ||= buckets.sum(BigDecimal(0), &:gains)
  end

  def total_losses
    @total_losses ||= buckets.sum(BigDecimal(0), &:losses)
  end

  def net
    total_gains - total_losses
  end

  def trade_count
    @trade_count ||= buckets.sum(0, &:trade_count)
  end

  # Disposals left out of every total because their gain is unknown: no cost
  # basis at or before the sale.
  def excluded_trade_count
    gains.count { |_trade, gain| gain.nil? }
  end

  # True when there is anything to report, excluded disposals included: a
  # period whose every disposal was unmeasurable has no buckets, and that is
  # exactly the case a caller must not hide.
  def any?
    buckets.any? || excluded_trade_count.positive?
  end

  private
    def build_bucket(month, rows)
      Bucket.new(
        month: month,
        gains: rows.sum(BigDecimal(0)) { |row| row[:amount].positive? ? row[:amount] : BigDecimal(0) },
        losses: rows.sum(BigDecimal(0)) { |row| row[:amount].negative? ? -row[:amount] : BigDecimal(0) },
        trade_count: rows.size
      )
    end

    def measured_rows
      @measured_rows ||= gains.filter_map do |trade, gain|
        { date: trade.entry.date, amount: gain.value.amount } if gain
      end
    end

    def gains
      @gains ||= sell_trades.map { |trade| [ trade, trade.realized_gain_loss ] }
    end

    def sell_trades
      return [] if account_ids.empty?

      trades = Trade
        .joins(:entry)
        .where(entries: { account_id: account_ids, date: period.date_range, excluded: false })
        .where("trades.qty < 0")
        # Rule 1, in SQL so these are never loaded. Trade#realized_gain_loss
        # independently returns nil for them; neither check is load-bearing
        # alone.
        .where(
          "trades.investment_activity_label IS NULL OR trades.investment_activity_label NOT IN (?)",
          Trade::INTERNAL_MOVEMENT_LABELS
        )
        .includes(entry: :account)
        .to_a
        .reject { |trade| after_cutoff?(trade) }

      Trade.preload_realized_gains(trades)
      trades
    end

    # A disabled account stops contributing on its cut-off date, as it stops
    # contributing to the balance series.
    def after_cutoff?(trade)
      cutoff = active_until_dates[trade.entry.account_id.to_s]
      cutoff.present? && trade.entry.date > cutoff
    end

    def account_ids
      @account_ids ||= accounts.map(&:id)
    end
end
