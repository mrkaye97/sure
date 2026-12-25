require "test_helper"

class Balance::LinkedInvestmentSeriesNormalizerTest < ActiveSupport::TestCase
  test "pending transactions do not establish supported balance history" do
    account = families(:empty).accounts.create!(
      name: "Linked Investment",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )
    pending_date = 5.days.ago.to_date
    posted_date = 2.days.ago.to_date

    account.entries.create!(
      date: pending_date,
      name: "Pending Transaction",
      amount: 100,
      currency: "USD",
      source: "plaid",
      entryable: Transaction.new(extra: { "plaid" => { "pending" => true } })
    )
    account.entries.create!(
      date: posted_date,
      name: "Posted Transaction",
      amount: 100,
      currency: "USD",
      source: "plaid",
      entryable: Transaction.new
    )

    start_date = Balance::LinkedInvestmentSeriesNormalizer
      .send(:common_supported_history_start_date, [ account.id ])

    assert_equal posted_date, start_date
  end

  test "trim_to_supported_history drops the points before the common supported start" do
    account = families(:empty).accounts.create!(name: "Linked Investment", balance: 0, currency: "USD", accountable: Investment.new)
    account.entries.create!(date: 3.days.ago.to_date, name: "Deposit", amount: -100, currency: "USD", source: "plaid", entryable: Transaction.new)
    values = (0..5).map do |offset|
      date = 5.days.ago.to_date + offset
      Series::Value.new(
        date: date,
        date_formatted: date.to_s,
        value: Money.new(offset, "USD"),
        trend: Trend.new(current: Money.new(offset, "USD"), previous: Money.new([ offset - 1, 0 ].max, "USD"), favorable_direction: "up")
      )
    end
    series = Series.new(start_date: values.first.date, end_date: values.last.date, interval: "1 day", values: values, favorable_direction: "up")

    trimmed = Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: [ account.id ])

    assert_equal 3.days.ago.to_date, trimmed.start_date
    assert_equal 4, trimmed.values.size
    assert_equal series.end_date, trimmed.end_date

    # The point that survives the trim has nothing before it any more, so it
    # must not keep reporting a change against the point that was removed.
    assert_equal trimmed.values.first.value, trimmed.values.first.trend.previous
    assert trimmed.values.first.trend.direction.flat?

    # An unlinked account (no sourced entries, no provider holdings) has no
    # supported-history start, so the series is returned untouched.
    manual = families(:empty).accounts.create!(name: "Manual", balance: 0, currency: "USD", accountable: Investment.new)
    assert_same series, Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: [ manual.id ])
  end

  # The sparkline's aggregate goes through the same trim, so it must still
  # drop the leading points, and the totals it renders (first and last value,
  # read by Series#trend) are those of the trimmed points.
  test "aggregate_account_ids trims the aggregate to the common supported start" do
    account = families(:empty).accounts.create!(name: "Linked Investment", balance: 0, currency: "USD", accountable: Investment.new)
    (0..5).each do |offset|
      account.balances.create!(date: 5.days.ago.to_date + offset, balance: offset * 100, currency: "USD", start_non_cash_balance: offset * 100)
    end
    account.entries.create!(date: 3.days.ago.to_date, name: "Deposit", amount: -100, currency: "USD", source: "plaid", entryable: Transaction.new)
    period = Period.custom(start_date: 5.days.ago.to_date, end_date: Date.current)

    series = Balance::LinkedInvestmentSeriesNormalizer.aggregate_account_ids(
      account_ids: [ account.id ], currency: "USD", period: period, favorable_direction: "up"
    )

    assert_equal 3.days.ago.to_date, series.start_date
    assert_equal (3.days.ago.to_date..Date.current).to_a, series.values.map(&:date)
    assert_equal Money.new(200, "USD"), series.trend.previous
    assert_equal Money.new(500, "USD"), series.trend.current
  end

  # The sparkline aggregate starts where every linked account has history;
  # only the family investment series opt into the earliest start.
  test "aggregate_account_ids keeps the latest common start across several brokers" do
    older = families(:empty).accounts.create!(name: "Older Broker", balance: 0, currency: "USD", accountable: Investment.new)
    newer = families(:empty).accounts.create!(name: "Newer Broker", balance: 0, currency: "USD", accountable: Investment.new)
    (0..5).each do |offset|
      date = 5.days.ago.to_date + offset
      older.balances.create!(date: date, balance: 100, currency: "USD", start_non_cash_balance: 100)
      newer.balances.create!(date: date, balance: 200, currency: "USD", start_non_cash_balance: 200)
    end
    older.entries.create!(date: 4.days.ago.to_date, name: "Deposit", amount: -100, currency: "USD", source: "plaid", entryable: Transaction.new)
    newer.entries.create!(date: 2.days.ago.to_date, name: "Deposit", amount: -200, currency: "USD", source: "plaid", entryable: Transaction.new)
    period = Period.custom(start_date: 5.days.ago.to_date, end_date: Date.current)

    series = Balance::LinkedInvestmentSeriesNormalizer.aggregate_account_ids(
      account_ids: [ older.id, newer.id ], currency: "USD", period: period, favorable_direction: "up"
    )

    assert_equal 2.days.ago.to_date, series.start_date
    assert_equal (2.days.ago.to_date..Date.current).to_a, series.values.map(&:date)
  end

  test "trim_to_supported_history starts at the latest or the earliest broker's history" do
    older = families(:empty).accounts.create!(name: "Older Broker", balance: 0, currency: "USD", accountable: Investment.new)
    newer = families(:empty).accounts.create!(name: "Newer Broker", balance: 0, currency: "USD", accountable: Investment.new)
    manual = families(:empty).accounts.create!(name: "Manual", balance: 0, currency: "USD", accountable: Investment.new)
    older.entries.create!(date: 4.days.ago.to_date, name: "Deposit", amount: -100, currency: "USD", source: "plaid", entryable: Transaction.new)
    newer.entries.create!(date: 2.days.ago.to_date, name: "Deposit", amount: -200, currency: "USD", source: "plaid", entryable: Transaction.new)
    values = (0..5).map do |offset|
      date = 5.days.ago.to_date + offset
      Series::Value.new(date: date, date_formatted: date.to_s, value: Money.new(offset, "USD"),
        trend: Trend.new(current: Money.new(offset, "USD"), previous: Money.new(offset, "USD"), favorable_direction: "up"))
    end
    series = Series.new(start_date: values.first.date, end_date: values.last.date, interval: "1 day", values: values, favorable_direction: "up")
    ids = [ older.id, newer.id, manual.id ]

    common = Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: ids)
    earliest = Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: ids, history_start: :earliest)

    assert_equal 2.days.ago.to_date, common.start_date
    assert_equal 4.days.ago.to_date, earliest.start_date
    assert_equal (4.days.ago.to_date..Date.current).to_a, earliest.values.map(&:date)
    assert earliest.values.first.trend.direction.flat?

    assert_same series, Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: [ manual.id ], history_start: :earliest)
    assert_raises(ArgumentError) do
      Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(series, account_ids: ids, history_start: :bogus)
    end
  end

  test "common_supported_history_start_date ignores unlinked manual accounts in mixed portfolio" do
    linked_account = families(:empty).accounts.create!(
      name: "Linked Investment",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )
    manual_account = families(:empty).accounts.create!(
      name: "Manual Investment",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )

    linked_activity_date = 20.days.ago.to_date
    manual_anchor_date = 5.days.ago.to_date

    linked_account.entries.create!(
      date: linked_activity_date,
      name: "Trade",
      amount: 100,
      currency: "USD",
      source: "snaptrade",
      entryable: Transaction.new
    )
    manual_account.set_opening_anchor_balance(balance: 50, date: manual_anchor_date)

    start_date = Balance::LinkedInvestmentSeriesNormalizer
      .send(:common_supported_history_start_date, [ linked_account.id, manual_account.id ])

    assert_equal linked_activity_date, start_date
  end

  test "common_supported_history_start_date returns nil when no accounts have provider history" do
    manual_account = families(:empty).accounts.create!(
      name: "Manual Investment",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )
    manual_account.set_opening_anchor_balance(balance: 50, date: 5.days.ago.to_date)

    start_date = Balance::LinkedInvestmentSeriesNormalizer
      .send(:common_supported_history_start_date, [ manual_account.id ])

    assert_nil start_date
  end

  test "common_supported_history_start_date prefers trade date over later valuation" do
    account = families(:empty).accounts.create!(
      name: "Linked Investment Trade First",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )
    trade_date = 2.years.ago.to_date
    later_valuation_date = 6.months.ago.to_date

    account.entries.create!(
      date: trade_date,
      name: "Early Trade",
      amount: 50,
      currency: "USD",
      source: "snaptrade",
      entryable: Transaction.new
    )

    account.entries.create!(
      date: later_valuation_date,
      name: "Reconciliation Valuation",
      amount: 500,
      currency: "USD",
      source: "snaptrade",
      entryable: Valuation.new(kind: "reconciliation")
    )

    start_date = Balance::LinkedInvestmentSeriesNormalizer
      .send(:common_supported_history_start_date, [ account.id ])

    assert_equal trade_date, start_date
  end

  test "normalizer leaves series untouched for unlinked accounts" do
    account = families(:empty).accounts.create!(
      name: "Unlinked Account",
      balance: 0,
      currency: "USD",
      accountable: Investment.new
    )
    assert account.unlinked?

    raw_series = Series.new(
      start_date: 5.years.ago.to_date,
      end_date: Date.current,
      interval: "1 month",
      values: [
        Series::Value.new(date: 5.years.ago.to_date, date_formatted: "", value: Money.new(0, "USD")),
        Series::Value.new(date: Date.current, date_formatted: "", value: Money.new(100, "USD"))
      ],
      favorable_direction: account.favorable_direction
    )

    normalizer = Balance::LinkedInvestmentSeriesNormalizer.new(account: account, series: raw_series)
    assert_same raw_series, normalizer.normalize
  end

  private
    def linked_investment_account
      account = families(:empty).accounts.create!(name: "Linked", balance: 0, currency: "USD", accountable: Investment.new)
      coinstats_item = account.family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
      account.account_providers.create!(provider: coinstats_item.coinstats_accounts.create!(name: "Provider", currency: "USD"))
      account
    end

    def add_activity(account, date:, amount: 100, source: nil)
      account.entries.create!(date: date, name: "Activity", amount: amount, currency: "USD", source: source, entryable: Transaction.new)
    end

    def assert_supported_start(date, account)
      starts = [
        Balance::LinkedInvestmentSeriesNormalizer.supported_history_start_date(account),
        Balance::LinkedInvestmentSeriesNormalizer.supported_history_start_for([ account.id ], :common)
      ]
      assert_equal [ date, date ], starts
    end

    def normalize_series(account, view, points)
      values = points.map { |date, amount| Series::Value.new(date: date, date_formatted: "", value: Money.new(amount, "USD")) }
      series = Series.new(start_date: points.keys.first, end_date: points.keys.last, interval: "1 day", values: values,
                          favorable_direction: account.favorable_direction)

      Balance::LinkedInvestmentSeriesNormalizer.new(account: account, series: series, view: view).normalize
    end
end
