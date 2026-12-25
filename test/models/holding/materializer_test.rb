require "test_helper"

class Holding::MaterializerTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:empty)
    @account = @family.accounts.create!(name: "Test", balance: 20000, cash_balance: 20000, currency: "USD", accountable: Investment.new)
    @aapl = securities(:aapl)
    @msft = securities(:msft)
  end

  test "syncs holdings" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)

    # Should have yesterday's and today's holdings
    assert_difference "@account.holdings.count", 2 do
      Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
    end
  end

  # A position that takes in a transfer has no cost basis this app can know.
  # A nil from the calculator alone left the previous calculated figure
  # standing — the stale number reporting a transferred coin as if it had been
  # bought on the day it arrived. `avg_cost` reads that stored value before it
  # ever reaches the transfer guard, so the guard was only protecting holdings
  # that had nothing stored at all.
  #
  # Materialised first and relabelled after, because that is the case that
  # matters: a position already carrying a figure worked out before anyone
  # knew the movement was a transfer.
  test "a transfer clears a cost basis this app had worked out" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
    assert_equal 200, latest_holding.cost_basis.to_d, "nothing was stored to clear"

    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    assert_nil latest_holding.cost_basis, "the stale calculated figure survived the transfer"
    assert_nil latest_holding.cost_basis_source
    assert_nil latest_holding.avg_cost
  end

  test "a sweep in clears a cost basis this app had worked out" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
    assert_equal 200, latest_holding.cost_basis.to_d

    @account.trades.each { |trade| trade.update!(investment_activity_label: "Sweep In") }
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    assert_nil latest_holding.cost_basis
    assert_nil latest_holding.cost_basis_source
    assert_nil latest_holding.avg_cost
  end

  # A row carrying a figure with no `cost_basis_source` was invisible to
  # `load_existing_holdings_map`, so the clearing above saw no existing holding
  # and left the stale basis standing — the rows least able to justify the
  # number they hold being the ones that kept it.
  test "a transfer clears a stored basis that never recorded where it came from" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    @account.holdings.where(security: @aapl).update_all(cost_basis: 200, cost_basis_source: nil)
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    assert_nil latest_holding.cost_basis, "a source-less figure outlived the transfer"
  end
  # Somebody asserted what this position cost them, which is exactly what the
  # app cannot work out for a transfer. Theirs to keep.
  test "a transfer leaves a provider cost basis alone" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    @account.holdings.where(security: @aapl).update_all(cost_basis: 150, cost_basis_source: "provider")
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    assert_equal 150, latest_holding.cost_basis.to_d
  end

  # An ordinary purchase is untouched: the exclusion keys off the label, and
  # most rows carry none at all.
  test "an ordinary purchase still gets its calculated basis" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)

    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    assert_equal 200, latest_holding.cost_basis.to_d
  end

  test "purges stale holdings for unlinked accounts" do
    # Since the account has no entries, there should be no holdings
    Holding.create!(account: @account, security: @aapl, qty: 1, price: 100, amount: 100, currency: "USD", date: Date.current)

    assert_difference "Holding.count", -1 do
      Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
    end
  end

  test "preserves provider cost_basis when trade-derived cost_basis is nil" do
    # Simulate a provider-imported holding with cost_basis (e.g., from SimpleFIN)
    # This is the realistic scenario: linked account with provider holdings but no trades
    provider_cost_basis = BigDecimal("150.00")
    holding = Holding.create!(
      account: @account,
      security: @aapl,
      qty: 10,
      price: 200,
      amount: 2000,
      currency: "USD",
      date: Date.current,
      cost_basis: provider_cost_basis
    )

    # Use :reverse strategy (what linked accounts use) - doesn't purge holdings
    # The AAPL holding has no trades, so computed cost_basis is nil
    # The materializer should preserve the provider cost_basis, not overwrite with nil
    Holding::Materializer.new(@account, strategy: :reverse).materialize_holdings

    holding.reload
    assert_equal provider_cost_basis, holding.cost_basis,
      "Provider cost_basis should be preserved when no trades exist for this security"
  end

  test "updates cost_basis when trade-derived cost_basis is available" do
    # Create a holding with provider cost_basis
    Holding.create!(
      account: @account,
      security: @aapl,
      qty: 10,
      price: 200,
      amount: 2000,
      currency: "USD",
      date: Date.current,
      cost_basis: BigDecimal("150.00")  # Provider says $150
    )

    # Create a trade that gives us a different cost basis
    create_trade(@aapl, account: @account, qty: 10, price: 180, date: Date.current)

    # Use :reverse strategy - with trades, it should compute cost_basis from them
    Holding::Materializer.new(@account, strategy: :reverse).materialize_holdings

    holding = @account.holdings.find_by(security: @aapl, date: Date.current)
    assert_equal BigDecimal("180.00"), holding.cost_basis,
      "Trade-derived cost_basis should override provider cost_basis when available"
  end

  test "recalculates calculated cost_basis when new trades are added" do
    date = Date.current

    create_trade(@aapl, account: @account, qty: 1, price: 3000, date: date)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    holding = @account.holdings.find_by!(security: @aapl, date: date, currency: "USD")
    assert_equal "calculated", holding.cost_basis_source
    assert_equal BigDecimal("3000.0"), holding.cost_basis

    create_trade(@aapl, account: @account, qty: 1, price: 2500, date: date)
    Holding::Materializer.new(@account, strategy: :forward).materialize_holdings

    holding.reload
    assert_equal "calculated", holding.cost_basis_source
    assert_equal BigDecimal("2750.0"), holding.cost_basis
  end

  test "carry-forward is a no-op for forward-strategy accounts without provider holdings" do
    create_trade(@aapl, account: @account, qty: 5, price: 200, date: Date.current)

    assert_nothing_raised do
      Holding::Materializer.new(@account, strategy: :forward).materialize_holdings
    end

    today_holding = @account.holdings.find_by!(security: @aapl, date: Date.current, currency: "USD")
    assert_equal "calculated", today_holding.cost_basis_source
    assert_equal BigDecimal("200.00"), today_holding.cost_basis,
      "Forward strategy with no provider rows should compute cost_basis from trades normally"
  end


  # A manual basis is set on one snapshot row, the latest one the drawer
  # shows. The next day's sync adds a new row for the same position, which
  # must carry the user's figure rather than the calculated one.
  test "a manual cost basis carries to the next day's row" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)
    locked_date = latest_holding.date

    travel_to 1.day.from_now do
      materialize
      assert_operator latest_holding.date, :>, locked_date, "no new row was written, so nothing was tested"
      assert_equal 150, latest_holding.cost_basis.to_d, "the next day's row took the calculated figure"
      assert_equal "manual", latest_holding.cost_basis_source
      assert latest_holding.cost_basis_locked?
    end
  end

  # The case a manual basis exists for: a transferred-in position has no
  # basis this app can know, so the user supplies one.
  test "a manual cost basis on a transferred-in position carries to the next day's row" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    materialize
    assert_nil latest_holding.avg_cost, "precondition: a transfer leaves the basis unknown"
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      materialize
      assert_equal 150, latest_holding.avg_cost&.amount, "the user's figure did not survive the next day's sync"
    end
  end

  # The locked per-share figure becomes the opening basis of the units held
  # on the locked date; a later buy blends in at its own price.
  test "a buy after a manual cost basis blends into the locked figure" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
      materialize
      assert_equal 2, latest_holding.qty, "precondition: the later buy is not on the latest row"
      assert_equal 175, latest_holding.cost_basis&.to_d, "expected (150 x 1 + 200 x 1) / 2"
      assert_not latest_holding.cost_basis_locked?, "a row the trades moved on from is the calculation's, not the user's"
    end
  end

  test "a buy after a manual cost basis on a transferred-in position blends into the locked figure" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
      materialize
      assert_equal 175, latest_holding.avg_cost&.amount, "nil means the position went back to unknown"
    end
  end

  # A sell relieves units at the running basis, so the per-share figure stays
  # the user's, and the sale's realized gain is measured against it.
  test "a sell after a manual cost basis keeps the per-share figure" do
    create_trade(@aapl, account: @account, qty: 2, price: 200, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      sale = create_trade(@aapl, account: @account, qty: -1, price: 250, date: Date.current)
      materialize
      assert_equal 1, latest_holding.qty
      assert_equal 150, latest_holding.cost_basis&.to_d
      assert_equal 100, Trade.find(sale.entryable_id).realized_gain_loss&.value&.amount, "250 - 150, not 250 - 200"
    end
  end

  test "a full close and repurchase after a manual cost basis starts fresh" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    create_trade(@aapl, account: @account, qty: -1, price: 250, date: 2.days.ago.to_date)
    create_trade(@aapl, account: @account, qty: 1, price: 300, date: 1.day.ago.to_date)

    materialize

    assert_equal 300, latest_holding.cost_basis&.to_d
    assert_equal "calculated", latest_holding.cost_basis_source
  end

  test "the latest of two locked rows is the opening basis" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 4.days.ago.to_date).set_manual_cost_basis!(150)
    @account.holdings.find_by!(security: @aapl, date: 2.days.ago.to_date).set_manual_cost_basis!(120)

    materialize

    assert_equal 120, latest_holding.cost_basis&.to_d
    assert_equal 150, @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).cost_basis&.to_d, "the first lock still covers the day between"
  end

  # A later lock at the figure the first one started from is a new statement
  # once a buy has blended in, so it restarts the basis.
  test "a same-figure lock after a buy is the opening basis" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 4.days.ago.to_date).set_manual_cost_basis!(150)
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    assert_equal 175, latest_holding.cost_basis&.to_d, "precondition: the buy blended into the first lock"

    @account.holdings.find_by!(security: @aapl, date: 2.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    assert_equal 150, latest_holding.cost_basis&.to_d
    assert_equal 175, @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).cost_basis&.to_d, "the first lock still covers the day of the buy"
  end

  # Rows the import locked before copies were marked read as the user's own.
  # They keep the figure they already show, and unlocking the latest releases
  # them all, as it does any earlier lock.
  test "locked copies from before the carried mark keep their figure until the latest is unlocked" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    assert_equal 200, latest_holding.cost_basis&.to_d, "precondition: the calculated figure differs from the copies"
    @account.holdings.where(security: @aapl).update_all(cost_basis: 150, cost_basis_source: "manual", cost_basis_locked: true, cost_basis_carried: false)

    materialize
    assert_equal 150, latest_holding.cost_basis&.to_d, "the upgrade moved a figure the user was already shown"

    latest_holding.unlock_cost_basis!
    materialize

    assert_equal 200, latest_holding.cost_basis&.to_d
    assert_equal 0, @account.holdings.where(security: @aapl, cost_basis_locked: true).count
  end

  test "a transfer-in after a manual cost basis makes the position unknown" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      transfer = create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
      transfer.trade.update!(investment_activity_label: Trade::TRANSFER_LABEL)
      materialize
      assert_nil latest_holding.avg_cost
    end
  end

  test "unlocking stops the carry-forward" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      materialize
      latest_holding.unlock_cost_basis!
      materialize
      assert_equal 200, latest_holding.cost_basis&.to_d, "an earlier locked row was still rolled forward"
      assert_equal "calculated", latest_holding.cost_basis_source
    end
  end

  test "rows dated before a manual cost basis keep their calculated figure" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    before = @account.holdings.where(security: @aapl).where("date < ?", 1.day.ago.to_date).order(:date).pluck(:date, :cost_basis)
    @account.holdings.find_by!(security: @aapl, date: 1.day.ago.to_date).set_manual_cost_basis!(150)

    materialize

    assert_equal before, @account.holdings.where(security: @aapl).where("date < ?", 1.day.ago.to_date).order(:date).pluck(:date, :cost_basis)
  end

  test "a manual cost basis leaves another security in the account alone" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    create_trade(@msft, account: @account, qty: 1, price: 300, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)

    travel_to 1.day.from_now do
      create_trade(@msft, account: @account, qty: 1, price: 300, date: Date.current)
      materialize
      msft = @account.holdings.where(security: @msft).order(:date).last
      assert_equal 300, msft.cost_basis&.to_d
      assert_equal "calculated", msft.cost_basis_source
    end
  end

  # A carried row is re-derived on every run: a trade later entered inside
  # the carried span moves the position on from that date, and the rows
  # after it are the calculation's, rolled forward from the user's figure.
  test "a trade entered inside a carried span ends the carry from its date" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 4.days.ago.to_date).set_manual_cost_basis!(150)
    materialize
    assert latest_holding.cost_basis_carried?, "precondition: the lock was carried to today"

    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    materialize

    before_trade = @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date)
    assert_equal [ 150, true, true ], [ before_trade.cost_basis.to_d, before_trade.cost_basis_locked?, before_trade.cost_basis_carried? ]
    assert_equal 175, latest_holding.cost_basis&.to_d, "a stale carried row re-seeded the user's figure over the blend"
    assert_not latest_holding.cost_basis_locked?
    assert_not latest_holding.cost_basis_carried?
  end

  # A dividend is a qty 0 trade (Trade::CreateForm#create_income_trade): it
  # moves no units and no cost, so the user's figure still describes them.
  test "a dividend inside a carried span keeps the carry" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 4.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    dividend = create_trade(@aapl, account: @account, qty: 0, price: 0, date: 2.days.ago.to_date)
    dividend.entryable.update!(investment_activity_label: "Dividend")
    materialize

    assert_equal [ 150, true, true ], [ latest_holding.cost_basis&.to_d, latest_holding.cost_basis_locked?, latest_holding.cost_basis_carried? ]
  end

  test "only the row the user locked is their lock; the rows it is carried onto are marked carried" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    locked = @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date)
    locked.set_manual_cost_basis!(150)

    materialize

    assert_not locked.reload.cost_basis_carried?
    later = @account.holdings.where(security: @aapl).where("date > ?", locked.date)
    assert later.exists?
    assert later.all?(&:cost_basis_carried?)
  end

  test "setting a figure on a carried row makes it the user's own lock" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    latest_holding.set_manual_cost_basis!(140)

    assert_not latest_holding.cost_basis_carried?
    assert latest_holding.cost_basis_locked?
  end

  # A later lock is the user's own statement about later units, and stays
  # when an earlier one is released.
  test "unlocking an earlier lock keeps a later one the user set" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize
    first = @account.holdings.find_by!(security: @aapl, date: 4.days.ago.to_date)
    first.set_manual_cost_basis!(150)
    @account.holdings.find_by!(security: @aapl, date: 2.days.ago.to_date).set_manual_cost_basis!(120)
    materialize

    first.reload.unlock_cost_basis!
    assert @account.holdings.find_by!(security: @aapl, date: 1.day.ago.to_date).cost_basis_locked?, "the later lock's carried rows were released with the earlier one"
    materialize

    assert_equal 120, latest_holding.cost_basis&.to_d
    assert latest_holding.cost_basis_locked?
    assert_equal 200, @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).cost_basis&.to_d, "the released lock's carried rows went back to the calculation"
  end

  # Unlocking releases the rows the figure was carried onto with nothing in
  # its place, so a position the calculation cannot cost goes back to
  # unknown rather than keeping the user's figure unlocked.
  test "unlocking a transferred-in position's carried figure leaves it unknown" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize
    assert latest_holding.cost_basis_carried?, "precondition"

    latest_holding.unlock_cost_basis!
    materialize

    assert_nil latest_holding.avg_cost, "the user's figure stayed on a row nobody had locked"
    assert_nil @account.holdings.find_by!(security: @aapl, date: 2.days.ago.to_date).avg_cost

    anchor = @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date)
    assert_not anchor.cost_basis_locked?, "precondition: the unlock released the original lock too"
    assert_nil anchor.avg_cost, "the released lock row kept the user's figure unlocked"
  end

  test "unlocking the lock row itself on a transferred-in position leaves it unknown" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    @account.trades.each { |t| t.update!(investment_activity_label: Trade::TRANSFER_LABEL) }
    materialize
    anchor = @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date)
    anchor.set_manual_cost_basis!(150)
    materialize

    anchor.reload.unlock_cost_basis!
    materialize

    assert_nil anchor.reload.avg_cost, "the unlocked row kept the user's figure"
    assert_nil latest_holding.avg_cost
  end

  # A lock covers the units it was set for. A trade entered afterwards is
  # not covered by the user's figure even when dated on or before the lock:
  # its units sit beside the figure at their own price.
  test "a same-day buy entered after a lock sits beside it at its own price" do
    create_trade(@aapl, account: @account, qty: 1, price: 100, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize

    assert_equal 2, latest_holding.qty
    assert_equal 175, latest_holding.cost_basis&.to_d, "150 means the lock covered the later buy; 125 means it costed the wrong units"
    assert_not latest_holding.cost_basis_carried?
    assert_lock_row_shows 175, 3.days.ago.to_date
  end

  test "a back-dated buy entered after a lock blends in at its own price" do
    create_trade(@aapl, account: @account, qty: 1, price: 100, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize

    assert_equal 2, latest_holding.qty
    assert_equal 175, latest_holding.cost_basis&.to_d, "150 means the lock covered the later buy; 125 means it costed the wrong units"
    assert_not latest_holding.cost_basis_carried?
    assert_lock_row_shows 175, 3.days.ago.to_date
  end

  test "a back-dated buy entered after a lock on a transferred-in position keeps it known" do
    transfer = create_trade(@aapl, account: @account, qty: 1, price: 100, date: 3.days.ago.to_date)
    transfer.trade.update!(investment_activity_label: Trade::TRANSFER_LABEL)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 4.days.ago.to_date)
    materialize

    assert_equal 175, latest_holding.avg_cost&.amount, "nil means the transferred lot was left uncosted beside the buy"
  end

  test "a lock with no later trades covers every unit it was set for" do
    create_trade(@aapl, account: @account, qty: 2, price: 100, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)

    materialize

    assert_equal [ 2, 150, true ], [ latest_holding.qty, latest_holding.cost_basis&.to_d, latest_holding.cost_basis_carried? ]
    assert_lock_row_shows 150, 3.days.ago.to_date
  end

  # The owner's example on the row the drawer shows: the lock is on today's
  # row, so that row itself must show the blend.
  test "a same-day buy after locking today's row shows the blend on that row and keeps it locked" do
    create_trade(@aapl, account: @account, qty: 1, price: 100, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)
    assert_equal Date.current, latest_holding.date, "precondition: the lock is on today's row"

    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    materialize

    assert_equal 2, latest_holding.qty
    assert_lock_row_shows 175, Date.current
  end

  # The figure the calculators seed from is the user's, not the blend the
  # lock row shows, so a re-sync does not blend the later buy in twice.
  test "re-syncing a blended lock row does not drift the user's figure" do
    create_trade(@aapl, account: @account, qty: 1, price: 100, date: 2.days.ago.to_date)
    materialize
    latest_holding.set_manual_cost_basis!(150)
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    materialize

    materialize

    assert_lock_row_shows 175, Date.current, "187.5 means the blend was seeded as the user's figure"
    assert_equal 150, latest_holding.cost_basis_locked_unit_cost&.to_d
  end

  test "removing the later buy puts the user's figure back on the lock row" do
    create_trade(@aapl, account: @account, qty: 1, price: 100, date: 3.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    later = create_trade(@aapl, account: @account, qty: 1, price: 200, date: 3.days.ago.to_date)
    materialize
    assert_lock_row_shows 175, 3.days.ago.to_date

    later.destroy!
    materialize

    assert_lock_row_shows 150, 3.days.ago.to_date
    assert_equal 150, latest_holding.cost_basis&.to_d, "the carry took the blend the lock row showed before"
  end

  # Linked accounts rebuild their history backwards from the provider's
  # snapshot, with their own replay of the trades.
  test "a manual cost basis rolls forward on the reverse strategy too" do
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: 2.days.ago.to_date)
    create_trade(@aapl, account: @account, qty: 1, price: 200, date: Date.current)
    Holding.create!(account: @account, security: @aapl, qty: 2, price: 200, amount: 400, currency: "USD", date: Date.current)
    Holding::Materializer.new(@account, strategy: :reverse).materialize_holdings
    @account.holdings.find_by!(security: @aapl, date: 1.day.ago.to_date).set_manual_cost_basis!(150)

    Holding::Materializer.new(@account, strategy: :reverse).materialize_holdings

    assert_equal 175, @account.holdings.find_by!(security: @aapl, date: Date.current).cost_basis&.to_d
  end

  # A figure covers the units it was set for. Units bought and sold by trades
  # entered after it are neither covered nor relieved from the covered units
  # alone: a sale takes from every lot.
  test "a back-dated buy and sale entered after a lock leave the figure on its own remaining units" do
    create_trade(@aapl, account: @account, qty: 2, price: 100, date: 5.days.ago.to_date)
    materialize
    @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date).set_manual_cost_basis!(150)
    materialize

    create_trade(@aapl, account: @account, qty: 2, price: 200, date: 4.days.ago.to_date)
    create_trade(@aapl, account: @account, qty: -2, price: 200, date: 4.days.ago.to_date)
    materialize

    assert_equal 2, latest_holding.qty
    assert_equal 175, latest_holding.cost_basis&.to_d, "150 means the figure was spread over the later buy's remaining unit"
  end

  # A lock set before its time was recorded falls back to the quantity it was
  # set for, which can split one acquisition into a covered and a kept piece.
  # Both pieces belong to the same acquisition, so the stored lot is one row.
  test "a lock that splits one acquisition stores that acquisition as one lot" do
    create_trade(@aapl, account: @account, qty: 2, price: 100, date: 5.days.ago.to_date)
    materialize
    lock_row = @account.holdings.find_by!(security: @aapl, date: 3.days.ago.to_date)
    lock_row.set_manual_cost_basis!(150)
    lock_row.update_columns(cost_basis_locked_at: nil)

    buy = create_trade(@aapl, account: @account, qty: 2, price: 200, date: 4.days.ago.to_date)
    create_trade(@aapl, account: @account, qty: -1, price: 200, date: 4.days.ago.to_date)

    assert_nothing_raised { materialize }

    lot = HoldingLot.find_by!(account: @account, source_entry_id: buy.id)
    assert_equal 1.5, lot.qty.to_d
    assert_in_delta (0.5 * 150 + 1 * 200) / 1.5, lot.unit_cost.to_d, 0.0001, "0.5 units at the figure and 1 at the buy's own price"
  end

  private

    def latest_holding
      @account.holdings.where(security: @aapl).order(:date).last
    end

    def materialize
      Holding::Materializer.new(@account.reload, strategy: :forward).materialize_holdings
    end

    def assert_lock_row_shows(expected, date, message = nil)
      row = @account.holdings.find_by!(security: @aapl, date: date)
      assert_equal [ expected, true, false ], [ row.cost_basis&.to_d, row.cost_basis_locked?, row.cost_basis_carried? ], message
    end
end
