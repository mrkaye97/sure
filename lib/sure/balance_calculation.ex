defmodule Sure.BalanceCalculation do
  @moduledoc """
  Works out an account's balance at the end of every day.

  A balance is cash plus the value of that day's holdings. Only cash is carried
  from day to day. `cash_changes` and `holdings_values` map dates to amounts, and
  `known_balances` maps dates to balances that were reported or entered by hand.
  """

  @zero Decimal.new(0)

  @doc "For linked accounts: starts from the bank's current balance and undoes each day's changes."
  def backward_from_current_balance(
        first_date,
        current,
        opening,
        cash_changes,
        holdings_values,
        known_balances
      ) do
    known_balances =
      if opening, do: Map.put(known_balances, opening.date, opening.balance), else: known_balances

    cash_today = cash(current.balance, current.date, holdings_values)

    {balances, _} =
      current.date
      |> Date.range(first_date, -1)
      |> Enum.map_reduce(cash_today, fn date, carried_cash ->
        cash = cash_on(date, carried_cash, holdings_values, known_balances)
        # The opening balance already includes that day's changes.
        change =
          if opening && date == opening.date, do: @zero, else: Map.get(cash_changes, date, @zero)

        {daily_balance(date, cash, holdings_values), Decimal.sub(cash, change)}
      end)

    Enum.reverse(balances)
  end

  @doc "For accounts entered by hand: starts from the opening balance and applies each day's changes."
  def forward_from_opening_balance(
        first_date,
        last_date,
        opening_balance,
        cash_changes,
        holdings_values,
        known_balances
      ) do
    opening_cash = cash(opening_balance, first_date, holdings_values)

    {balances, _} =
      first_date
      |> Date.range(last_date, 1)
      |> Enum.map_reduce(opening_cash, fn date, carried_cash ->
        cash = Decimal.add(carried_cash, Map.get(cash_changes, date, @zero))
        cash = cash_on(date, cash, holdings_values, known_balances)
        {daily_balance(date, cash, holdings_values), cash}
      end)

    balances
  end

  defp cash_on(date, carried_cash, holdings_values, known_balances) do
    case known_balances do
      %{^date => balance} -> cash(balance, date, holdings_values)
      _ -> carried_cash
    end
  end

  defp cash(balance, date, holdings_values),
    do: Decimal.sub(balance, Map.get(holdings_values, date, @zero))

  defp daily_balance(date, cash, holdings_values) do
    %{date: date, cash: cash, balance: Decimal.add(cash, Map.get(holdings_values, date, @zero))}
  end
end
