defmodule Sure.BankImport do
  @moduledoc """
  Saves what `Sure.Plaid.fetch/3` returned for one bank. Everything is saved in one
  database transaction together with the bank's sync position, so a failure
  leaves nothing half done and the next sync gets the same changes again.
  """

  alias Sure.{AccountHistory, BankInvestments, BankTransactions, Repo}

  @account_tables %{
    "Depository" => "depositories",
    "CreditCard" => "credit_cards",
    "Investment" => "investments"
  }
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
    known = known_bank_accounts(bank_id)
    bank_accounts = Enum.filter(fetched.accounts, &supported?(&1, known))
    sent_ids = MapSet.new(bank_accounts, & &1["account_id"])
    no_longer_sent = Enum.reject(known, &(&1.plaid_id in sent_ids))

    for bank_account <- bank_accounts do
      plaid_account_id = store_bank_account(bank_id, bank_account, known, no_longer_sent)
      account = linked_account(plaid_account_id) || create_account(plaid_account_id, bank_account)
      plaid_id = bank_account["account_id"]

      BankTransactions.store(account, changes_of(fetched.transactions, plaid_id))

      # Without new holdings, a new balance can't be divided into cash and holdings.
      unless account.type == "Investment" and fetched.investments == :unchanged do
        investments = investments_of(fetched.investments, plaid_id)

        %{cash: cash, date: date} =
          BankInvestments.store(account, bank_account, investments, today)

        store_current_balance(account, balance(bank_account), cash, date)
      end

      store_credit_card(
        account,
        Enum.find(fetched.credit_cards || [], &(&1["account_id"] == plaid_id))
      )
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

  defp known_bank_accounts(bank_id) do
    Repo.rows!(
      """
      select id::text, plaid_id, mask, plaid_type, plaid_subtype
      from plaid_accounts where plaid_item_id = $1::text::uuid
      """,
      [bank_id]
    )
  end

  # Banks sometimes give an account a new id. It's the same account when exactly
  # one account that is no longer sent has the same last digits and type.
  defp store_bank_account(bank_id, bank_account, known, no_longer_sent) do
    same_id = Enum.find(known, &(&1.plaid_id == bank_account["account_id"]))

    same_digits =
      Enum.filter(no_longer_sent, fn account ->
        account.mask != nil and
          {account.mask, account.plaid_type, account.plaid_subtype} ==
            {bank_account["mask"], bank_account["type"], bank_account["subtype"]}
      end)

    existing_id =
      case {same_id, same_digits} do
        {%{id: id}, _} -> id
        {nil, [%{id: id}]} -> id
        _ -> nil
      end

    [%{id: id}] =
      Repo.rows!(
        """
        insert into plaid_accounts (
          id, plaid_item_id, plaid_id, name, mask, plaid_type, plaid_subtype,
          current_balance, available_balance, currency, created_at, updated_at
        )
        values (
          coalesce($1::text::uuid, gen_random_uuid()), $2::text::uuid, $3, $4, $5, $6, $7, $8, $9,
          'USD', now(), now()
        )
        on conflict (id) do update
        set plaid_id = excluded.plaid_id, name = excluded.name, mask = excluded.mask,
            plaid_type = excluded.plaid_type, plaid_subtype = excluded.plaid_subtype,
            current_balance = excluded.current_balance,
            available_balance = excluded.available_balance, updated_at = now()
        returning id::text
        """,
        [
          existing_id,
          bank_id,
          bank_account["account_id"],
          bank_account["name"],
          bank_account["mask"],
          bank_account["type"],
          bank_account["subtype"],
          bank_account["balances"]["current"],
          bank_account["balances"]["available"]
        ]
      )

    id
  end

  defp linked_account(plaid_account_id) do
    """
    select a.id::text, a.accountable_type as type, a.accountable_id::text, ap.id::text as link_id,
           a.enable_category_matcher as uses_bank_categories
    from account_providers ap
    join accounts a on a.id = ap.account_id
    where ap.provider_type = 'PlaidAccount' and ap.provider_id = $1::text::uuid
    """
    |> Repo.rows!([plaid_account_id])
    |> List.first()
  end

  defp create_account(plaid_account_id, bank_account) do
    type = Map.fetch!(@account_types, bank_account["type"])
    subtype = Map.get(@subtypes, bank_account["subtype"], bank_account["subtype"] || "other")

    Repo.query!(
      """
      with details as (
        insert into #{Map.fetch!(@account_tables, type)} (subtype, created_at, updated_at)
        values ($1, now(), now())
        returning id
      ),
      account as (
        insert into accounts (
          family_id, owner_id, name, accountable_type, accountable_id, balance, currency,
          account_providers_count, created_at, updated_at
        )
        select pi.family_id, pi.owner_id, pa.name, $2, details.id, 0, 'USD', 1, now(), now()
        from details, plaid_accounts pa
        join plaid_items pi on pi.id = pa.plaid_item_id
        where pa.id = $3::text::uuid
        returning id
      )
      insert into account_providers (account_id, provider_type, provider_id, created_at, updated_at)
      select id, 'PlaidAccount', $3::text::uuid, now(), now() from account
      """,
      [subtype, type, plaid_account_id]
    )

    linked_account(plaid_account_id)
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

  # The bank's latest balance is one entry that moves forward. When a newer
  # balance arrives, the previous one stays behind as a known past balance.
  defp store_current_balance(_account, nil, _cash, _date), do: :ok

  defp store_current_balance(account, balance, cash, date) do
    latest =
      """
      select e.id::text, e.date, v.id::text as valuation_id
      from entries e
      join valuations v on v.id = e.entryable_id and e.entryable_type = 'Valuation'
      where e.account_id = $1::text::uuid and v.kind = 'current_anchor'
      order by e.date desc, e.created_at desc
      limit 1
      """
      |> Repo.rows!([account.id])
      |> List.first()

    cond do
      latest == nil ->
        insert_balance(account, "current_anchor", balance, date)
        update_account_balance(account, balance, cash)

      Date.after?(latest.date, date) ->
        replace_past_balance(account, balance, date)

      Date.before?(latest.date, date) ->
        Repo.query!(
          """
          with valuation as (
            update valuations set kind = 'reconciliation', updated_at = now()
            where id = $1::text::uuid
          )
          update entries set name = $2, updated_at = now() where id = $3::text::uuid
          """,
          [latest.valuation_id, balance_name(account.type, "reconciliation"), latest.id]
        )

        insert_balance(account, "current_anchor", balance, date)
        update_account_balance(account, balance, cash)

      true ->
        set_balance(account, latest.id, balance, date)
        update_account_balance(account, balance, cash)
    end
  end

  defp replace_past_balance(account, balance, date) do
    existing =
      Repo.rows!(
        """
        select id::text from entries
        where account_id = $1::text::uuid and entryable_type = 'Valuation' and date = $2
        """,
        [account.id, date]
      )

    case existing do
      [%{id: id} | _] -> set_balance(account, id, balance, date)
      [] -> insert_balance(account, "reconciliation", balance, date)
    end
  end

  defp set_balance(account, entry_id, balance, date) do
    %{num_rows: changed} =
      Repo.query!(
        """
        update entries set amount = $2, updated_at = now()
        where id = $1::text::uuid and amount <> $2::numeric(19,4)
        """,
        [entry_id, balance]
      )

    if changed > 0, do: AccountHistory.changed_on(account.id, date)
  end

  defp insert_balance(account, kind, balance, date) do
    Repo.query!(
      """
      with valuation as (
        insert into valuations (kind, created_at, updated_at) values ($1, now(), now()) returning id
      )
      insert into entries (
        account_id, entryable_type, entryable_id, name, date, amount, currency, created_at, updated_at
      )
      select $2::text::uuid, 'Valuation', id, $3, $4, $5, 'USD', now(), now() from valuation
      """,
      [kind, account.id, balance_name(account.type, kind), date, balance]
    )

    AccountHistory.changed_on(account.id, date)
  end

  defp balance_name("Investment", "current_anchor"), do: "Current account value"
  defp balance_name(_type, "current_anchor"), do: "Current balance"
  defp balance_name("Investment", "reconciliation"), do: "Manual value update"
  defp balance_name(_type, "reconciliation"), do: "Manual balance update"

  defp update_account_balance(account, balance, cash) do
    Repo.query!(
      """
      update accounts set balance = $2, cash_balance = $3, updated_at = now()
      where id = $1::text::uuid
        and (balance, cash_balance) is distinct from ($2::numeric(19,4), $3::numeric(19,4))
      """,
      [account.id, balance, cash || balance]
    )
  end

  defp store_credit_card(_account, nil), do: :ok

  defp store_credit_card(account, card) do
    rates = card["aprs"] || []
    purchase_rate = Enum.find(rates, List.first(rates), &(&1["apr_type"] == "purchase_apr"))

    Repo.query!(
      """
      update credit_cards
      set minimum_payment = coalesce($2, minimum_payment),
          apr = case when intro_apr_expires_on is null then coalesce($3, apr) else apr end,
          statement_close_day = coalesce(statement_close_day, $4),
          due_day = coalesce(due_day, $5),
          updated_at = now()
      where id = $1::text::uuid
      """,
      [
        account.accountable_id,
        card["minimum_payment_amount"],
        purchase_rate["apr_percentage"],
        day_of_month(card["last_statement_issue_date"]),
        day_of_month(card["next_payment_due_date"])
      ]
    )

    if card["minimum_payment_amount"] do
      Repo.query!(
        """
        insert into data_enrichments (
          enrichable_type, enrichable_id, attribute_name, source, value, metadata, created_at, updated_at
        )
        values ('CreditCard', $1::text::uuid, 'minimum_payment', 'plaid', to_jsonb($2::numeric),
                jsonb_build_object('last_statement_issue_date', $3::text), now(), now())
        on conflict (enrichable_id, enrichable_type, source, attribute_name) do update
        set value = excluded.value, metadata = excluded.metadata, updated_at = now()
        """,
        [
          account.accountable_id,
          card["minimum_payment_amount"],
          card["last_statement_issue_date"]
        ]
      )
    end
  end

  defp day_of_month(nil), do: nil
  defp day_of_month(date), do: Date.from_iso8601!(date).day

  defp store_sync_position(bank_id, fetched) do
    Repo.query!(
      """
      update plaid_items
      set next_cursor = coalesce($2, next_cursor), status = 'good',
          available_products = $3, billed_products = $4,
          investments_updated_at = $5, updated_at = now()
      where id = $1::text::uuid
      """,
      [
        bank_id,
        fetched.transactions && fetched.transactions.cursor,
        fetched.available_products,
        fetched.billed_products,
        fetched.investments_updated_at
      ]
    )
  end
end
