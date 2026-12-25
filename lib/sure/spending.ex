defmodule Sure.Spending do
  @moduledoc """
  Income and expenses. Positive amounts are money out, negative amounts money in.
  """
  alias Sure.Repo

  # Leaves out money moved between accounts, one-time transactions, investment
  # contributions, pending transactions and retirement or health accounts.
  @reportable_transactions """
  select e.date, e.amount, coalesce(c.parent_id, c.id) as top_level_category_id, c.name as category_name
  from entries e
  join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
  join accounts a on a.id = e.account_id
  left join categories c on c.id = t.category_id
  where e.date between $1 and $2
    and not e.excluded
    and a.status in ('draft', 'active')
    and not a.exclude_from_reports
    and t.kind not in ('funds_movement', 'cc_payment', 'one_time', 'investment_contribution')
    and coalesce(t.investment_activity_label, '') not in ('Transfer', 'Sweep In', 'Sweep Out', 'Exchange')
    and coalesce(t.extra -> 'plaid' ->> 'pending', 'false') <> 'true'
    and #{Sure.Accounts.not_retirement_or_health_account_sql()}
  """

  @doc "Spending minus refunds per top-level category, for categories that spent more than they got back."
  def net_spending_by_category(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select c.id::text as category_id,
             coalesce(c.name, 'Uncategorized') as name,
             coalesce(c.color, '#737373') as color,
             sum(r.amount) as total
      from reportable_transactions r
      left join categories c on c.id = r.top_level_category_id
      group by c.id
      having sum(r.amount) > 0
      order by total desc
      """,
      [from, to]
    )
  end

  @doc "Spending minus refunds, but at least zero, keyed by `{first_day_of_month, category_id}`."
  def net_spending_by_month_and_category(from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month,
           top_level_category_id::text as category_id,
           greatest(sum(amount), 0) as total
    from reportable_transactions
    group by 1, 2
    """
    |> Repo.rows!([from, to])
    |> Map.new(&{{&1.month, &1.category_id}, &1.total})
  end

  @doc "Total spent from the first date up to and including each day."
  def cumulative_daily_spending(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select day::date as date,
             sum(coalesce(sum(r.amount), 0)) over (order by day) as total
      from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 day') as day
      left join reportable_transactions r on r.date = day and r.amount > 0
      group by day
      order by day
      """,
      [from, to]
    )
  end

  def monthly_income_and_expenses(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select month::date as month,
             coalesce(-sum(r.amount) filter (where r.amount < 0), 0) as income,
             coalesce(sum(r.amount) filter (where r.amount > 0), 0) as expenses
      from generate_series(date_trunc('month', $1::date::timestamp), $2::date::timestamp, interval '1 month') as month
      left join reportable_transactions r on date_trunc('month', r.date::timestamp) = month
      group by month
      order by month
      """,
      [from, to]
    )
  end

  @doc """
  Income and spending over twelve months for the retirement plan. Income is the
  median month times twelve, without family gifts. Money back in a spending
  category lowers spending.
  """
  def yearly_income_and_spending(from, to) do
    [totals] =
      Repo.rows!(
        """
        with reportable_transactions as (#{@reportable_transactions}),
        classified as (
          select date_trunc('month', r.date::timestamp) as month, r.amount, r.category_name,
                 case when c.id is null then r.amount < 0 else c.name = 'Income' end as is_income
          from reportable_transactions r
          left join categories c on c.id = r.top_level_category_id
        ),
        monthly_income as (
          select -sum(amount) as income
          from classified
          where is_income and category_name is distinct from 'Family gifts'
          group by month
          having sum(amount) < 0
        )
        select coalesce((select percentile_cont(0.5) within group (order by income) from monthly_income) * 12, 0)::numeric(19, 4) as income,
               coalesce(sum(amount) filter (where not is_income), 0) as spending
        from classified
        """,
        [from, to]
      )

    totals
  end
end
