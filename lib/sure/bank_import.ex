defmodule Sure.BankImport do
  @moduledoc """
  Saves what `Sure.Plaid.fetch/3` returned for one bank. Everything is saved in one
  database transaction together with the bank's sync position, so a failure
  leaves nothing half done and the next sync gets the same changes again.
  """

  alias Sure.{AccountHistory, BankInvestments, BankTransactions, Repo}

  @account_types %{
    "depository" => "Depository",
    "credit" => "CreditCard",
    "investment" => "Investment"
  }
  @subtypes %{
    "money market" => "money_market",
    "credit card" => "credit_card",
    "roth" => "roth_ira",
    "roth 401k" => "roth_401k",
    "529" => "529_plan",
    "mutual fund" => "mutual_fund",
    "sep ira" => "sep_ira",
    "simple ira" => "simple_ira"
  }

  def store(bank_id, previous_cursor, fetched, today) do
    Repo.transact(
      fn ->
        [%{next_cursor: cursor}] =
          Repo.rows!("select next_cursor from plaid_items where id = $1::text::uuid for update", [
            bank_id
          ])

        if cursor == previous_cursor do
          store_accounts(bank_id, fetched, today)
          store_sync_position(bank_id, fetched)
          {:ok, nil}
        else
          {:error, "Another sync saved this bank first"}
        end
      end,
      timeout: :timer.minutes(2)
    )
  end

  defp store_accounts(bank_id, fetched, today) do
    known = linked_accounts(bank_id)
    bank_accounts = Enum.filter(fetched.accounts, &supported?(&1, known))
    sent_ids = MapSet.new(bank_accounts, & &1["account_id"])
    no_longer_sent = Enum.reject(known, &(&1.plaid_id in sent_ids))

    for bank_account <- bank_accounts do
      account = store_account(bank_id, bank_account, known, no_longer_sent)
      plaid_id = bank_account["account_id"]

      BankTransactions.store(account, changes_of(fetched.transactions, plaid_id))

      # Without new holdings, a new balance can't be divided into cash and holdings.
      unless account.type == "Investment" and fetched.investments == :unchanged do
        investments = investments_of(fetched.investments, plaid_id)

        %{cash: cash, date: date} =
          BankInvestments.store(account, bank_account, investments, today)

        store_current_balance(account, balance(bank_account), cash, date)
      end
    end
  end

  defp supported?(bank_account, known) do
    balances = bank_account["balances"]

    Map.has_key?(@account_types, bank_account["type"]) and
      balances["iso_currency_code"] in [nil, "USD"] and
      (balance(bank_account) != nil or
         Enum.any?(known, &(&1.plaid_id == bank_account["account_id"])))
  end

  defp balance(bank_account) do
    bank_account["balances"]["current"] || bank_account["balances"]["available"]
  end

  defp linked_accounts(bank_id) do
    Repo.rows!(
      "select id::text, plaid_id, mask, type, subtype from accounts where plaid_item_id = $1::text::uuid",
      [bank_id]
    )
  end

  # Banks sometimes give an account a new id. It's the same account when exactly
  # one account that is no longer sent has the same last digits and type.
  defp store_account(bank_id, bank_account, known, no_longer_sent) do
    type = Map.fetch!(@account_types, bank_account["type"])
    subtype = Map.get(@subtypes, bank_account["subtype"], bank_account["subtype"] || "other")
    same_id = Enum.find(known, &(&1.plaid_id == bank_account["account_id"]))

    same_digits =
      Enum.filter(no_longer_sent, fn account ->
        account.mask != nil and
          {account.mask, account.type, account.subtype} == {bank_account["mask"], type, subtype}
      end)

    existing_id =
      case {same_id, same_digits} do
        {%{id: id}, _} -> id
        {nil, [%{id: id}]} -> id
        _ -> nil
      end

    [account] =
      Repo.rows!(
        """
        insert into accounts (
          id, plaid_item_id, plaid_id, mask, name, type, subtype, created_at, updated_at
        )
        values (
          coalesce($1::text::uuid, gen_random_uuid()), $2::text::uuid, $3, $4, $5, $6, $7, now(), now()
        )
        on conflict (id) do update
        set plaid_id = excluded.plaid_id, mask = excluded.mask, updated_at = now()
        returning id::text, type
        """,
        [
          existing_id,
          bank_id,
          bank_account["account_id"],
          bank_account["mask"],
          bank_account["name"],
          type,
          subtype
        ]
      )

    account
  end

  defp changes_of(nil, _plaid_id), do: %{changed: [], removed: []}

  defp changes_of(transactions, plaid_id) do
    of_account = fn list -> Enum.filter(list, &(&1["account_id"] == plaid_id)) end

    %{
      changed: of_account.(transactions.modified ++ transactions.added),
      removed: of_account.(transactions.removed)
    }
  end

  defp investments_of(none, _plaid_id) when none in [nil, :unchanged], do: nil

  defp investments_of(investments, plaid_id) do
    %{
      investments
      | holdings: Enum.filter(investments.holdings, &(&1["account_id"] == plaid_id)),
        transactions: Enum.filter(investments.transactions, &(&1["account_id"] == plaid_id))
    }
  end

  # The bank's latest balance is one valuation that moves forward. When a newer
  # balance arrives, the previous one stays behind as a known past balance.
  defp store_current_balance(_account, nil, _cash, _date), do: :ok

  defp store_current_balance(account, balance, cash, date) do
    latest =
      """
      select date from valuations
      where account_id = $1::text::uuid and kind = 'current_anchor'
      order by date desc
      limit 1
      """
      |> Repo.rows!([account.id])
      |> List.first()

    if latest != nil and Date.after?(latest.date, date) do
      set_balance(account, "reconciliation", balance, date)
    else
      Repo.query!(
        """
        update valuations set kind = 'reconciliation', updated_at = now()
        where account_id = $1::text::uuid and kind = 'current_anchor' and date < $2
        """,
        [account.id, date]
      )

      set_balance(account, "current_anchor", balance, date)
      update_account_balance(account, balance, cash)
    end
  end

  defp set_balance(account, kind, balance, date) do
    %{num_rows: changed} =
      Repo.query!(
        """
        insert into valuations (account_id, date, kind, balance, created_at, updated_at)
        values ($1::text::uuid, $2, $3, $4, now(), now())
        on conflict (account_id, date) do update
        set balance = excluded.balance,
            kind = case when excluded.kind = 'current_anchor' then excluded.kind else valuations.kind end,
            updated_at = now()
        where valuations.balance <> excluded.balance
           or (excluded.kind = 'current_anchor' and valuations.kind <> 'current_anchor')
        """,
        [account.id, date, kind, balance]
      )

    if changed > 0, do: AccountHistory.changed_on(account.id, date)
  end

  defp update_account_balance(account, balance, cash) do
    Repo.query!(
      """
      update accounts set balance = $2, cash_balance = $3, updated_at = now()
      where id = $1::text::uuid
        and (balance, cash_balance) is distinct from ($2, $3)
      """,
      [account.id, balance, cash || balance]
    )
  end

  defp store_sync_position(bank_id, fetched) do
    Repo.query!(
      """
      update plaid_items
      set next_cursor = coalesce($2, next_cursor), status = 'good',
          investments_updated_at = $3, updated_at = now()
      where id = $1::text::uuid
      """,
      [
        bank_id,
        fetched.transactions && fetched.transactions.cursor,
        fetched.investments_updated_at
      ]
    )
  end
end
