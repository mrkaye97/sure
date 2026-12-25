defmodule Sure.BudgetsTest do
  use ExUnit.Case, async: true

  alias Sure.Budgets

  test "what's left accumulates over months, and overspending or turning it off starts again at zero" do
    months = [
      {~D[2026-01-01], true, 60},
      {~D[2026-02-01], true, 90},
      {~D[2026-03-01], true, 200},
      {~D[2026-04-01], true, 70},
      {~D[2026-05-01], false, 0},
      {~D[2026-06-01], true, 0}
    ]

    budgets =
      for {month, carries_over, _} <- months do
        %{
          month: month,
          categories: [%{id: "food", budgeted: Decimal.new(100), carries_over: carries_over}]
        }
      end

    spending =
      for {month, _, spent} <- months, into: %{}, do: {{month, "food"}, Decimal.new(spent)}

    carried_into =
      for count <- 1..6 do
        budgets
        |> Enum.take(count)
        |> Budgets.carried_over(spending)
        |> Map.get("food", Decimal.new(0))
        |> Decimal.to_integer()
      end

    assert carried_into == [0, 40, 50, 0, 0, 0]
  end
end
