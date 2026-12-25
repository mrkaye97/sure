defmodule Sure.Retirement do
  @moduledoc "The retirement plan: its settings, spending and income, and what the forecast is based on."

  alias Sure.{Repo, RetirementSimulation, Spending}

  @percentages ~w(safe_withdrawal_rate expected_annual_return savings_rate inflation_rate return_volatility success_target)

  def get_plan do
    Repo.query!("""
    insert into retirement_plans (user_id, created_at, updated_at)
    select id, now(), now() from users
    on conflict (user_id) do nothing
    """)

    [plan] =
      Repo.rows!("""
      select id::text, mode, extract(year from retirement_date)::int as retirement_year, birth_year, end_age,
             safe_withdrawal_rate, expected_annual_return, savings_rate, inflation_rate,
             return_volatility, success_target
      from retirement_plans
      """)

    plan
  end

  def list_streams(plan_id) do
    Repo.rows!(
      """
      select id::text, kind, name, annual_amount, start_year, end_year, indexed, valued_on, source
      from retirement_plan_streams
      where retirement_plan_id = $1::text::uuid
      order by kind, start_year nulls first, lower(name)
      """,
      [plan_id]
    )
  end

  @doc "Cash and investment accounts, and whether the plan draws on them. It draws on all of them when none is chosen."
  def list_accounts(plan_id) do
    Repo.rows!(
      """
      select a.id::text, a.name, a.balance,
             exists (
               select 1 from retirement_plan_accounts chosen
               where chosen.account_id = a.id and chosen.retirement_plan_id = $1::text::uuid
             ) as chosen
      from accounts a
      where a.accountable_type in ('Depository', 'Investment')
        and a.status in ('draft', 'active') and not a.exclude_from_reports
      order by lower(a.name)
      """,
      [plan_id]
    )
  end

  @doc """
  What the plan starts from: savings today, and income and spending over the last
  twelve whole months.
  """
  def starting_point(plan, accounts, today) do
    this_month = Date.beginning_of_month(today)

    %{income: income, spending: spending} =
      Spending.yearly_income_and_spending(
        Date.shift(this_month, month: -12),
        Date.add(this_month, -1)
      )

    chosen = Enum.filter(accounts, & &1.chosen)

    %{
      assets: total_balance(if(chosen == [], do: accounts, else: chosen)),
      yearly_income: income,
      yearly_spending: spending,
      savings_rate: plan.savings_rate || share_saved(income, spending),
      independence_number: Decimal.div(spending, plan.safe_withdrawal_rate)
    }
  end

  @doc "The plan as `Sure.RetirementSimulation` expects it, or nil while something is missing."
  def simulation_plan(plan, streams, starting_point, today) do
    inflation = Decimal.to_float(plan.inflation_rate)

    if plan.birth_year && today.year in plan.birth_year..(plan.birth_year + plan.end_age)//1 do
      %{
        as_of: today,
        assets: Decimal.to_float(starting_point.assets),
        yearly_savings:
          Decimal.to_float(
            Decimal.mult(starting_point.yearly_income, starting_point.savings_rate)
          ),
        annual_return: Decimal.to_float(plan.expected_annual_return),
        inflation: inflation,
        volatility: Decimal.to_float(plan.return_volatility),
        birth_year: plan.birth_year,
        end_age: plan.end_age,
        streams: Enum.map(streams, &simulation_stream(&1, inflation, today))
      }
    end
  end

  def save_settings(plan_id, params) do
    with {:ok, percentages} <- parse_percentages(params),
         {:ok, birth_year} <- parse_year(params["birth_year"]),
         {:ok, retirement_year} <- parse_year(params["retirement_year"]),
         {:ok, end_age} <- parse_end_age(params["end_age"]) do
      Repo.transact(fn ->
        Repo.query!(
          """
          update retirement_plans
          set mode = $2, birth_year = $3, retirement_date = make_date($4::int, 1, 1), end_age = $5,
              safe_withdrawal_rate = $6, expected_annual_return = $7, savings_rate = $8,
              inflation_rate = $9, return_volatility = $10, success_target = $11, updated_at = now()
          where id = $1::text::uuid
          """,
          [plan_id, params["mode"], birth_year, retirement_year, end_age | percentages]
        )

        choose_accounts(plan_id, params["account_ids"] || [])
        {:ok, nil}
      end)
    end
  end

  def save_stream(plan_id, stream_id, params, today) do
    with {:ok, amount} <- parse_positive_amount(params["annual_amount"]),
         {:ok, start_year} <- parse_year(params["start_year"]),
         {:ok, end_year} <- parse_year(params["end_year"]),
         :ok <- check_order(params["kind"], start_year, end_year),
         {:ok, name} <- parse_name(params["name"]) do
      one_off = params["kind"] == "one_off"

      values = [
        params["kind"],
        name,
        amount,
        if(one_off, do: start_year || today.year, else: start_year),
        if(one_off, do: nil, else: end_year),
        params["indexed"] == "true",
        today
      ]

      if stream_id do
        # An amount that didn't change keeps the date it was entered on, so it
        # keeps rising with inflation from there.
        Repo.query!(
          """
          update retirement_plan_streams
          set kind = $2, name = $3, annual_amount = $4, start_year = $5, end_year = $6, indexed = $7,
              valued_on = case when annual_amount = $4 and indexed = $7 then valued_on else $8 end,
              updated_at = now()
          where id = $1::text::uuid
          """,
          [stream_id | values]
        )
      else
        Repo.query!(
          """
          insert into retirement_plan_streams
            (retirement_plan_id, kind, name, annual_amount, start_year, end_year, indexed, valued_on, source, currency, created_at, updated_at)
          values ($1::text::uuid, $2, $3, $4, $5, $6, $7, $8, 'manual', 'USD', now(), now())
          """,
          [plan_id | values]
        )
      end

      {:ok, nil}
    end
  end

  def delete_stream(stream_id) do
    Repo.query!("delete from retirement_plan_streams where id = $1::text::uuid", [stream_id])
  end

  defp choose_accounts(plan_id, account_ids) do
    Repo.query!(
      "delete from retirement_plan_accounts where retirement_plan_id = $1::text::uuid",
      [plan_id]
    )

    Repo.query!(
      """
      insert into retirement_plan_accounts (retirement_plan_id, account_id, created_at, updated_at)
      select $1::text::uuid, id, now(), now() from unnest($2::text[]::uuid[]) as id
      """,
      [plan_id, account_ids]
    )
  end

  defp total_balance(accounts) do
    Enum.reduce(accounts, Decimal.new(0), &Decimal.add(&1.balance, &2))
  end

  defp share_saved(income, spending) do
    if Decimal.positive?(income) do
      income |> Decimal.sub(spending) |> Decimal.div(income) |> Decimal.max(0)
    else
      Decimal.new(0)
    end
  end

  defp simulation_stream(stream, inflation, today) do
    amount = Decimal.to_float(stream.annual_amount)

    todays_amount =
      if stream.indexed,
        do: amount * RetirementSimulation.inflation_between(stream.valued_on, today, inflation),
        else: amount

    stream
    |> Map.take([:kind, :start_year, :end_year, :indexed])
    |> Map.merge(%{amount: todays_amount, living_costs: stream.source == "seeded_living_costs"})
  end

  defp parse_percentages(params) do
    values = Enum.map(@percentages, &parse_percentage(&1, params[&1]))

    if :error in values,
      do: {:error, "Enter each percentage as a number between 0 and 100."},
      else: {:ok, values}
  end

  defp parse_percentage("savings_rate", ""), do: nil

  defp parse_percentage(field, text) do
    with {percent, ""} <- Decimal.parse(text || ""),
         true <- Decimal.compare(percent, 0) != :lt and Decimal.compare(percent, 100) != :gt,
         false <- field in ~w(safe_withdrawal_rate success_target) and Decimal.equal?(percent, 0) do
      Decimal.div(percent, 100)
    else
      _ -> :error
    end
  end

  defp parse_year(blank) when blank in [nil, ""], do: {:ok, nil}

  defp parse_year(text) do
    case Integer.parse(text) do
      {year, ""} when year in 1900..2200 -> {:ok, year}
      _ -> {:error, "Enter each year with four digits."}
    end
  end

  defp parse_end_age(text) do
    case Integer.parse(text || "") do
      {age, ""} when age in 50..120 -> {:ok, age}
      _ -> {:error, "Plan to an age between 50 and 120."}
    end
  end

  defp parse_positive_amount(text) do
    with {:ok, amount} <- Sure.TransactionEditing.parse_amount(text) do
      if Decimal.positive?(amount),
        do: {:ok, amount},
        else: {:error, "Enter an amount above zero."}
    end
  end

  defp parse_name(text) do
    case String.trim(text || "") do
      "" -> {:error, "Enter a name."}
      name -> {:ok, name}
    end
  end

  defp check_order(kind, start_year, end_year)
       when kind != "one_off" and is_integer(start_year) and is_integer(end_year) and
              end_year < start_year,
       do: {:error, "The last year is before the first year."}

  defp check_order(_, _, _), do: :ok
end
