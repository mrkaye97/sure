require "test_helper"

class Balance::SyncCacheTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @account = @family.accounts.create!(
      name: "Test Account",
      accountable: Investment.new,
      currency: "USD",
      balance: 1000
    )
  end

  test "excludes pending transactions while retaining posted transactions and non-transaction entries" do
    pending = @account.entries.create!(
      date: Date.current,
      name: "Pending Transaction",
      amount: 100,
      currency: "USD",
      entryable: Transaction.new(extra: { "plaid" => { "pending" => true } })
    )
    posted = @account.entries.create!(
      date: Date.current,
      name: "Posted Transaction",
      amount: 200,
      currency: "USD",
      entryable: Transaction.new(extra: { "plaid" => { "pending" => false } })
    )
    security = Security.create!(ticker: "KEPT", name: "Kept Trade")
    trade = @account.entries.create!(
      date: Date.current,
      name: "Trade",
      amount: 300,
      currency: "USD",
      entryable: Trade.new(security: security, qty: 1, price: 300, currency: "USD")
    )

    entry_names = Balance::SyncCache.new(@account).entries.map(&:name)

    assert_not_includes entry_names, pending.name
    assert_includes entry_names, posted.name
    assert_includes entry_names, trade.name
  end

  # get_holdings_value

  test "returns 0 for date with no holdings" do
    cache = Balance::SyncCache.new(@account)
    assert_equal 0, cache.get_holdings_value(Date.current)
  end

  test "sums holdings value for a single date" do
    security = Security.create!(ticker: "TST", name: "Test")

    @account.holdings.create!(security: security, date: Date.current, qty: 10, price: 100, amount: 1000, currency: "USD")
    @account.holdings.create!(security: security, date: 1.day.ago.to_date, qty: 10, price: 90, amount: 900, currency: "USD")

    cache = Balance::SyncCache.new(@account)
    assert_equal 1000, cache.get_holdings_value(Date.current)
    assert_equal 900, cache.get_holdings_value(1.day.ago.to_date)
  end

  test "sums multiple holdings on the same date" do
    s1 = Security.create!(ticker: "S1", name: "Security 1")
    s2 = Security.create!(ticker: "S2", name: "Security 2")

    @account.holdings.create!(security: s1, date: Date.current, qty: 10, price: 100, amount: 1000, currency: "USD")
    @account.holdings.create!(security: s2, date: Date.current, qty: 5, price: 200, amount: 1000, currency: "USD")

    assert_equal 2000, Balance::SyncCache.new(@account).get_holdings_value(Date.current)
  end

  test "start_date leaves out entries dated before it" do
    @account.entries.create!(date: 3.days.ago.to_date, name: "Before", amount: 10, currency: "USD", entryable: Transaction.new)
    @account.entries.create!(date: 3.days.ago.to_date, name: "Before value", amount: 900, currency: "USD", entryable: Valuation.new)
    @account.entries.create!(date: 1.day.ago.to_date, name: "Inside", amount: 20, currency: "USD", entryable: Transaction.new)

    sync_cache = Balance::SyncCache.new(@account, start_date: 2.days.ago.to_date)

    assert_empty sync_cache.get_entries(3.days.ago.to_date)
    assert_nil sync_cache.get_valuation(3.days.ago.to_date)
    assert_equal [ "Inside" ], sync_cache.get_entries(1.day.ago.to_date).map(&:name)
  end
end
