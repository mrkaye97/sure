defmodule Sure.Accounts do
  alias Sure.Repo

  @account_columns """
  a.id::text, a.name, a.accountable_type as type, a.classification, a.institution_name,
  a.balance, a.cash_balance, a.exclude_from_reports, a.status
  """

  @doc "A SQL condition on the accounts alias `a`."
  def not_retirement_or_health_account_sql do
    """
    not exists (
      select 1 from investments i
      where i.id = a.accountable_id and a.accountable_type = 'Investment'
        and i.subtype in (
          '401k', 'roth_401k', '403b', '457b', 'tsp', 'ira', 'roth_ira', 'sep_ira', 'simple_ira',
          '529_plan', 'hsa', 'pension', 'retirement'
        )
    )
    and not exists (
      select 1 from depositories d
      where d.id = a.accountable_id and a.accountable_type = 'Depository' and d.subtype = 'hsa'
    )
    """
  end

  def list_open_accounts do
    Repo.rows!("""
    select #{@account_columns}
    from accounts a
    where a.status in ('draft', 'active')
    order by array_position(array['Depository', 'Investment', 'CreditCard'], a.accountable_type::text),
             lower(a.name)
    """)
  end

  def get_account(id) do
    "select #{@account_columns} from accounts a where a.id::text = $1"
    |> Repo.rows!([id])
    |> List.first()
  end

  def net_worth(accounts) do
    accounts
    |> Enum.reject(& &1.exclude_from_reports)
    |> Enum.reduce(Decimal.new(0), fn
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
        where account_id::text = $1 and account_provider_id is not null
      )
      select s.ticker, s.name, h.qty, h.price, h.amount, h.cost_basis, h.date
      from holdings h
      join securities s on s.id = h.security_id
      cross join latest_snapshot
      where h.account_id::text = $1
        and h.qty <> 0
        and case
              when latest_snapshot.date is not null then
                h.account_provider_id is not null and h.date = latest_snapshot.date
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
      select e.id::text, e.date, e.name, e.amount, e.excluded, e.entryable_type as type,
             c.name as category_name, c.color as category_color,
             t.kind, coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true' as pending
      from entries e
      left join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
      left join categories c on c.id = t.category_id
      where e.account_id::text = $1
        and not exists (select 1 from entries part where part.parent_entry_id = e.id)
      order by e.date desc, (e.entryable_type = 'Valuation') desc, e.created_at desc, e.id desc
      limit $2 offset $3
      """,
      [account_id, limit, offset]
    )
  end
end
