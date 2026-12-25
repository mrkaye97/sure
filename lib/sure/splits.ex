defmodule Sure.Splits do
  @moduledoc """
  Divides a transaction into parts with their own names and categories. The
  original stays in the database, excluded, so that balances and bank syncs can
  still use it.
  """

  alias Sure.{Repo, TransactionEditing}

  def list_parts(entry_id) do
    Repo.rows!(
      """
      select e.id::text, e.name, e.amount, e.date, e.excluded, t.category_id::text, c.name as category_name
      from entries e
      join transactions t on t.id = e.entryable_id
      left join categories c on c.id = t.category_id
      where e.parent_entry_id::text = $1
      order by e.date, e.created_at, e.id
      """,
      [entry_id]
    )
  end

  def splittable?(transaction) do
    not (transaction.pending or transaction.parent_entry_id != nil or
           TransactionEditing.transfer?(transaction) or
           (transaction.excluded and not transaction.split))
  end

  @doc """
  Replaces the transaction's parts. Each part has a name, an amount, a category,
  whether it's excluded, and a date. The amounts must add up to the original.
  """
  def split(entry_id, parts) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([entry_id])
      transaction = TransactionEditing.get(entry_id)

      with :ok <- check_splittable(transaction),
           :ok <- check_parts(parts, transaction.amount),
           :ok <- delete_parts(entry_id) do
        Enum.each(parts, &insert_part(entry_id, &1))

        Repo.query!(
          "update entries set excluded = true, user_modified = true, updated_at = now() where id = $1::text::uuid",
          [entry_id]
        )

        {:ok, nil}
      end
    end)
  end

  @doc "Divides a yearly charge into one part for each month of its year."
  def spread_over_year(entry_id) do
    transaction = TransactionEditing.get(entry_id)
    split(entry_id, monthly_parts(transaction))
  end

  def monthly_parts(transaction) do
    monthly_amount = transaction.amount |> Decimal.div(12) |> Decimal.round(2)
    last_amount = Decimal.sub(transaction.amount, Decimal.mult(monthly_amount, 11))

    for month <- 1..12 do
      %{
        name: "#{transaction.name} (#{month} of 12)",
        amount: if(month == 12, do: last_amount, else: monthly_amount),
        category_id: transaction.category_id,
        excluded: false,
        date: Date.new!(transaction.date.year, month, 1)
      }
    end
  end

  def undo_split(entry_id) do
    Repo.transact(fn ->
      TransactionEditing.lock_transactions([entry_id])

      with :ok <- delete_parts(entry_id) do
        Repo.query!(
          "update entries set excluded = false, updated_at = now() where id = $1::text::uuid",
          [entry_id]
        )

        {:ok, nil}
      end
    end)
  end

  defp check_splittable(transaction) do
    if splittable?(transaction), do: :ok, else: {:error, "This transaction can't be split."}
  end

  defp check_parts(parts, total) do
    sum = Enum.reduce(parts, Decimal.new(0), &Decimal.add(&1.amount, &2))

    cond do
      length(parts) < 2 -> {:error, "Add at least two parts."}
      Enum.any?(parts, &(String.trim(&1.name) == "")) -> {:error, "Give every part a name."}
      not Decimal.equal?(sum, total) -> {:error, "The parts must add up to the original amount."}
      true -> :ok
    end
  end

  defp delete_parts(entry_id) do
    [%{in_transfer: in_transfer}] =
      Repo.rows!(
        """
        select exists (
          select 1
          from entries part
          join transfers on part.entryable_id in (transfers.inflow_transaction_id, transfers.outflow_transaction_id)
          where part.parent_entry_id = $1::text::uuid
        ) as in_transfer
        """,
        [entry_id]
      )

    if in_transfer do
      {:error, "A part of this split is linked as a transfer. Unlink it first."}
    else
      entry_id
      |> list_parts()
      |> Enum.map(& &1.id)
      |> TransactionEditing.delete_with_transactions()

      :ok
    end
  end

  defp insert_part(entry_id, part) do
    Repo.query!(
      """
      with original as (
        select e.*, t.merchant_id, t.kind, t.investment_activity_label
        from entries e
        join transactions t on t.id = e.entryable_id
        where e.id = $1::text::uuid
      ),
      new_transaction as (
        insert into transactions (category_id, merchant_id, kind, investment_activity_label, created_at, updated_at)
        select $5::text::uuid, merchant_id, kind, investment_activity_label, clock_timestamp(), clock_timestamp()
        from original
        returning id
      )
      insert into entries (
        parent_entry_id, account_id, entryable_type, entryable_id, name, amount, date, excluded,
        currency, import_id, import_locked, created_at, updated_at
      )
      select original.id, original.account_id, 'Transaction', new_transaction.id, $2, $3, $4, $6,
             original.currency, original.import_id, original.import_locked, clock_timestamp(), clock_timestamp()
      from original
      cross join new_transaction
      """,
      [entry_id, String.trim(part.name), part.amount, part.date, part.category_id, part.excluded]
    )
  end
end
