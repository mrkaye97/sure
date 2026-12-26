defmodule Sure.TransactionEditing do
  @moduledoc """
  Changes to single transactions. Every field a person changes is recorded in
  `edited_fields`, so that bank syncs and rules leave it alone.
  """

  alias Sure.{AccountHistory, Repo, Today}

  @transfer_kinds ~w(funds_movement cc_payment investment_contribution)

  def get(transaction_id) do
    """
    select t.id::text, t.account_id::text, a.name as account_name,
           t.name, t.date, t.amount, nullif(trim(t.notes), '') as notes, t.excluded, t.split_from_id::text,
           t.category_id::text, t.kind,
           t.external_id is not null as from_bank, t.pending,
           exists (select 1 from transactions part where part.split_from_id = t.id) as split
    from transactions t
    join accounts a on a.id = t.account_id
    where t.id::text = $1
    """
    |> Repo.rows!([transaction_id])
    |> List.first()
  end

  def transfer?(transaction), do: transaction.kind in @transfer_kinds

  def date_and_amount_editable?(transaction) do
    not (transaction.from_bank or transaction.split or transaction.split_from_id != nil or
           transfer?(transaction))
  end

  # The incoming side of a transfer has no category, so budgets count it once.
  def category_editable?(transaction), do: transaction.kind not in ~w(funds_movement cc_payment)

  def deletable?(transaction) do
    not (transaction.from_bank or transaction.split_from_id != nil or transfer?(transaction))
  end

  @doc """
  Saves the form fields that changed. Fields that can't be edited on this
  transaction are ignored. Returns `{:error, message}` when a value isn't valid.
  """
  def update(transaction_id, params) do
    Repo.transact(fn ->
      lock_transactions([transaction_id])
      transaction = get(transaction_id)

      with {:ok, new_values} <- parse(params, transaction) do
        changes =
          Map.filter(new_values, fn {field, value} -> changed?(transaction[field], value) end)

        save(transaction, changes)

        if Map.has_key?(changes, :date) or Map.has_key?(changes, :amount) do
          recalculate_history(
            transaction.account_id,
            Enum.min([transaction.date, changes[:date] || transaction.date], Date)
          )
        end

        {:ok, get(transaction_id)}
      end
    end)
  end

  @doc """
  Sets the category of each transaction that can have one. Choosing the category
  that a transaction already has confirms it. Returns how many changed.
  """
  def set_category(transaction_ids, category_id) do
    %{num_rows: count} =
      Repo.query!(
        """
        update transactions t
        set category_id = $2::text::uuid,
            edited_fields = #{add_to_edited_fields_sql("'{category_id}'")},
            updated_at = now()
        where t.id = any($1::text[]::uuid[])
          and t.kind not in ('funds_movement', 'cc_payment')
          and (t.category_id is distinct from $2::text::uuid
               or 'category_id' <> all(t.edited_fields))
        """,
        [transaction_ids, category_id]
      )

    count
  end

  def delete(transaction_id) do
    Repo.transact(fn ->
      lock_transactions([transaction_id])
      transaction = get(transaction_id)

      if deletable?(transaction) do
        delete_with_split_parts([transaction_id])
        recalculate_history(transaction.account_id, transaction.date)
        {:ok, nil}
      else
        {:error, "This transaction can't be deleted."}
      end
    end)
  end

  defp recalculate_history(account_id, first_changed_date) do
    AccountHistory.changed_on(account_id, first_changed_date)
    AccountHistory.bring_up_to_date(account_id, Today.date())
  end

  @doc "For a transaction marked as a transfer whose other side isn't linked."
  def mark_as_not_a_transfer(transaction_id) do
    Repo.query!(
      """
      update transactions t
      set kind = 'standard',
          edited_fields = #{add_to_edited_fields_sql("'{kind}'")},
          updated_at = now()
      where t.id = $1::text::uuid
        and not exists (
          select 1 from transfers tr where t.id in (tr.inflow_transaction_id, tr.outflow_transaction_id)
        )
      """,
      [transaction_id]
    )

    :ok
  end

  @doc """
  Deletes transactions and their split parts. The other side of a deleted transfer
  becomes an ordinary transaction.
  """
  def delete_with_split_parts(transaction_ids) do
    Repo.query!(
      """
      update transactions other
      set kind = 'standard', updated_at = now()
      from transactions t
      join transfers tr on t.id in (tr.inflow_transaction_id, tr.outflow_transaction_id)
      where (t.id = any($1::text[]::uuid[]) or t.split_from_id = any($1::text[]::uuid[]))
        and other.id in (tr.inflow_transaction_id, tr.outflow_transaction_id)
        and other.id <> t.id
      """,
      [transaction_ids]
    )

    Repo.query!("delete from transactions where id = any($1::text[]::uuid[])", [transaction_ids])
  end

  def lock_transactions(transaction_ids) do
    Repo.query!(
      "select 1 from transactions where id = any($1::text[]::uuid[]) order by id for update",
      [
        transaction_ids
      ]
    )
  end

  @doc "Reads an amount such as `$1,234.50`."
  def parse_amount(text) when is_binary(text) do
    case text |> String.replace(~r/[$,\s]/, "") |> Decimal.parse() do
      {%Decimal{coef: coefficient} = amount, ""} when is_integer(coefficient) -> {:ok, amount}
      _ -> {:error, "Enter an amount such as 12.50."}
    end
  end

  def parse_amount(_), do: {:error, "Enter an amount."}

  defp parse(params, transaction) do
    values = %{
      name: String.trim(params["name"] || transaction.name),
      notes: blank_to_nil(Map.get(params, "notes", transaction.notes)),
      excluded: checked(params["excluded"], transaction.excluded),
      kind: kind(params["one_time"], transaction),
      category_id:
        if(category_editable?(transaction),
          do: blank_to_nil(Map.get(params, "category_id", transaction.category_id)),
          else: transaction.category_id
        )
    }

    cond do
      values.name == "" -> {:error, "Enter a name."}
      date_and_amount_editable?(transaction) -> parse_date_and_amount(values, params, transaction)
      true -> {:ok, values}
    end
  end

  # The form shows money coming in as positive. The database stores it as negative.
  defp parse_date_and_amount(values, params, transaction) do
    shown_amount = transaction.amount |> Decimal.negate() |> Decimal.to_string(:normal)

    with {:ok, amount} <- parse_amount(Map.get(params, "amount", shown_amount)),
         {:ok, date} <- parse_date(Map.get(params, "date", Date.to_iso8601(transaction.date))) do
      {:ok, Map.merge(values, %{amount: Decimal.negate(amount), date: date})}
    end
  end

  defp parse_date(text) do
    with {:error, _} <- Date.from_iso8601(text), do: {:error, "Enter a date."}
  end

  defp kind(one_time, %{kind: kind}) when kind in ["standard", "one_time"] do
    if checked(one_time, kind == "one_time"), do: "one_time", else: "standard"
  end

  defp kind(_one_time, %{kind: kind}), do: kind

  defp checked(nil, current), do: current
  defp checked(value, _current), do: value == "true"

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(text), do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp changed?(%Decimal{} = old, new), do: not Decimal.equal?(old, new)
  defp changed?(old, new), do: old != new

  defp save(_transaction, changes) when changes == %{}, do: :ok

  defp save(transaction, changes) do
    saved = Map.merge(transaction, changes)

    Repo.query!(
      """
      update transactions
      set name = $2, date = $3, amount = $4, notes = $5, excluded = $6,
          category_id = $7::text::uuid, kind = $8, rules_checked_at = null,
          edited_fields = #{add_to_edited_fields_sql("$9")},
          updated_at = now()
      where id = $1::text::uuid
      """,
      [
        transaction.id,
        saved.name,
        saved.date,
        saved.amount,
        saved.notes,
        saved.excluded,
        saved.category_id,
        saved.kind,
        changes |> Map.keys() |> Enum.map(&to_string/1)
      ]
    )
  end

  defp add_to_edited_fields_sql(fields) do
    "array(select unnest(edited_fields) union select unnest(#{fields}::text[]) order by 1)"
  end
end
