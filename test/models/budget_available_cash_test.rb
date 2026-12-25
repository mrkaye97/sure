require "test_helper"

# Lot A3: cash on hand shown beside the plan, never folded into it.
class BudgetAvailableCashTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @budget = Budget.find_or_bootstrap(@family, start_date: Date.current, user: nil)
    @budget.update!(budgeted_spending: 3_000, expected_income: 5_000)
  end

  test "counts only liquidity" do
    cash = depository(2_000)
    investment(9_000)

    assert_equal cash.balance.to_d, @budget.available_cash
  end

  test "leaves out accounts excluded from reports" do
    depository(2_000)
    depository(500).update!(exclude_from_reports: true)

    assert_equal 2_000, @budget.available_cash
  end


  # --- Review follow-ups (#3179) ---

  # `ExchangeRate.find_rate` does not exist; every multi-currency family
  # opening the budget page hit a NoMethodError before the cash panel rendered.
  test "a foreign-currency account does not take the page down" do
    Account.create!(
      family: @family, accountable: Depository.new,
      name: "EUR pot", currency: "EUR", balance: 1_000
    )

    ExchangeRate.stubs(:find_or_fetch_rate).returns(OpenStruct.new(rate: 1.2))

    assert_equal 1_200, @budget.available_cash
  end

  private
    def depository(balance)
      Account.create!(
        family: @family, accountable: Depository.new,
        name: "Cash #{SecureRandom.hex(4)}", currency: @family.currency, balance: balance
      )
    end

    def investment(balance)
      Account.create!(
        family: @family, accountable: Investment.new,
        name: "Brokerage #{SecureRandom.hex(4)}", currency: @family.currency, balance: balance
      )
    end
end
