defmodule Sure.BalanceHistory do
  alias Sure.Repo

  @maximum_points 370

  @doc """
  Net worth between two dates. Closed accounts count until the day before they
  were closed.
  """
  def net_worth(from, to) do
    Repo.rows!(
      """
      select day::date as date,
             coalesce(sum((
               select case when a.classification = 'asset' then b.balance else -b.balance end
               from balances b
               where b.account_id = a.id and b.date <= day
               order by b.date desc
               limit 1
             )), 0) as value
      from generate_series($2::date::timestamp, $1::date::timestamp, make_interval(days => -$3::int)) as day
      left join accounts a
        on a.status in ('draft', 'active', 'disabled')
       and not a.exclude_from_reports
       and (a.status <> 'disabled' or day < coalesce(a.disabled_at, a.updated_at)::date)
      group by day
      order by day
      """,
      [from, to, days_between_points(from, to)]
    )
  end

  @doc "One account's balance. A credit card's balance is the amount owed."
  def account_balance(account_id, from, to) do
    Repo.rows!(
      """
      select day::date as date,
             coalesce((
               select b.balance
               from balances b
               where b.account_id = a.id and b.date <= day
               order by b.date desc
               limit 1
             ), 0) as value
      from accounts a
      cross join generate_series($2::date::timestamp, $1::date::timestamp, make_interval(days => -$3::int)) as day
      where a.id::text = $4
      order by day
      """,
      [from, to, days_between_points(from, to), account_id]
    )
  end

  def first_date do
    [%{date: date}] = Repo.rows!("select min(date) as date from balances")
    date
  end

  defp days_between_points(from, to), do: div(Date.diff(to, from), @maximum_points) + 1
end
