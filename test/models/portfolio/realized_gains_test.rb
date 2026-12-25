require "test_helper"

class Portfolio::RealizedGainsTest < ActiveSupport::TestCase
  include SqlQueryCapture

  setup do
    @family = families(:empty)
    @account = create_account
    @march = Date.new(2026, 3, 10)
    @april = Date.new(2026, 4, 14)
    @period = Period.custom(start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 12, 31))
  end

  # Hand-computable: a basis of 100 a share, 2 sold at 150 is a gain of 100,
  # and 1 sold at 130 a month later is 30. The second disposal is in another
  # month so the buckets have to separate rather than merge into one total.
  test "a sale is bucketed in the month it was realised" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 2, price: 150
    sell_trade account: @account, date: @april, qty: 1, price: 130

    buckets = realized.buckets

    assert_equal [ Date.new(2026, 3, 1), Date.new(2026, 4, 1) ], buckets.map(&:month)
    assert_equal BigDecimal(100), buckets.first.gains
    assert_equal BigDecimal(0), buckets.first.losses
    assert_equal BigDecimal(30), buckets.second.gains
    assert_equal BigDecimal(130), realized.net
    assert_equal 2, realized.trade_count
  end

  # A pass that fails partway must leave nothing memoized, so the next read
  # measures again instead of returning the failed pass's empty result.
  test "a measurement that raises is retried, not remembered as empty" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 2, price: 150
    gains = realized

    gains.stubs(:sell_trades).raises(ActiveRecord::StatementInvalid, "db down")
    assert_raises(ActiveRecord::StatementInvalid) { gains.net }
    gains.unstub(:sell_trades)

    assert_equal BigDecimal(100), gains.net, "the retry measures the sale the failed pass never recorded"
  end

  # A transfer out carries the same negative qty as a sale. Nothing was
  # disposed of, so there is no month and no figure, and nothing excluded.
  test "a transfer out is not a realised sale" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 2, price: 150, label: "Transfer"

    assert_empty realized.buckets
    assert_equal 0, realized.trade_count
    assert_equal 0, realized.excluded_trade_count,
                 "a movement that realised nothing is not a disposal this class failed to measure"
  end

  # "Exchange" on a security can dispose of an appreciated asset, so it is not
  # an internal movement for a trade and its gain is reported.
  test "a security exchange is still a disposal" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 2, price: 150, label: "Exchange"

    assert_equal BigDecimal(100), realized.net
  end

  # Folding this case to 0 drags a total toward zero with nothing to say so.
  test "a sale with no determinable cost basis is excluded and counted" do
    holding_snapshot account: @account, date: @march, cost_basis: nil
    sell_trade account: @account, date: @march, qty: 2, price: 150

    assert_empty realized.buckets
    assert_equal BigDecimal(0), realized.net
    assert_equal 1, realized.excluded_trade_count
  end

  # A period whose every disposal was unmeasurable has no buckets, and that is
  # exactly the case a caller must not hide.
  test "a period whose only disposals are all excluded still reports itself" do
    holding_snapshot account: @account, date: @march, cost_basis: nil
    sell_trade account: @account, date: @march, qty: 2, price: 150

    assert_empty realized.buckets
    assert realized.any?, "the exclusion must still be reportable"
  end

  test "a portfolio with no disposals at all reports nothing" do
    assert_not realized.any?
    assert_equal 0, realized.excluded_trade_count
  end

  # `losses` is a positive magnitude and `net` carries the sign.
  test "a disposal below cost is a loss, reported as a magnitude with a negative net" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 2, price: 60

    bucket = realized.buckets.sole

    assert_equal BigDecimal(0), bucket.gains
    assert_equal BigDecimal(80), bucket.losses
    assert_equal BigDecimal(-80), bucket.net
    assert_equal BigDecimal(-80), realized.net
  end

  test "gains and losses in one month are reported separately" do
    other = create_security
    holding_snapshot account: @account, date: @march, cost_basis: 100
    holding_snapshot account: @account, date: @march, cost_basis: 100, security: other
    sell_trade account: @account, date: @march, qty: 2, price: 150
    sell_trade account: @account, date: @march, qty: 1, price: 60, security: other

    bucket = realized.buckets.sole

    assert_equal BigDecimal(100), bucket.gains
    assert_equal BigDecimal(40), bucket.losses
    assert_equal BigDecimal(60), bucket.net
    assert_equal 2, bucket.trade_count
  end

  # Without the preload, each disposal looks up its own holding. Asserting
  # equality rather than a number: the constant is the claim.
  test "the query count does not grow with the number of disposals" do
    seed_disposals(2)
    few = capture_sql_queries { measure_fully(realized) }.size

    seed_disposals(4)
    many = capture_sql_queries { measure_fully(realized) }.size

    assert_equal 6, realized.trade_count, "the fixture must actually grow, or this proves nothing"
    assert_equal few, many, "2 disposals and 6 must cost the same number of queries"
  end

  # A snapshot with no stored basis prices its sale from the buys before it:
  # six securities, each bought at 100 and one share sold at 150, is 50 a
  # sale, so 300. The per-sale replay is not batched (we-promise/sure#5872).
  test "disposals with no stored cost basis are priced from the buys behind them" do
    6.times do |i|
      security = create_security
      buy_trade account: @account, date: @march - 30, qty: 5, price: 100, security: security
      holding_snapshot account: @account, date: @march, cost_basis: nil, security: security
      sell_trade account: @account, date: @march + i + 1, qty: 1, price: 150, security: security
    end

    gains = realized

    assert_equal 6, gains.trade_count, "every disposal must be measured from its buys"
    assert_equal BigDecimal(300), gains.net
  end

  # A disposal whose snapshot stores its cost basis prices the sale from it
  # and does not replay the buys behind it. One without a stored basis does
  # replay them, a few queries per sale (Holding#avg_cost_before). The stored
  # 110 differs from the buys' 100, so the gain shows which figure was used.
  test "the query count does not grow with disposals whose stored cost basis has buys behind it" do
    seed = lambda do |count|
      @seeded ||= 0
      count.times do
        security = create_security
        date = @march + (@seeded += 1)
        buy_trade account: @account, date: @march - 30, qty: 5, price: 100, security: security
        holding_snapshot account: @account, date: @march, cost_basis: 110, security: security
        sell_trade account: @account, date: date, qty: 1, price: 150, security: security
      end
    end

    seed.call(2)
    few = capture_sql_queries { measure_fully(realized) }.size

    seed.call(4)
    gains = realized
    many = capture_sql_queries { measure_fully(gains) }.size

    assert_equal 6, gains.trade_count, "every disposal must be measured, or this proves nothing"
    assert_equal BigDecimal(240), gains.net, "the stored basis prices each sale, not the buys behind it"
    assert_equal few, many, "2 disposals and 6 with a stored basis must cost the same number of queries"
  end

  # Under fifo each sale's basis is what it took from each lot, which
  # Trade#realized_gain_loss looks up per sale unless the set is preloaded.
  test "the query count does not grow with fifo disposals" do
    @account.update!(cost_basis_method: "fifo")
    seed_fifo_disposals(2)
    # Once untimed, so a first-touch query cannot land in "few" alone. Its
    # repeats would then come from the query cache, so that is cleared; the
    # seeding below clears it for "many".
    measure_fully(realized)
    ActiveRecord::Base.connection.clear_query_cache
    few = capture_sql_queries { measure_fully(realized) }.size

    seed_fifo_disposals(4)
    gains = realized
    queries = capture_sql_queries { measure_fully(gains) }

    assert_equal 6, gains.trade_count, "every fifo disposal must be measured, or this proves nothing"
    assert_equal few, queries.size, "2 fifo disposals and 6 must cost the same number of queries"
    assert_equal 1, queries.count { |sql| sql.include?(%("holding_lot_disposals")) }, "one preload, not one per sale"
  end

  test "a fifo sale's gain is the cost of the lots it consumed" do
    @account.update!(cost_basis_method: "fifo")
    buy_trade account: @account, date: @march - 20, qty: 60, price: 12
    buy_trade account: @account, date: @march - 10, qty: 40, price: 20
    sell_trade account: @account, date: @march, qty: 10, price: 25
    sell_trade account: @account, date: @march, qty: 60, price: 25
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    # 10 x (25 - 12) from the oldest lot, then 50 x (25 - 12) + 10 x (25 - 20).
    # Priced off the snapshot (the 30 left, at 20) it would be 70 x (25 - 20).
    gains = realized
    assert_equal 2, gains.trade_count
    assert_equal BigDecimal(830), gains.net
  end

  # Stored lots that no longer add up to the position say nothing reliable
  # about what a sale consumed, and under fifo the snapshot's average is not
  # that cost either, so the gain is unknown rather than priced off it.
  test "a fifo sale whose lots do not add up to its position is excluded as gain unknown" do
    @account.update!(cost_basis_method: "fifo")
    security = seed_fifo_disposals(1).first
    assert_equal 1, realized.trade_count, "the sale must measure while its lots add up, or this proves nothing"

    @account.holdings.where(security: security).order(date: :desc, id: :asc).first.update_columns(qty: 7)

    gains = realized
    assert_equal 0, gains.trade_count
    assert_equal 1, gains.excluded_trade_count
  end

  # A sale is measured against its security's latest snapshot on or before
  # the sale, so that is the only holding row worth loading.
  test "each sale loads only its own basis snapshot" do
    (0..9).each { |offset| holding_snapshot account: @account, date: @march - offset, cost_basis: 100 }
    sell_trade account: @account, date: @march, qty: 2, price: 150

    gains = realized
    loaded = 0
    counter = ->(*, payload) { loaded += payload[:record_count] if payload[:class_name] == "Holding" }
    ActiveSupport::Notifications.subscribed(counter, "instantiation.active_record") { measure_fully(gains) }

    assert_equal BigDecimal(100), gains.net, "the sale must be measured, or this proves nothing"
    assert_equal 1, loaded, "one snapshot for one sale, not the position's whole history"
  end

  # A disabled account stops contributing on its cut-off date.
  test "a disposal after an account's cut-off date does not count" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 1, price: 150
    sell_trade account: @account, date: @april, qty: 2, price: 150

    gains = Portfolio::RealizedGains.new(
      accounts: [ @account ], period: @period, active_until_dates: { @account.id => @march }
    )

    assert_equal BigDecimal(50), gains.net, "the March sale counts and the April one does not"
  end

  # Balance::ChartSeriesBuilder takes its cut-off dates as Dates or ISO
  # strings, since it hands them to SQL as JSON. Compared raw, a String
  # cut-off raised on the first disposal.
  test "a cut-off date given as an ISO string is honoured" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade account: @account, date: @march, qty: 1, price: 150
    sell_trade account: @account, date: @april, qty: 2, price: 150

    gains = Portfolio::RealizedGains.new(
      accounts: [ @account ], period: @period, active_until_dates: { @account.id => @march.iso8601 }
    )

    assert_equal BigDecimal(50), gains.net, "the March sale counts and the April one does not"
  end

  # An excluded entry is left out of reports: InvestmentStatement::Totals and
  # the Reports card's realised list both filter entries.excluded = false.
  # The kept sale shows the excluded one would otherwise have added 100.
  test "an excluded disposal is not realised" do
    holding_snapshot account: @account, date: @march, cost_basis: 100
    sell_trade(account: @account, date: @march, qty: 2, price: 150).update!(excluded: true)
    sell_trade account: @account, date: @april, qty: 1, price: 130

    assert_equal [ Date.new(2026, 4, 1) ], realized.buckets.map(&:month)
    assert_equal BigDecimal(30), realized.net
    assert_equal 0, realized.excluded_trade_count, "an excluded entry is not a disposal this class failed to measure"
  end

  # A provider-synced holding often carries no cost_basis; its average cost
  # then comes from the buy trades behind it (Holding#calculate_avg_cost).
  # 5 bought at 100, 2 sold at 150: a gain of 100, not gain_unknown.
  test "a holding with no stored cost basis measures its gain from the buys behind it" do
    buy_trade account: @account, date: @march - 30, qty: 5, price: 100
    holding_snapshot account: @account, date: @march, cost_basis: nil
    sell_trade account: @account, date: @march, qty: 2, price: 150

    assert_equal BigDecimal(100), realized.net
    assert_equal 0, realized.excluded_trade_count
  end

  test "a disposal outside the period does not count" do
    holding_snapshot account: @account, date: Date.new(2025, 11, 1), cost_basis: 100
    sell_trade account: @account, date: Date.new(2025, 11, 4), qty: 2, price: 150
    sell_trade account: @account, date: @march, qty: 1, price: 150

    assert_equal [ Date.new(2026, 3, 1) ], realized.buckets.map(&:month)
  end

  test "another account's disposals do not count" do
    other = create_account
    holding_snapshot account: other, date: @march, cost_basis: 100
    sell_trade account: other, date: @march, qty: 2, price: 150

    assert_not realized.any?
  end

  private
    def realized
      build_gains(@account)
    end

    def build_gains(account)
      Portfolio::RealizedGains.new(accounts: [ account ], period: @period)
    end

    # Reads every derived figure, so the capture covers the whole query path.
    def measure_fully(gains)
      gains.buckets
      gains.excluded_trade_count
      gains.net
    end

    # n securities, each with a stored basis and one sale.
    def seed_disposals(count)
      @seeded ||= 0
      count.times do
        security = create_security
        date = @march + (@seeded += 1)
        holding_snapshot account: @account, date: @march, cost_basis: 100, security: security
        sell_trade account: @account, date: date, qty: 1, price: 150, security: security
      end
    end

    # n securities in a fifo account, each bought once and sold in part on
    # its own day, materialized so each sale has a readable lot record.
    # Returns the securities it created.
    def seed_fifo_disposals(count)
      @seeded ||= 0
      securities = Array.new(count) do
        security = create_security
        date = @march + (@seeded += 1)
        buy_trade account: @account, date: @march - 20, qty: 10, price: 12, security: security
        sell_trade account: @account, date: date, qty: 4, price: 25, security: security
        security
      end
      Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
      securities
    end

    def create_account(currency: "USD")
      @family.accounts.create!(
        name: "Brokerage #{SecureRandom.hex(3)}", balance: 0, cash_balance: 0,
        currency: currency, accountable: Investment.new
      )
    end

    def create_security
      Security.create!(ticker: "RG#{SecureRandom.hex(4)}", name: "Realised gains security")
    end

    def security_under_test
      @security_under_test ||= create_security
    end

    def sell_trade(account:, date:, qty:, price:, currency: nil, label: "Sell", security: nil)
      currency ||= account.currency
      account.entries.create!(
        name: "Sell", date: date, amount: BigDecimal((-qty.abs * price).to_s), currency: currency,
        entryable: Trade.new(
          security: security || security_under_test, qty: -qty.abs, price: price,
          currency: currency, investment_activity_label: label
        )
      )
    end

    def buy_trade(account:, date:, qty:, price:, security: nil)
      account.entries.create!(
        name: "Buy", date: date, amount: BigDecimal((qty * price).to_s), currency: account.currency,
        entryable: Trade.new(
          security: security || security_under_test, qty: qty, price: price,
          currency: account.currency, investment_activity_label: "Buy"
        )
      )
    end

    # A snapshot with an explicit per-share basis, so a test's gain is
    # hand-computable. `cost_basis: nil` with no buy trades behind it is the
    # case where the basis cannot be determined.
    def holding_snapshot(account:, date:, cost_basis:, security: nil, currency: nil)
      account.holdings.create!(
        security: security || security_under_test, date: date, qty: 5, price: 150,
        amount: BigDecimal(750), currency: currency || account.currency, cost_basis: cost_basis
      )
    end
end
