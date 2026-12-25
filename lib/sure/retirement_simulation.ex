defmodule Sure.RetirementSimulation do
  @moduledoc """
  A retirement plan year by year, from today to the end of the year in which the
  plan's last age is reached. Everything here is a forecast, so amounts are floats.

  A plan is a map with `:as_of`, `:assets`, `:yearly_savings`, `:annual_return`,
  `:inflation`, `:volatility`, `:birth_year`, `:end_age` and `:streams`. A stream
  is spending, income or a one-off amount, valued in today's money.
  """

  @paths 5_000
  @half_a_cent 0.005

  def paths, do: @paths

  @doc "One map per year, retiring on January 1st of the given year."
  def years(plan, retirement_year) do
    plan
    |> yearly_flows(retirement_year)
    |> Enum.map_reduce({plan.assets, false}, fn {year, paid_in, taken_out}, {start, ran_out} ->
      runs_out = not ran_out and taken_out > start + @half_a_cent
      growth = max(start - taken_out, 0.0) * (expected_growth(plan, year) - 1)
      value = max(start - taken_out, 0.0) + growth + paid_in

      {%{
         year: year,
         age: year - plan.birth_year,
         paid_in: paid_in,
         taken_out: taken_out,
         growth: growth,
         value: value,
         value_in_todays_money: value / inflation(plan, years_until_end_of(plan, year)),
         runs_out: runs_out
       }, {value, ran_out or runs_out}}
    end)
    |> elem(0)
  end

  @doc "The first year in which retiring makes the money last, or nil."
  def earliest_retirement_year(plan) do
    Enum.find(possible_retirement_years(plan), fn year ->
      not Enum.any?(years(plan, year), & &1.runs_out)
    end)
  end

  @doc "The last year with spending to pay for, or nil. Retiring later than that has no meaning."
  def last_spending_year(plan) do
    end_year = plan.birth_year + plan.end_age

    plan.streams
    |> Enum.map(fn
      %{kind: "expense"} = stream -> min(stream.end_year || end_year, end_year)
      %{kind: "one_off"} = stream -> stream.start_year
      %{kind: "income"} -> nil
    end)
    |> Enum.zip(plan.streams)
    |> Enum.filter(fn {year, stream} ->
      year && year in plan.as_of.year..end_year//1 && (stream.start_year || year) <= end_year
    end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.max(fn -> nil end)
  end

  @doc """
  How often the money lasts when each year's return varies around the expected one.
  The same random returns are used for every question, so answers can be compared.
  """
  def chances(plan, retirement_year, yearly_income, savings_rate, target) do
    paths = random_returns(plan)

    %{
      success: success_rate(plan, retirement_year, paths),
      worst_years_first:
        success_rate(plan, retirement_year, worst_years_first(plan, retirement_year, paths)),
      earliest_year_reaching_target:
        Enum.find(possible_retirement_years(plan), &(success_rate(plan, &1, paths) >= target)),
      by_return_and_savings:
        for return_step <- [-0.02, -0.01, 0.0, 0.01, 0.02] do
          annual_return = plan.annual_return + return_step

          {annual_return,
           for rate <- savings_rates_around(savings_rate) do
             changed_plan = %{
               plan
               | annual_return: annual_return,
                 yearly_savings: yearly_income * rate
             }

             {rate, success_rate(changed_plan, retirement_year, paths)}
           end}
        end
    }
  end

  @doc """
  When 25%, 50%, 75% and all of the financial independence number is reached:
  `{share, :reached | year | nil}`.
  """
  def milestones(assets, years, independence_number) do
    for share <- [0.25, 0.5, 0.75, 1.0] do
      target = independence_number * share

      if assets >= target do
        {share, :reached}
      else
        year = Enum.find(years, &(&1.value_in_todays_money >= target))
        {share, year && year.year}
      end
    end
  end

  @doc "How much prices rise between two dates."
  def inflation_between(from, to, inflation) do
    :math.pow(1 + inflation, year_position(to) - year_position(from))
  end

  defp possible_retirement_years(plan) do
    case last_spending_year(plan) do
      nil -> []
      last_year -> plan.as_of.year..last_year
    end
  end

  defp savings_rates_around(rate) do
    [-0.1, -0.05, 0.0, 0.05, 0.1]
    |> Enum.map(&((rate + &1) |> max(0.0) |> min(1.0)))
    |> Enum.uniq()
  end

  # Before retirement the savings already are what's left after living costs, so
  # only spending and income entered by hand count on top of them.
  defp yearly_flows(plan, retirement_year) do
    for year <- plan.as_of.year..(plan.birth_year + plan.end_age)//1 do
      retired = year >= retirement_year
      savings = if retired, do: 0.0, else: plan.yearly_savings * price_level(plan, year)

      streams =
        Enum.filter(plan.streams, fn stream ->
          active_in?(stream, year) and (retired or not stream.living_costs)
        end)

      yearly =
        savings + total(plan, streams, "income", year) - total(plan, streams, "expense", year)

      net = yearly * part_of_year(plan, year)
      {year, max(net, 0.0), max(-net, 0.0) + total(plan, streams, "one_off", year)}
    end
  end

  defp active_in?(%{kind: "one_off"} = stream, year), do: stream.start_year == year

  defp active_in?(stream, year) do
    year >= (stream.start_year || year) and year <= (stream.end_year || year)
  end

  defp total(plan, streams, kind, year) do
    for %{kind: ^kind} = stream <- streams, reduce: 0.0 do
      total ->
        total + stream.amount * if(stream.indexed, do: price_level(plan, year), else: 1.0)
    end
  end

  # This year's amounts are in today's money. Next year's have risen by the part
  # of this year that is left, and so on.
  defp price_level(plan, year) when year == plan.as_of.year, do: 1.0
  defp price_level(plan, year), do: inflation(plan, years_until_end_of(plan, year) - 1)

  defp inflation(plan, years), do: :math.pow(1 + plan.inflation, years)

  defp years_until_end_of(plan, year), do: rest_of_this_year(plan) + year - plan.as_of.year

  defp part_of_year(plan, year) when year == plan.as_of.year, do: rest_of_this_year(plan)
  defp part_of_year(_plan, _year), do: 1.0

  defp rest_of_this_year(%{as_of: as_of}) do
    days_in_year = Date.day_of_year(Date.new!(as_of.year, 12, 31))
    (days_in_year - Date.day_of_year(as_of) + 1) / days_in_year
  end

  defp year_position(date) do
    date.year + (Date.day_of_year(date) - 1) / Date.day_of_year(Date.new!(date.year, 12, 31))
  end

  defp expected_growth(plan, year) do
    :math.pow(max(1 + plan.annual_return, 0.0), part_of_year(plan, year))
  end

  # Each path has one factor per year that the expected growth is multiplied by.
  defp random_returns(plan) do
    spreads =
      for year <- plan.as_of.year..(plan.birth_year + plan.end_age)//1 do
        plan.volatility * :math.sqrt(part_of_year(plan, year))
      end

    {paths, _} =
      Enum.map_reduce(1..@paths, :rand.seed_s(:exsss, 1), fn _, random ->
        Enum.map_reduce(spreads, random, fn spread, random ->
          {normal, random} = :rand.normal_s(random)
          {:math.exp(spread * normal), random}
        end)
      end)

    paths
  end

  # This year is left alone: only part of it remains, so its factor isn't
  # comparable with the others.
  defp worst_years_first(plan, retirement_year, paths) do
    years_before = max(retirement_year - plan.as_of.year, 1)

    for path <- paths do
      {before, retired} = Enum.split(path, years_before)
      before ++ Enum.sort(retired)
    end
  end

  defp success_rate(plan, retirement_year, paths) do
    flows =
      for {year, paid_in, taken_out} <- yearly_flows(plan, retirement_year) do
        {paid_in, taken_out, expected_growth(plan, year)}
      end

    Enum.count(paths, &lasts?(plan.assets, flows, &1)) / @paths
  end

  defp lasts?(_value, [], []), do: true

  defp lasts?(value, [{_, taken_out, _} | _], _) when taken_out > value + @half_a_cent, do: false

  defp lasts?(value, [{paid_in, taken_out, growth} | flows], [factor | factors]) do
    lasts?((value - taken_out) * growth * factor + paid_in, flows, factors)
  end
end
