defmodule Sure.Accounts do
  alias Sure.Repo

  @account_columns """
  a.id::text, a.name, a.type, a.classification, a.institution_name,
  a.balance, a.cash_balance, a.status
  """

  @doc "A SQL condition on the accounts alias `a`."
  def not_retirement_or_health_account_sql do
    """
    coalesce(a.subtype, '') not in (
      '401k', 'roth_401k', '403b', '457b', 'tsp', 'ira', 'roth_ira', 'sep_ira', 'simple_ira',
      '529_plan', 'hsa', 'pension', 'retirement'
    )
    """
  end

  def list_open_accounts do
    Repo.rows!("""
    select #{@account_columns}
    from accounts a
    where a.status = 'active'
    order by a.type, lower(a.name)
    """)
  end

  def get_account(id) do
    "select #{@account_columns} from accounts a where a.id::text = $1"
    |> Repo.rows!([id])
    |> List.first()
  end

  def net_worth(accounts) do
    Enum.reduce(accounts, Decimal.new(0), fn
      %{classification: "asset"} = account, total -> Decimal.add(total, account.balance)
      %{classification: "liability"} = account, total -> Decimal.sub(total, account.balance)
    end)
  end

  @doc """
  The bank's latest snapshot when the account has one, otherwise the newest row
  for each security.
  """
  def current_holdings(account_id) do
    Repo.rows!(
      """
      with latest_snapshot as (
        select max(date) as date
        from holdings
        where account_id::text = $1 and reported_by_bank
      )
      select s.ticker, s.name, h.qty, h.price, h.amount, h.cost_basis, h.date
      from holdings h
      join securities s on s.id = h.security_id
      cross join latest_snapshot
      where h.account_id::text = $1
        and h.qty <> 0
        and case
              when latest_snapshot.date is not null then
                h.reported_by_bank and h.date = latest_snapshot.date
              else
                not exists (
                  select 1 from holdings newer
                  where newer.account_id = h.account_id
                    and newer.security_id = h.security_id
                    and newer.date > h.date
                )
            end
      order by h.amount desc
      """,
      [account_id]
    )
  end

  @doc "Transactions, trades and valuations, newest first."
  def list_entries(account_id, limit, offset) do
    Repo.rows!(
      """
      with entries as (
        select id, date, name, amount, excluded, 'Transaction' as type, category_id, kind, pending, created_at
        from transactions t
        where account_id::text = $1
          and not exists (select 1 from transactions part where part.split_from_id = t.id)
        union all
        select id, date, name, amount, false, 'Trade', null, null, false, created_at
        from trades
        where account_id::text = $1
        union all
        select null, v.date,
               case
                 when v.kind = 'opening_anchor' and a.type = 'Investment' then 'Opening account value'
                 when v.kind = 'opening_anchor' then 'Opening balance'
                 when v.kind = 'current_anchor' and a.type = 'Investment' then 'Current account value'
                 when v.kind = 'current_anchor' then 'Current balance'
                 when a.type = 'Investment' then 'Manual value update'
                 else 'Manual balance update'
               end,
               v.balance, false, 'Valuation', null, null, false, v.created_at
        from valuations v
        join accounts a on a.id = v.account_id
        where a.id::text = $1
      )
      select e.id::text, e.date, e.name, e.amount, e.excluded, e.type,
             c.name as category_name, c.color as category_color, e.kind, e.pending
      from entries e
      left join categories c on c.id = e.category_id
      order by e.date desc, (e.type = 'Valuation') desc, e.created_at desc, e.id desc
      limit $2 offset $3
      """,
      [account_id, limit, offset]
    )
  end
end
