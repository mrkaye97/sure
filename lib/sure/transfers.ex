defmodule Sure.Transfers do
  @moduledoc "Links the two sides of money moved between the family's own accounts."

  alias Sure.{Repo, TransactionEditing}

  @days_between_sides 4

  @doc "The other side of the transfer this transaction belongs to, or nil."
  def other_side(transaction_id) do
    """
    select tr.id::text as transfer_id, e.id::text as entry_id, e.name, e.date, a.name as account_name
    from transfers tr
    join entries e
      on e.entryable_type = 'Transaction'
     and e.entryable_id = case when tr.inflow_transaction_id::text = $1
                               then tr.outflow_transaction_id else tr.inflow_transaction_id end
    join accounts a on a.id = e.account_id
    where $1 in (tr.inflow_transaction_id::text, tr.outflow_transaction_id::text)
    """
    |> Repo.rows!([transaction_id])
    |> List.first()
  end

  @doc "Transactions of the opposite amount in other accounts, closest date first."
  def possible_other_sides(entry_id) do
    Repo.rows!(
      """
      select other.id::text as entry_id, other.name, other.date, a.name as account_name
      from entries e
      join entries other
        on other.entryable_type = 'Transaction'
       and other.amount = -e.amount
       and other.account_id <> e.account_id
       and other.date between e.date - $2::int and e.date + $2::int
       and not other.excluded
      join accounts a on a.id = other.account_id and a.status in ('draft', 'active')
      where e.id::text = $1
        and e.amount <> 0
        and not e.excluded
        and not exists (
          select 1 from transfers tr
          where tr.inflow_transaction_id in (e.entryable_id, other.entryable_id)
             or tr.outflow_transaction_id in (e.entryable_id, other.entryable_id)
        )
      order by abs(other.date - e.date), other.id
      """,
      [entry_id, @days_between_sides]
    )
  end

  @doc """
  Links transactions of opposite amounts that nobody has rejected as a match,
  closest dates first. Money leaving a credit card is left out: it's almost always
  a purchase that happens to have the same amount as something else.
  """
  def link_matching do
    Repo.transact(fn ->
      """
      select outflow.id::text as outflow_id, inflow.id::text as inflow_id
      from entries inflow
      join entries outflow
        on outflow.entryable_type = 'Transaction'
       and outflow.amount = -inflow.amount
       and outflow.account_id <> inflow.account_id
       and outflow.date between inflow.date - $1::int and inflow.date + $1::int
       and not outflow.excluded
      join accounts to_account on to_account.id = inflow.account_id and to_account.status in ('draft', 'active')
      join accounts from_account on from_account.id = outflow.account_id and from_account.status in ('draft', 'active')
      where inflow.entryable_type = 'Transaction'
        and inflow.amount < 0
        and not inflow.excluded
        and from_account.accountable_type <> 'CreditCard'
        and not exists (select 1 from entries part where part.parent_entry_id in (inflow.id, outflow.id))
        and not exists (
          select 1 from transfers tr
          where tr.inflow_transaction_id in (inflow.entryable_id, outflow.entryable_id)
             or tr.outflow_transaction_id in (inflow.entryable_id, outflow.entryable_id)
        )
        and not exists (
          select 1 from rejected_transfers rejected
          where rejected.inflow_transaction_id = inflow.entryable_id
            and rejected.outflow_transaction_id = outflow.entryable_id
        )
      order by abs(outflow.date - inflow.date), inflow.date, inflow.id, outflow.id
      """
      |> Repo.rows!([@days_between_sides])
      |> Enum.reduce(MapSet.new(), fn %{outflow_id: outflow_id, inflow_id: inflow_id}, linked ->
        if outflow_id in linked or inflow_id in linked do
          linked
        else
          insert(outflow_id, inflow_id)
          MapSet.union(linked, MapSet.new([outflow_id, inflow_id]))
        end
      end)

      {:ok, nil}
    end)
  end

  def link(entry_id, other_entry_id) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([entry_id, other_entry_id])

      if Enum.any?(possible_other_sides(entry_id), &(&1.entry_id == other_entry_id)) do
        insert(entry_id, other_entry_id)
        {:ok, nil}
      else
        {:error, "These two transactions can't be linked anymore."}
      end
    end)
  end

  @doc "Makes both sides ordinary transactions, and records that they aren't a match."
  def unlink(transfer_id) do
    Repo.transact(fn ->
      Repo.query!(
        """
        with removed as (
          delete from transfers where id = $1::text::uuid
          returning inflow_transaction_id, outflow_transaction_id
        ),
        rejected as (
          insert into rejected_transfers (inflow_transaction_id, outflow_transaction_id, created_at, updated_at)
          select inflow_transaction_id, outflow_transaction_id, now(), now() from removed
          on conflict do nothing
        )
        update transactions t
        set kind = 'standard', locked_attributes = coalesce(t.locked_attributes, '{}') - 'kind', updated_at = now()
        from removed
        where t.id in (removed.inflow_transaction_id, removed.outflow_transaction_id)
        """,
        [transfer_id]
      )

      {:ok, nil}
    end)
  end

  defp insert(entry_id, other_entry_id) do
    Repo.query!(
      """
      with sides as (
        select outflow.entryable_id as outflow_id, inflow.entryable_id as inflow_id, outflow.amount,
               case
                 when to_account.accountable_type = 'CreditCard' then 'cc_payment'
                 when to_account.accountable_type = 'Investment' and from_account.accountable_type <> 'Investment'
                   then 'investment_contribution'
                 else 'funds_movement'
               end as outflow_kind
        from entries outflow
        join entries inflow on inflow.id = any($1::text[]::uuid[]) and inflow.amount < 0
        join accounts from_account on from_account.id = outflow.account_id
        join accounts to_account on to_account.id = inflow.account_id
        where outflow.id = any($1::text[]::uuid[]) and outflow.amount > 0
      ),
      transfer as (
        insert into transfers (inflow_transaction_id, outflow_transaction_id, amount, status, created_at, updated_at)
        select inflow_id, outflow_id, amount, 'confirmed', now(), now() from sides
      )
      update transactions t
      set kind = case when t.id = sides.inflow_id then 'funds_movement' else sides.outflow_kind end,
          category_id = case
            when t.id = sides.outflow_id and sides.outflow_kind = 'investment_contribution'
              then coalesce(t.category_id, (select id from categories where name = 'Investment Contributions'))
            else t.category_id
          end,
          updated_at = now()
      from sides
      where t.id in (sides.inflow_id, sides.outflow_id)
      """,
      [[entry_id, other_entry_id]]
    )
  end
end
