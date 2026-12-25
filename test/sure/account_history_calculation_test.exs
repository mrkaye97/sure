defmodule Sure.AccountHistoryCalculationTest do
  use ExUnit.Case, async: true

  alias Sure.{BalanceCalculation, HoldingCalculation}

  describe "daily_holdings/5" do
    test "undoes trades from the bank's quantity and carries prices over days without one" do
      trades = [trade(~D[2026-01-03], 4, 11)]
      bank_holdings = [bank_holding(~D[2026-01-05], 10, 12, nil)]
      market_prices = %{{"fund", ~D[2026-01-02]} => Decimal.new(10)}

      holdings =
        HoldingCalculation.daily_holdings(
          ~D[2026-01-01],
          ~D[2026-01-05],
          trades,
          bank_holdings,
          market_prices
        )

      # Nothing is known about the price on January 1st.
      assert Enum.map(holdings, &{&1.date, to_integer(&1.quantity), to_integer(&1.amount)}) == [
               {~D[2026-01-02], 6, 60},
               {~D[2026-01-03], 10, 110},
               {~D[2026-01-04], 10, 110},
               {~D[2026-01-05], 10, 120}
             ]
    end

    test "adds up the trades when no bank reports the account" do
      trades = [
        trade(~D[2026-01-01], 10, 10),
        trade(~D[2026-01-03], -4, 12),
        trade(~D[2026-01-09], 5, 12)
      ]

      holdings =
        HoldingCalculation.daily_holdings(~D[2026-01-01], ~D[2026-01-03], trades, [], %{})

      assert Enum.map(holdings, &to_integer(&1.quantity)) == [10, 10, 6]
    end

    test "averages purchases, keeps the average after a sale, and uses the bank's figure once reported" do
      trades = [
        trade(~D[2026-01-01], 10, 10),
        trade(~D[2026-01-02], 10, 20),
        trade(~D[2026-01-03], -15, 50),
        trade(~D[2026-01-04], 5, 25)
      ]

      bank_holdings = [bank_holding(~D[2026-01-05], 10, 30, 18)]

      holdings =
        HoldingCalculation.daily_holdings(
          ~D[2026-01-01],
          ~D[2026-01-06],
          trades,
          bank_holdings,
          %{}
        )

      assert Enum.map(holdings, &to_integer(&1.average_cost)) == [10, 15, 15, 20, 18, 18]
    end

    test "the average is unknown after shares are moved in, until everything is sold" do
      trades = [
        trade(~D[2026-01-01], 10, 10),
        %{trade(~D[2026-01-02], 10, 20) | label: "Transfer"},
        trade(~D[2026-01-03], -20, 20),
        trade(~D[2026-01-04], 5, 30)
      ]

      bank_holdings = [bank_holding(~D[2026-01-04], 5, 30, nil)]

      holdings =
        HoldingCalculation.daily_holdings(
          ~D[2026-01-01],
          ~D[2026-01-04],
          trades,
          bank_holdings,
          %{}
        )

      assert Enum.map(holdings, &(&1.average_cost && to_integer(&1.average_cost))) == [
               10,
               nil,
               nil,
               30
             ]
    end
  end

  describe "daily_holdings/6" do
    test "a stock split changes the shares and the price, but not the value or the total cost" do
      trades = [trade(~D[2026-01-01], 10, 100), trade(~D[2026-01-04], 5, 60)]
      bank_holdings = [bank_holding(~D[2026-01-04], 25, 60, nil)]
      # Price providers restate the prices before a split.
      market_prices = %{{"fund", ~D[2026-01-01]} => Decimal.new(50)}
      splits = %{"fund" => [%{date: ~D[2026-01-03], numerator: 2, denominator: 1}]}

      holdings =
        HoldingCalculation.daily_holdings(
          ~D[2026-01-01],
          ~D[2026-01-04],
          trades,
          bank_holdings,
          market_prices,
          splits
        )

      assert Enum.map(
               holdings,
               &{&1.date, to_integer(&1.quantity), to_integer(&1.price), to_integer(&1.amount),
                to_integer(&1.average_cost)}
             ) == [
               {~D[2026-01-01], 10, 100, 1000, 100},
               {~D[2026-01-02], 10, 100, 1000, 100},
               {~D[2026-01-03], 20, 50, 1000, 50},
               {~D[2026-01-04], 25, 60, 1500, 52}
             ]
    end
  end

  describe "backward_from_current_balance/6" do
    test "undoes cash changes, and restarts from reported balances and the opening balance" do
      balances =
        BalanceCalculation.backward_from_current_balance(
          ~D[2026-01-01],
          %{date: ~D[2026-01-05], balance: Decimal.new(1000)},
          %{date: ~D[2026-01-01], balance: Decimal.new(500)},
          %{~D[2026-01-05] => Decimal.new(100), ~D[2026-01-03] => Decimal.new(50)},
          %{~D[2026-01-04] => Decimal.new(300), ~D[2026-01-05] => Decimal.new(400)},
          %{~D[2026-01-03] => Decimal.new(700)}
        )

      assert Enum.map(balances, &{&1.date, to_integer(&1.cash), to_integer(&1.balance)}) == [
               {~D[2026-01-01], 500, 500},
               {~D[2026-01-02], 650, 650},
               {~D[2026-01-03], 700, 700},
               {~D[2026-01-04], 500, 800},
               {~D[2026-01-05], 600, 1000}
             ]
    end
  end

  defp trade(date, quantity, price) do
    %{
      security_id: "fund",
      date: date,
      quantity: Decimal.new(quantity),
      price: Decimal.new(price),
      fee: Decimal.new(0),
      label: nil
    }
  end

  defp bank_holding(date, quantity, price, average_cost) do
    %{
      security_id: "fund",
      date: date,
      quantity: Decimal.new(quantity),
      price: Decimal.new(price),
      amount: Decimal.new(quantity * price),
      average_cost: average_cost && Decimal.new(average_cost)
    }
  end

  defp to_integer(decimal), do: decimal |> Decimal.round() |> Decimal.to_integer()
end
