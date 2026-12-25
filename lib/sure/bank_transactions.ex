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
    categories =
      if account.uses_bank_categories,
        do: Repo.rows!("select id::text, name from categories order by name"),
        else: []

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
        merchant_id: merchant_id(transaction),
        details: details(transaction),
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
        claimed_ids = existing.extra["auto_claimed_pending_ids"] || []
        claimed_ids = Enum.uniq(claimed_ids ++ [existing.external_id])
        extra = Map.put(existing.extra, "auto_claimed_pending_ids", claimed_ids)
        update(account, %{existing | extra: extra}, incoming)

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
    first("e.source = 'plaid' and e.external_id = $2", account_id, [incoming.external_id])
    |> tagged(:same_id) ||
      first(
        """
        e.external_id is null and e.amount = $2::numeric(19,4) and e.created_at < e.date
        and e.date between $3::date - #{@days_around_scheduled} and $3::date + #{@days_around_scheduled}
        order by abs(e.date - $3::date), e.created_at
        """,
        account_id,
        [incoming.amount, incoming.date]
      )
      |> tagged(:entered_by_hand) ||
      first(
        """
        e.external_id is null and e.parent_entry_id is null
        and e.amount = $2::numeric(19,4) and e.date = $3
        order by e.created_at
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
        first("e.source = 'plaid' and e.external_id = $2", account_id, [incoming.pending_id])

    named ||
      case matching(
             """
             e.source = 'plaid' and not e.excluded and e.amount = $2::numeric(19,4)
             and e.date between $3::date - #{@days_until_posted} and $3::date
             and coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true'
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
      select e.id::text as entry_id, t.id::text as transaction_id, e.external_id, e.date, t.extra,
             e.excluded, e.user_modified, e.import_locked
      from entries e
      join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
      where e.account_id = $1::text::uuid and #{condition}
      """,
      [account_id | params]
    )
  end

  defp protected?(existing),
    do: existing.excluded or existing.user_modified or existing.import_locked

  # Whether a transaction has posted is the bank's fact, so it changes even when a
  # person edited the transaction.
  defp refresh_protected(account, %{excluded: false, import_locked: false} = existing, incoming) do
    set_extra(existing, extra(existing, incoming))
    AccountHistory.changed_on(account.id, existing.date)
  end

  defp refresh_protected(_account, _existing, _incoming), do: :ok

  defp set_external_id(existing, external_id) do
    Repo.query!(
      "update entries set external_id = $2, source = 'plaid', updated_at = now() where id = $1::text::uuid",
      [existing.entry_id, external_id]
    )
  end

  defp insert(account, incoming) do
    [%{transaction_id: transaction_id}] =
      Repo.rows!(
        """
        with new_transaction as (
          insert into transactions (extra, created_at, updated_at) values ($1, now(), now())
          returning id
        )
        insert into entries (
          account_id, entryable_type, entryable_id, source, external_id, name, date, amount,
          currency, created_at, updated_at
        )
        select $2::text::uuid, 'Transaction', id, 'plaid', $3, $4, $5, $6, 'USD', now(), now()
        from new_transaction
        returning entryable_id::text as transaction_id
        """,
        [
          extra(%{extra: %{}}, incoming),
          account.id,
          incoming.external_id,
          incoming.name,
          incoming.date,
          incoming.amount
        ]
      )

    AccountHistory.changed_on(account.id, incoming.date)
    set_details(account, transaction_id, incoming)
  end

  # A posted transaction keeps the date of its pending version.
  defp update(account, existing, incoming) do
    set_extra(existing, extra(existing, incoming))

    Repo.query!(
      """
      update entries
      set external_id = $2, source = 'plaid',
          date = case when $5 or coalesce(locked_attributes, '{}') ? 'date' then date else $3 end,
          amount = case when coalesce(locked_attributes, '{}') ? 'amount' then amount else $4 end,
          updated_at = now()
      where id = $1::text::uuid
      """,
      [
        existing.entry_id,
        incoming.external_id,
        incoming.date,
        incoming.amount,
        Map.has_key?(existing.extra, "auto_claimed_pending_ids")
      ]
    )

    Repo.query!("update transactions set rules_checked_at = null where id = $1::text::uuid", [
      existing.transaction_id
    ])

    AccountHistory.changed_on(account.id, Enum.min([existing.date, incoming.date], Date))

    AutomaticFieldChanges.set_field("entries", "name", "text", "plaid", [
      {existing.transaction_id, incoming.name}
    ])

    set_details(account, existing.transaction_id, incoming)
  end

  defp set_details(account, transaction_id, incoming) do
    for {field, value} when value != nil <- [
          {"category_id", incoming.category_id},
          {"merchant_id", incoming.merchant_id}
        ] do
      AutomaticFieldChanges.set_field("transactions", field, "uuid", "plaid", [
        {transaction_id, value}
      ])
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
      set investment_activity_label = coalesce(nullif(t.investment_activity_label, ''), $2),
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

  defp extra(existing, %{details: nil}), do: existing.extra
  defp extra(existing, incoming), do: Map.put(existing.extra, "plaid", incoming.details)

  defp set_extra(existing, extra) do
    Repo.query!(
      "update transactions set extra = $2, updated_at = now() where id = $1::text::uuid and extra <> $2",
      [existing.transaction_id, extra]
    )
  end

  defp delete_removed(_account_id, []), do: :ok

  defp delete_removed(account_id, external_ids) do
    entries =
      Repo.rows!(
        """
        select id::text, date from entries
        where account_id = $1::text::uuid and source = 'plaid' and external_id = any($2::text[])
        """,
        [account_id, external_ids]
      )

    TransactionEditing.delete_with_transactions(Enum.map(entries, & &1.id))
    Enum.each(entries, &AccountHistory.changed_on(account_id, &1.date))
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

  defp details(transaction) do
    without_empty_values(%{
      "pending" => transaction["pending"],
      "pending_transaction_id" => transaction["pending_transaction_id"],
      "original_description" => transaction["original_description"],
      "payment_channel" => transaction["payment_channel"],
      "transaction_code" => transaction["transaction_code"],
      "payment_meta" => transaction["payment_meta"],
      "counterparties" => transaction["counterparties"]
    }) || %{}
  end

  defp without_empty_values(map) when is_map(map) do
    kept =
      map
      |> Enum.map(fn {key, value} -> {key, without_empty_values(value)} end)
      |> Enum.reject(fn {_key, value} -> value == nil end)

    if kept != [], do: Map.new(kept)
  end

  defp without_empty_values([]), do: nil
  defp without_empty_values(list) when is_list(list), do: Enum.map(list, &without_empty_values/1)
  defp without_empty_values(text) when is_binary(text), do: present(text)
  defp without_empty_values(value), do: value

  defp present(nil), do: nil
  defp present(text), do: if(String.trim(text) != "", do: text)

  defp merchant_id(%{"merchant_entity_id" => plaid_id, "merchant_name" => name} = transaction)
       when plaid_id not in [nil, ""] and name not in [nil, ""] do
    existing =
      Repo.rows!(
        """
        select id::text from merchants
        where type = 'ProviderMerchant' and source = 'plaid'
          and (provider_merchant_id = $1 or name = $2)
        order by provider_merchant_id = $1 desc nulls last
        limit 1
        """,
        [plaid_id, name]
      )

    case existing do
      [%{id: id}] ->
        id

      [] ->
        [%{id: id}] =
          Repo.rows!(
            """
            insert into merchants (
              type, source, provider_merchant_id, name, website_url, logo_url, created_at, updated_at
            )
            values ('ProviderMerchant', 'plaid', $1, $2, $3, $4, now(), now())
            returning id::text
            """,
            [plaid_id, name, transaction["website"], transaction["logo_url"]]
          )

        id
    end
  end

  defp merchant_id(_transaction), do: nil
end
