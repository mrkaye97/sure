defmodule Sure.BankTransactions do
  @moduledoc """
  Saves transactions a bank sent. A transaction the bank sends may already be here:
  under the same id, as the pending version of the same purchase, or entered by
  hand or from a file. Then that one is updated instead of adding another.
  """

  alias Sure.{AccountHistory, AutomaticFieldChanges, PlaidCategories, Repo, TransactionEditing}

  @days_until_posted 8
  @days_around_scheduled 7
  @internal_movements ["Transfer", "Sweep In", "Sweep Out", "Exchange"]

  def store(_account, %{changed: [], removed: []}), do: :ok

  def store(account, %{changed: changed, removed: removed}) do
    categories = Repo.rows!("select id::text, name from categories order by name")

    for transaction <- changed do
      store_one(account, %{
        external_id: transaction["transaction_id"],
        name: name(transaction),
        date: Date.from_iso8601!(transaction["date"]),
        amount: decimal(transaction["amount"]),
        pending: transaction["pending"] == true,
        pending_id: transaction["pending_transaction_id"],
        category_id:
          PlaidCategories.matching_category_id(
            transaction["personal_finance_category"]["detailed"],
            categories
          ),
        merchant_name: present(transaction["merchant_name"]),
        label: nil
      })
    end

    delete_removed(account.id, Enum.map(removed, & &1["transaction_id"]))
  end

  @doc "`incoming` has the fields built in `store/2`."
  def store_one(account, incoming) do
    incoming = %{incoming | label: incoming.label || activity_label(account, incoming.name)}

    case find_existing(account.id, incoming) do
      {:same_id, existing} ->
        if protected?(existing),
          do: refresh_protected(account, existing, incoming),
          else: update(account, existing, incoming)

      {:entered_by_hand, existing} ->
        if protected?(existing),
          do: set_external_id(existing, incoming.external_id),
          else: update(account, existing, incoming)

      {:pending, existing} ->
        update(account, %{existing | replaced_pending: true}, incoming)

      nil ->
        insert(account, incoming)
    end
  end

  @doc "What kind of investment activity a description names, or nil."
  def activity_label(%{type: "Investment"}, name) do
    name = name |> String.downcase() |> String.trim()

    cond do
      name =~ ~r/^dividend\b|\b(dividend payment|qualified dividend|ordinary dividend)\b/ ->
        "Dividend"

      name =~ ~r/^interest\b|\binterest (income|payment)\b/ ->
        "Interest"

      name =~ ~r/^fee\b|\b(management|advisory|transaction) fee\b/ ->
        "Fee"

      name =~
          ~r/\bemployer (match|contribution)\b|\b401[k\(]|\bira contribution\b|\broth contribution\b/ ->
        "Contribution"

      true ->
        nil
    end
  end

  def activity_label(_account, _name), do: nil

  def decimal(nil), do: nil
  def decimal(%Decimal{} = number), do: number
  def decimal(number) when is_integer(number), do: Decimal.new(number)

  defp find_existing(account_id, incoming) do
    first("t.external_id = $2", account_id, [incoming.external_id])
    |> tagged(:same_id) ||
      first(
        """
        t.external_id is null and t.amount = $2 and t.created_at < t.date
        and t.date between $3::date - #{@days_around_scheduled} and $3::date + #{@days_around_scheduled}
        order by abs(t.date - $3::date), t.created_at
        """,
        account_id,
        [incoming.amount, incoming.date]
      )
      |> tagged(:entered_by_hand) ||
      first(
        """
        t.external_id is null and t.split_from_id is null
        and t.amount = $2 and t.date = $3
        order by t.created_at
        """,
        account_id,
        [incoming.amount, incoming.date]
      )
      |> tagged(:entered_by_hand) ||
      if(not incoming.pending, do: account_id |> find_pending(incoming) |> tagged(:pending))
  end

  defp tagged(nil, _tag), do: nil
  defp tagged(existing, tag), do: {tag, existing}

  # The bank usually names the pending version. When it doesn't, there must be
  # exactly one of the same amount.
  defp find_pending(account_id, incoming) do
    named =
      incoming.pending_id &&
        first("t.external_id = $2", account_id, [incoming.pending_id])

    named ||
      case matching(
             """
             t.external_id is not null and not t.excluded and t.amount = $2
             and t.date between $3::date - #{@days_until_posted} and $3::date
             and t.pending
             limit 2
             """,
             account_id,
             [incoming.amount, incoming.date]
           ) do
        [only] -> only
        _ -> nil
      end
  end

  defp first(condition, account_id, params),
    do: condition |> matching(account_id, params) |> List.first()

  defp matching(condition, account_id, params) do
    Repo.rows!(
      """
      select t.id::text, t.external_id, t.date, t.replaced_pending,
             t.excluded, t.edited_fields, t.import_id is not null as imported
      from transactions t
      where t.account_id = $1::text::uuid and #{condition}
      """,
      [account_id | params]
    )
  end

  defp protected?(existing),
    do: existing.excluded or existing.edited_fields != [] or existing.imported

  # Whether a transaction has posted is the bank's fact, so it changes even when a
  # person edited the transaction.
  defp refresh_protected(account, %{excluded: false, imported: false} = existing, incoming) do
    Repo.query!(
      "update transactions set pending = $2, updated_at = now() where id = $1::text::uuid and pending <> $2",
      [existing.id, incoming.pending]
    )

    AccountHistory.changed_on(account.id, existing.date)
  end

  defp refresh_protected(_account, _existing, _incoming), do: :ok

  defp set_external_id(existing, external_id) do
    Repo.query!(
      "update transactions set external_id = $2, updated_at = now() where id = $1::text::uuid",
      [existing.id, external_id]
    )
  end

  defp insert(account, incoming) do
    [%{id: id}] =
      Repo.rows!(
        """
        insert into transactions (
          account_id, external_id, name, date, amount, pending, created_at, updated_at
        )
        values ($1::text::uuid, $2, $3, $4, $5, $6, now(), now())
        returning id::text
        """,
        [
          account.id,
          incoming.external_id,
          incoming.name,
          incoming.date,
          incoming.amount,
          incoming.pending
        ]
      )

    AccountHistory.changed_on(account.id, incoming.date)
    set_details(account, id, incoming)
  end

  # A posted transaction keeps the date of its pending version.
  defp update(account, existing, incoming) do
    Repo.query!(
      """
      update transactions
      set external_id = $2,
          date = case when $6 or 'date' = any(edited_fields) then date else $3 end,
          amount = case when 'amount' = any(edited_fields) then amount else $4 end,
          pending = $5,
          replaced_pending = $6,
          rules_checked_at = null,
          updated_at = now()
      where id = $1::text::uuid
      """,
      [
        existing.id,
        incoming.external_id,
        incoming.date,
        incoming.amount,
        incoming.pending,
        existing.replaced_pending
      ]
    )

    AccountHistory.changed_on(account.id, Enum.min([existing.date, incoming.date], Date))

    AutomaticFieldChanges.set_field("name", "text", "plaid", [
      {existing.id, incoming.name}
    ])

    set_details(account, existing.id, incoming)
  end

  defp set_details(account, transaction_id, incoming) do
    for {field, sql_type, value} when value != nil <- [
          {"category_id", "uuid", incoming.category_id},
          {"merchant_name", "text", incoming.merchant_name}
        ] do
      AutomaticFieldChanges.set_field(field, sql_type, "plaid", [{transaction_id, value}])
    end

    set_label_and_kind(transaction_id, incoming.label, kind(account, incoming.label))
  end

  defp kind(_account, label) when label in @internal_movements, do: "funds_movement"
  defp kind(%{type: "Investment"}, "Contribution"), do: "investment_contribution"
  defp kind(_account, _label), do: nil

  defp set_label_and_kind(_transaction_id, nil, nil), do: :ok

  defp set_label_and_kind(transaction_id, label, kind) do
    Repo.query!(
      """
      update transactions t
      set investment_activity_label = coalesce(t.investment_activity_label, $2),
          kind = case when linked.is_transfer then t.kind else coalesce($3, t.kind) end,
          category_id = case
            when $3 = 'investment_contribution' and not linked.is_transfer
              then coalesce(t.category_id, (select id from categories where name = 'Investment Contributions'))
            else t.category_id
          end,
          updated_at = now()
      from (
        select exists (
          select 1 from transfers tr
          where $1::text::uuid in (tr.inflow_transaction_id, tr.outflow_transaction_id)
        ) as is_transfer
      ) linked
      where t.id = $1::text::uuid
      """,
      [transaction_id, label, kind]
    )
  end

  defp delete_removed(_account_id, []), do: :ok

  defp delete_removed(account_id, external_ids) do
    removed =
      Repo.rows!(
        """
        select id::text, date from transactions
        where account_id = $1::text::uuid and external_id = any($2::text[])
        """,
        [account_id, external_ids]
      )

    TransactionEditing.delete_with_split_parts(Enum.map(removed, & &1.id))
    Enum.each(removed, &AccountHistory.changed_on(account_id, &1.date))
  end

  defp name(transaction) do
    case {present(transaction["merchant_name"]), present(transaction["original_description"])} do
      {nil, nil} -> transaction["name"]
      {merchant, nil} -> merchant
      {nil, original} -> original
      {same, same} -> same
      {merchant, original} -> "#{merchant} - #{original}"
    end
  end

  defp present(nil), do: nil
  defp present(text), do: if(String.trim(text) != "", do: text)
end
