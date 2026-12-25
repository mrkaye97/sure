require "test_helper"

class Account::SyncerTest < ActiveSupport::TestCase
  test "post-sync auto matches only transfers touching the synced account" do
    account = accounts(:depository)

    account.family.expects(:auto_match_transfers!).with(account: account, on_or_after: nil).once

    Account::Syncer.new(account).perform_post_sync
  end

  test "post-sync matches transfers from the start of the sync's window" do
    account = accounts(:depository)
    sync = account.syncs.create!(window_start_date: Date.new(2026, 3, 10))

    account.family.expects(:auto_match_transfers!).with(account: account, on_or_after: Date.new(2026, 3, 10)).once

    account.perform_post_sync(sync)
  end

  test "a finished sync hands its window to the transfer matching" do
    account = accounts(:depository)
    sync = account.syncs.create!(window_start_date: Date.new(2026, 3, 10))
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    Balance::Materializer.any_instance.stubs(:materialize_balances)

    Family.any_instance.expects(:auto_match_transfers!).with(account: account, on_or_after: Date.new(2026, 3, 10)).once

    sync.perform
  end

  test "a cost basis method changed while the sync ran starts another sync once it completes" do
    account = accounts(:investment)
    sync = account.syncs.create!
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    Balance::Materializer.any_instance.stubs(:materialize_balances).with do
      # The form saves the new method while this run is calculating.
      Account.where(id: account.id).update_all(cost_basis_method: "fifo")
      true
    end

    assert_difference -> { account.syncs.count }, 1 do
      sync.perform
    end

    assert sync.reload.completed?
    assert account.syncs.where.not(id: sync.id).sole.pending?
  end

  # Post-sync runs after a failed sync too. The method change is restated by
  # the next sync that completes, so a failure must not queue one: each
  # failure would otherwise queue another.
  test "a failed sync after a cost basis method change starts no further sync" do
    account = accounts(:investment)
    account.syncs.create!(status: "completed", completed_at: 1.hour.ago, data: { "cost_basis_method" => "average" })
    Account.where(id: account.id).update_all(cost_basis_method: "fifo")
    sync = account.syncs.create!
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    Balance::Materializer.any_instance.stubs(:materialize_balances).raises(StandardError, "provider down")

    assert_no_difference -> { account.syncs.count } do
      sync.perform
    end

    assert sync.reload.failed?
  end

  test "an unchanged cost basis method starts no further sync" do
    account = accounts(:investment)
    sync = account.syncs.create!
    Account::MarketDataImporter.any_instance.stubs(:import_all)
    Balance::Materializer.any_instance.stubs(:materialize_balances)

    assert_no_difference -> { account.syncs.count } do
      sync.perform
    end

    assert sync.reload.completed?
  end


  private
    def linked_investment_account
      family = families(:empty)
      account = family.accounts.create!(
        name: "IBKR Brokerage",
        balance: 0,
        cash_balance: 0,
        currency: "CHF",
        accountable: Investment.new(subtype: "brokerage")
      )
      ibkr_account = family.ibkr_items.create!(name: "IBKR", query_id: "QUERY123", token: "TOKEN123")
        .ibkr_accounts.create!(name: "Main", ibkr_account_id: "U1234567", currency: "CHF")
      ibkr_account.ensure_account_provider!(account)
      [ account, account.account_providers.first ]
    end

    def provider_holding(account, account_provider, date:)
      account.holdings.create!(
        security: securities(:aapl), qty: 1, price: 10, amount: 10, currency: "CHF",
        date: date, account_provider_id: account_provider.id
      )
    end

    def run_sync(account)
      Account::MarketDataImporter.any_instance.stubs(:import_all)
      Balance::Materializer.any_instance.stubs(:materialize_balances)
      IbkrAccount::HistoricalBalancesSync.any_instance.stubs(:sync!)
      Account::Syncer.new(account).perform_sync(account.syncs.create!)
    end

    # A linked account whose provider sends no holdings, holding 2 shares
    # bought five days ago at 200.
    def linked_account_with_trade(family)
      account = family.accounts.create!(
        name: "Linked brokerage", balance: 10_000, cash_balance: 10_000, currency: "USD", accountable: Investment.new
      )
      item = family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
      account.account_providers.create!(provider: item.coinstats_accounts.create!(name: "Provider", currency: "USD"))
      security = Security.create!(ticker: "TRDX", name: "Traded")
      (5.days.ago.to_date..Date.current).each { |date| Security::Price.create!(security: security, date: date, price: 200) }
      account.entries.create!(
        name: "Buy", date: 5.days.ago.to_date, amount: 400, currency: "USD",
        entryable: Trade.new(qty: 2, price: 200, security: security, currency: "USD", investment_activity_label: "Buy")
      )
      account.entries.create!(
        name: "Balance", date: 1.day.ago.to_date, amount: 10_000, currency: "USD",
        entryable: Valuation.new(kind: "current_anchor")
      )
      account.auto_share_with_family!
      [ account, security ]
    end
end
