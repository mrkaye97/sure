defmodule Sure.AccountHistory do
  @moduledoc """
  An account's holdings and balances on every day, calculated from its entries and
  prices. `accounts.history_valid_until` is the last day that is up to date. It's
  null when nothing has been calculated yet.
  """

  alias Sure.{BalanceCalculation, HoldingCalculation, Repo}

  @doc "Call this in the same database transaction as any change to an entry or bank holding."
  def changed_on(account_id, date) do
    Repo.query!(
      """
      update accounts set history_valid_until = $2::date - 1
      where id = $1::text::uuid and history_valid_until >= $2
      """,
      [account_id, date]
    )
  end

  def bring_all_up_to_date(today) do
    for %{id: id} <-
          Repo.rows!(
            "select id::text from accounts where history_valid_until is null or history_valid_until < $1",
            [today]
          ) do
      bring_up_to_date(id, today)
    end

    :ok
  end

  def bring_up_to_date(account_id, today) do
    {:ok, _} =
      Repo.transact(fn ->
        [%{valid_until: valid_until}] =
          Repo.rows!(
            "select history_valid_until as valid_until from accounts where id = $1::text::uuid for update",
            [account_id]
          )

        if valid_until == nil or Date.before?(valid_until, today) do
          account = load_account(account_id, today)
          known_day = valid_until && load_known_day(account, valid_until)
          store(account_id, calculate_from(account, known_day, today), today)
        end

        {:ok, nil}
      end)

    :ok
  end

  # Quantities and the cash of linked accounts are calculated backwards from today,
  # so a change can also affect the days before it. Then the known day no longer
  # comes out as it was stored, and everything is calculated again.
  defp calculate_from(account, nil, today), do: calculate(account, nil, today)

  defp calculate_from(account, known_day, today) do
    history = calculate(account, known_day, today)

    if on_day(history, known_day.date) == on_day(known_day, known_day.date),
      do: history,
      else: calculate(account, nil, today)
  end

  defp on_day(%{holdings: holdings, balances: balances}, date) do
    %{
      quantities:
        for(h <- holdings, h.date == date, into: %{}, do: {h.security_id, rounded(h.quantity)}),
      balances: for(b <- balances, b.date == date, do: {rounded(b.balance), rounded(b.cash)})
    }
  end

  defp rounded(decimal), do: decimal |> Decimal.round(4) |> Decimal.normalize()

  # The bank's reports replace what was calculated, so a day with a report doesn't
  # show whether the calculation still gives the same quantities.
  defp load_known_day(account, valid_until) do
    known_day =
      Repo.rows!(
        """
        select date, end_balance as balance, end_cash_balance as cash
        from balances b
        where account_id = $1::text::uuid and date <= $2 and date > $3 and date >= $4
          and not exists (
            select 1 from holdings h
            where h.account_id = b.account_id and h.date = b.date and h.account_provider_id is not null
          )
        order by date desc
        limit 1
        """,
        [account.id, valid_until, account.first_entry_date, account.first_balance_date]
      )

    with [balance] <- known_day do
      holdings =
        Repo.rows!(
          """
          select security_id::text, date, qty as quantity
          from holdings where account_id = $1::text::uuid and date = $2
          """,
          [account.id, balance.date]
        )

      %{date: balance.date, balances: [balance], holdings: holdings}
    else
      [] -> nil
    end
  end

  defp calculate(account, known_day, today) do
    history_start = Date.add(account.first_entry_date, -1)
    first_date = if known_day, do: known_day.date, else: history_start

    holdings =
      HoldingCalculation.daily_holdings(
        first_date,
        today,
        load_trades(account.id),
        load_bank_holdings(account.id),
        load_market_prices(account.id, history_start, first_date),
        load_stock_splits()
      )

    %{
      first_date: known_day && known_day.date,
      holdings: holdings,
      balances: daily_balances(account, known_day, holdings, today)
    }
  end

  defp store(account_id, history, today) do
    store_holdings(account_id, history.holdings, history.first_date)
    store_balances(account_id, history.balances, history.first_date)
    store_current_balance_of_manual_account(account_id, List.last(history.balances))

    Repo.query!("update accounts set history_valid_until = $2 where id = $1::text::uuid", [
      account_id,
      today
    ])
  end

  defp daily_balances(account, known_day, holdings, today) do
    first_date = if known_day, do: known_day.date, else: account.first_balance_date
    cash_changes = load_cash_changes(account, first_date, today)
    valuations = load_valuations(account.id, today)
    opening = Enum.find(valuations, &(&1.kind == "opening_anchor"))
    holdings_values = Enum.reduce(holdings, %{}, &add_to_holdings_value/2)

    if account.linked do
      current =
        Enum.find(valuations, &(&1.kind == "current_anchor")) ||
          %{date: today, balance: account.balance}

      reconciliations =
        for v <- valuations, v.kind == "reconciliation", into: %{}, do: {v.date, v.balance}

      BalanceCalculation.backward_from_current_balance(
        first_date,
        current,
        opening,
        cash_changes,
        holdings_values,
        reconciliations
      )
    else
      {starting_balance, cash_changes} =
        case known_day do
          %{balances: [%{balance: balance}]} -> {balance, Map.delete(cash_changes, first_date)}
          nil -> {if(opening, do: opening.balance, else: Decimal.new(0)), cash_changes}
        end

      BalanceCalculation.forward_from_opening_balance(
        first_date,
        account.last_entry_date || today,
        starting_balance,
        cash_changes,
        holdings_values,
        Map.new(valuations, &{&1.date, &1.balance})
      )
    end
  end

  defp add_to_holdings_value(holding, values) do
    Map.update(values, holding.date, holding.amount, &Decimal.add(&1, holding.amount))
  end

  defp store_holdings(account_id, holdings, first_date) do
    Repo.query!(
      """
      with calculated as (
        select * from unnest(
          $2::text[]::uuid[], $3::date[], $4::numeric[], $5::numeric[], $6::numeric[], $7::numeric[]
        ) as row (security_id, date, qty, price, amount, cost_basis)
      ),
      removed as (
        delete from holdings h
        where h.account_id = $1::text::uuid
          and h.account_provider_id is null
          and ($8::date is null or h.date >= $8)
          and not exists (
            select 1 from calculated c where c.security_id = h.security_id and c.date = h.date
          )
      )
      insert into holdings (
        account_id, security_id, date, qty, price, amount, currency,
        cost_basis, cost_basis_source, created_at, updated_at
      )
      select $1::text::uuid, security_id, date, qty, price, amount, 'USD',
             cost_basis, case when cost_basis is not null then 'calculated' end, now(), now()
      from calculated
      on conflict (account_id, security_id, date, currency) do update
      set qty = excluded.qty,
          price = excluded.price,
          amount = excluded.amount,
          cost_basis = excluded.cost_basis,
          cost_basis_source = case
            when holdings.account_provider_id is not null and holdings.cost_basis_source = 'provider'
              then 'provider'
            else excluded.cost_basis_source
          end,
          updated_at = now()
      where (holdings.qty, holdings.price, holdings.amount, holdings.cost_basis)
        is distinct from (excluded.qty, excluded.price, excluded.amount, excluded.cost_basis)
      """,
      [
        account_id,
        Enum.map(holdings, & &1.security_id),
        Enum.map(holdings, & &1.date),
        Enum.map(holdings, & &1.quantity),
        Enum.map(holdings, & &1.price),
        Enum.map(holdings, & &1.amount),
        Enum.map(holdings, & &1.average_cost),
        first_date
      ]
    )
  end

  # end_balance and end_cash_balance are generated from the start columns and the
  # day's movements. Nothing reads the movements, so they stay zero.
  defp store_balances(account_id, balances, first_date) do
    Repo.query!(
      """
      with calculated as (
        select row.date, row.balance::numeric(19,4) as balance, row.cash::numeric(19,4) as cash
        from unnest($2::date[], $3::numeric[], $4::numeric[]) as row (date, balance, cash)
      ),
      removed as (
        delete from balances b
        where b.account_id = $1::text::uuid
          and ($5::date is null or b.date >= $5)
          and not exists (select 1 from calculated c where c.date = b.date)
      )
      insert into balances (
        account_id, date, balance, cash_balance, start_cash_balance, start_non_cash_balance,
        flows_factor, currency, created_at, updated_at
      )
      select a.id, c.date, c.balance, c.cash, c.cash, c.balance - c.cash,
             case when a.classification = 'asset' then 1 else -1 end, 'USD', now(), now()
      from calculated c
      join accounts a on a.id = $1::text::uuid
      on conflict (account_id, date, currency) do update
      set balance = excluded.balance,
          cash_balance = excluded.cash_balance,
          start_cash_balance = excluded.start_cash_balance,
          start_non_cash_balance = excluded.start_non_cash_balance,
          flows_factor = excluded.flows_factor,
          cash_inflows = 0, cash_outflows = 0, cash_adjustments = 0,
          non_cash_inflows = 0, non_cash_outflows = 0, non_cash_adjustments = 0,
          net_market_flows = 0,
          updated_at = now()
      where (balances.end_balance, balances.end_cash_balance)
        is distinct from (excluded.balance, excluded.cash_balance)
      """,
      [
        account_id,
        Enum.map(balances, & &1.date),
        Enum.map(balances, & &1.balance),
        Enum.map(balances, & &1.cash),
        first_date
      ]
    )
  end

  # A linked account's current balance comes from its bank.
  defp store_current_balance_of_manual_account(account_id, last_balance) do
    Repo.query!(
      """
      update accounts a
      set balance = $2, cash_balance = $3, updated_at = now()
      where a.id = $1::text::uuid
        and a.status in ('draft', 'active')
        and a.plaid_account_id is null
        and not exists (select 1 from account_providers ap where ap.account_id = a.id)
        and (a.balance, a.cash_balance) is distinct from ($2::numeric(19,4), $3::numeric(19,4))
      """,
      [account_id, last_balance.balance, last_balance.cash]
    )
  end

  defp load_account(account_id, today) do
    [account] =
      Repo.rows!(
        """
        select a.id::text, a.balance, a.classification,
               a.plaid_account_id is not null
                 or exists (select 1 from account_providers ap where ap.account_id = a.id) as linked,
               coalesce(min(e.date), $2) as first_entry_date,
               max(e.date) filter (where e.date <= $2 and not #{pending_sql()}) as last_entry_date,
               least(
                 coalesce(
                   min(e.date) filter (where v.kind = 'opening_anchor'),
                   least(
                     min(e.date) filter (where v.id is not null),
                     min(e.date) filter (where v.id is null) - 1
                   )
                 ),
                 min(e.date) filter (where not #{pending_sql()}),
                 $2
               ) as first_balance_date
        from accounts a
        left join entries e on e.account_id = a.id
        left join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
        left join valuations v on v.id = e.entryable_id and e.entryable_type = 'Valuation'
        where a.id::text = $1
        group by a.id
        """,
        [account_id, today]
      )

    account
  end

  defp load_trades(account_id) do
    Repo.rows!(
      """
      select tr.security_id::text, e.date, tr.qty as quantity, tr.price, tr.fee,
             tr.investment_activity_label as label
      from entries e
      join trades tr on tr.id = e.entryable_id and e.entryable_type = 'Trade'
      where e.account_id = $1::text::uuid
      order by e.date, e.created_at, tr.qty < 0, e.id
      """,
      [account_id]
    )
  end

  defp load_bank_holdings(account_id) do
    Repo.rows!(
      """
      select security_id::text, date, qty as quantity, price, amount,
             case when cost_basis_source = 'provider' then cost_basis end as average_cost
      from holdings
      where account_id = $1::text::uuid and account_provider_id is not null
      order by date
      """,
      [account_id]
    )
  end

  # Includes the last price before `first_date`, for days without a price.
  defp load_market_prices(account_id, history_start, first_date) do
    """
    with held as (
      select tr.security_id
      from entries e
      join trades tr on tr.id = e.entryable_id and e.entryable_type = 'Trade'
      where e.account_id = $1::text::uuid
      union
      select security_id from holdings
      where account_id = $1::text::uuid and account_provider_id is not null
    ),
    needed as materialized (
      select security_id,
             coalesce(
               (select max(date) from security_prices p
                where p.security_id = held.security_id and p.date between $2 and $3),
               $3
             ) as first_date
      from held
    )
    select p.security_id::text, p.date, p.price
    from needed
    join security_prices p on p.security_id = needed.security_id and p.date >= needed.first_date
    """
    |> Repo.rows!([account_id, history_start, first_date])
    |> Map.new(&{{&1.security_id, &1.date}, &1.price})
  end

  defp load_stock_splits do
    """
    select security_id::text, ex_date as date, numerator, denominator
    from security_splits
    order by ex_date
    """
    |> Repo.rows!()
    |> Enum.group_by(& &1.security_id)
  end

  # A charge spread over several months still left the account on one day, so the
  # original charge counts and its monthly parts don't. For other splits it's the
  # other way around.
  defp load_cash_changes(account, first_date, today) do
    """
    select e.date,
           sum(e.amount) * case when $3::text = 'asset' then -1 else 1 end as change
    from entries e
    left join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
    where e.account_id = $1::text::uuid
      and e.entryable_type in ('Transaction', 'Trade')
      and e.date between $4 and $2
      and not #{pending_sql()}
      and (not exists (select 1 from entries part where part.parent_entry_id = e.id)
           or #{spread_over_dates_sql("e")})
      and not exists (
        select 1 from entries parent
        where parent.id = e.parent_entry_id and #{spread_over_dates_sql("parent")}
      )
    group by e.date
    """
    |> Repo.rows!([account.id, today, account.classification, first_date])
    |> Map.new(&{&1.date, &1.change})
  end

  defp load_valuations(account_id, today) do
    Repo.rows!(
      """
      select e.date, e.amount as balance, v.kind
      from entries e
      join valuations v on v.id = e.entryable_id and e.entryable_type = 'Valuation'
      where e.account_id = $1::text::uuid and e.date <= $2
      """,
      [account_id, today]
    )
  end

  defp pending_sql, do: "coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true'"

  defp spread_over_dates_sql(entry) do
    "exists (select 1 from entries part where part.parent_entry_id = #{entry}.id and part.date <> #{entry}.date)"
  end
end
