defmodule Sure.Spending do
  @moduledoc """
  Income and expenses. Positive amounts are money out, negative amounts money in.
  """
  alias Sure.Repo

  # Leaves out money moved between accounts, one-time transactions, investment
  # contributions and retirement or health accounts.
  @pending_and_reportable_transactions """
  select e.id as entry_id, t.id as transaction_id, t.category_id, e.date, e.amount,
         coalesce(c.parent_id, c.id) as top_level_category_id, c.name as category_name,
         coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true' as pending
  from entries e
  join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
  join accounts a on a.id = e.account_id
  left join categories c on c.id = t.category_id
  where e.date between $1 and $2
    and not e.excluded
    and a.status in ('draft', 'active')
    and not a.exclude_from_reports
    and t.kind not in ('funds_movement', 'cc_payment', 'one_time', 'investment_contribution')
    and coalesce(t.investment_activity_label not in ('Transfer', 'Sweep In', 'Sweep Out', 'Exchange'), true)
    and #{Sure.Accounts.not_retirement_or_health_account_sql()}
  """

  @reportable_transactions """
  select * from (#{@pending_and_reportable_transactions}) pending_and_reportable
  where not pending
  """

  @doc """
  Spending minus refunds, but at least zero, keyed by `{first_day_of_month, category_id}`.
  Uncategorized money in is income, not a refund.
  """
  def net_spending_by_month_and_category(from, to) do
    """
    with reportable_transactions as (#{@reportable_transactions})
    select date_trunc('month', date::timestamp)::date as month,
           top_level_category_id::text as category_id,
           greatest(sum(amount), 0) as total
    from reportable_transactions
    where top_level_category_id is not null or amount > 0
    group by 1, 2
    """
    |> Repo.rows!([from, to])
    |> Map.new(&{{&1.month, &1.category_id}, &1.total})
  end

  @doc """
  Total spent from the first date up to and including each day. Refunds are
  subtracted like in `net_spending_by_month_and_category/2`, so the last day of
  a month adds up to the same total.
  """
  def cumulative_daily_spending(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions}),
      category_totals as (
        select day::date as date, r.top_level_category_id, sum(r.amount) as total
        from generate_series($1::date::timestamp, $2::date::timestamp, interval '1 day') as day
        left join reportable_transactions r
          on r.date <= day and (r.top_level_category_id is not null or r.amount > 0)
        group by day, r.top_level_category_id
      )
      select date, sum(greatest(total, 0)) as total
      from category_totals
      group by date
      order by date
      """,
      [from, to]
    )
  end

  def pending_spending(from, to) do
    [%{total: total}] =
      Repo.rows!(
        """
        select coalesce(sum(amount), 0) as total
        from (#{@pending_and_reportable_transactions}) pending_and_reportable
        where pending and amount > 0
        """,
        [from, to]
      )

    total
  end

  @doc """
  Transactions without a category, and those where the classifier chose the
  category and nobody confirmed it.
  """
  def list_transactions_to_review(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions})
      select e.id::text, e.date, e.name, e.amount, a.name as account_name, r.category_id::text
      from reportable_transactions r
      join entries e on e.id = r.entry_id
      join transactions t on t.id = r.transaction_id
      join accounts a on a.id = e.account_id
      where r.category_id is null
         or (not coalesce(t.locked_attributes, '{}') ? 'category_id'
             and exists (
               select 1 from data_enrichments de
               where de.enrichable_type = 'Transaction'
                 and de.enrichable_id = t.id
                 and de.attribute_name = 'category_id'
                 and de.source = 'bayes'
                 and de.value = to_jsonb(t.category_id::text)
             ))
      order by e.date desc, e.created_at desc, e.id desc
      """,
      [from, to]
    )
  end

  @doc """
  A category with more refunds than spending counts as income. Uncategorized
  money in is income, not a refund.
  """
  def monthly_income_and_expenses(from, to) do
    Repo.rows!(
      """
      with reportable_transactions as (#{@reportable_transactions}),
      category_totals as (
        select date_trunc('month', date::timestamp) as month, sum(amount) as total
        from reportable_transactions
        group by 1, top_level_category_id, top_level_category_id is null and amount < 0
      )
      select month::date as month,
             coalesce(-sum(total) filter (where total < 0), 0) as income,
             coalesce(sum(total) filter (where total > 0), 0) as expenses
      from generate_series(date_trunc('month', $1::date::timestamp), $2::date::timestamp, interval '1 month') as month
      left join category_totals using (month)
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
        select coalesce((select percentile_cont(0.5) within group (order by income) from monthly_income) * 12, 0) as income,
               coalesce(sum(amount) filter (where not is_income), 0) as spending
        from classified
        """,
        [from, to]
      )

    totals
  end
end
