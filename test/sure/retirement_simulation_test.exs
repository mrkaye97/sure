defmodule Sure.RetirementSimulationTest do
  use ExUnit.Case, async: true

  alias Sure.RetirementSimulation

  @plan %{
    as_of: ~D[2026-07-02],
    assets: 100.0,
    yearly_savings: 100.0,
    annual_return: 0.0,
    inflation: 0.0,
    volatility: 0.0,
    birth_year: 1970,
    end_age: 60,
    streams: [
      %{
        kind: "expense",
        amount: 120.0,
        start_year: nil,
        end_year: nil,
        indexed: true,
        living_costs: true
      },
      %{
        kind: "income",
        amount: 20.0,
        start_year: 2029,
        end_year: nil,
        indexed: false,
        living_costs: false
      }
    ]
  }

  test "saves until retirement, then pays living costs from what was saved" do
    # Half of 2026 is left. Living costs only count from retirement on.
    assert years(@plan, 2029) == [
             {2026, 150, false},
             {2027, 250, false},
             {2028, 350, false},
             {2029, 250, false},
             {2030, 150, false}
           ]

    assert years(@plan, 2027) == [
             {2026, 150, false},
             {2027, 30, false},
             {2028, 0, true},
             {2029, 0, false},
             {2030, 0, false}
           ]

    assert RetirementSimulation.earliest_retirement_year(@plan) == 2029
  end

  test "returns and prices compound from today, and don't change what's worth the same" do
    plan = %{@plan | annual_return: 0.05, inflation: 0.05, yearly_savings: 0.0, streams: []}

    for year <- RetirementSimulation.years(plan, 2030) do
      assert_in_delta year.value_in_todays_money, 100, 0.001
    end
  end

  defp years(plan, retirement_year) do
    for year <- RetirementSimulation.years(plan, retirement_year),
        do: {year.year, round(year.value), year.runs_out}
  end
end
