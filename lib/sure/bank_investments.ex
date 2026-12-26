defmodule Sure.BankInvestments do
  @moduledoc "Saves the trades, cash movements and holdings a bank sent for one account."

  alias Sure.{AccountHistory, BankTransactions, Repo}

  import Sure.BankTransactions, only: [decimal: 1]

  @cash_types ~w(cash fee transfer contribution withdrawal)
  @brokerage_cash "CUR:USD"
  @zero Decimal.new(0)

  @doc "Returns the account's cash and the date its balance is from."
  def store(_account, _bank_account, nil, today), do: %{cash: nil, date: today}

  def store(account, bank_account, investments, today) do
    securities = resolve_securities(investments)
    store_transactions(account, investments.transactions, securities)

    date = report_date(investments.holdings, today)

    holdings =
      Enum.reject(
        investments.holdings,
        &(ticker(investments, &1["security_id"]) == @brokerage_cash)
      )

    store_holdings(account, holdings, securities, date)

    balances = bank_account["balances"]
    total = decimal(balances["current"] || balances["available"])
    %{cash: total && Decimal.sub(total, sum(Enum.map(holdings, &value/1))), date: date}
  end

  # The newest date the bank has a price for. Banks send it a day or more late.
  defp report_date(holdings, today) do
    dates =
      for %{"institution_price_as_of" => text} when is_binary(text) <- holdings,
          date = Date.from_iso8601!(text),
          not Date.after?(date, today),
          do: date

    Enum.max(dates, Date, fn -> today end)
  end

  defp resolve_securities(investments) do
    ids = Enum.map(investments.holdings ++ investments.transactions, & &1["security_id"])

    for id <- Enum.uniq(ids),
        security = security(investments, id),
        security["ticker_symbol"] != @brokerage_cash,
        into: %{},
        do: {id, find_or_create_security(security)}
  end

  defp ticker(investments, id), do: security(investments, id)["ticker_symbol"]

  defp security(investments, id) do
    case investments.securities[id] do
      %{"ticker_symbol" => ticker} = security when ticker not in [nil, ""] ->
        security

      _ ->
        Enum.find_value(investments.securities, fn {_, security} ->
          if id != nil and security["proxy_security_id"] == id and
               security["ticker_symbol"] not in [nil, ""],
             do: security
        end)
    end
  end

  # Banks don't always name the same exchange for a security, so the ticker decides.
  defp find_or_create_security(security) do
    ticker = security["ticker_symbol"] |> String.trim() |> String.upcase()
    exchange = security["market_identifier_code"]

    existing =
      Repo.rows!(
        """
        select id::text from securities
        where upper(ticker) = $1
        order by upper(exchange_operating_mic) = upper($2::text) desc nulls last, created_at
        limit 1
        """,
        [ticker, exchange]
      )

    case existing do
      [%{id: id}] ->
        id

      [] ->
        [%{id: id}] =
          Repo.rows!(
            """
            insert into securities (ticker, exchange_operating_mic, name, created_at, updated_at)
            values ($1, $2, $3, now(), now())
            returning id::text
            """,
            [ticker, exchange, security["name"]]
          )

        id
    end
  end

  defp store_transactions(account, transactions, securities) do
    incoming =
      for transaction <- transactions,
          converted = convert(transaction, securities),
          do: converted

    saved = saved_transactions_and_trades(account.id)
    saved_by_id = Map.new(saved, &{&1.external_id, &1})
    sent_ids = MapSet.new(incoming, & &1.external_id)

    # Banks sometimes send a transaction again under a new id.
    no_longer_sent =
      saved |> Enum.reject(&(&1.external_id in sent_ids)) |> Enum.group_by(&identity/1)

    Enum.reduce(incoming, no_longer_sent, fn transaction, no_longer_sent ->
      candidates = Map.get(no_longer_sent, identity(transaction), [])

      same =
        Enum.find(candidates, &(&1.name == transaction.name)) ||
          Enum.find(candidates, & &1.renamed)

      case {saved_by_id[transaction.external_id], same} do
        {nil, %{}} ->
          set_external_id(same, transaction.external_id)
          store_transaction(account, transaction, same)
          Map.put(no_longer_sent, identity(transaction), List.delete(candidates, same))

        {existing, _} ->
          store_transaction(account, transaction, existing)
          no_longer_sent
      end
    end)
  end

  defp identity(transaction) do
    {transaction.type, transaction.date,
     transaction.amount |> Decimal.abs() |> Decimal.round(2) |> Decimal.to_string()}
  end

  defp saved_transactions_and_trades(account_id) do
    transactions =
      Repo.rows!(
        """
        select id::text, 'Transaction' as type, external_id, date, name, amount,
               'name' = any(edited_fields) or name_set_by is not distinct from 'rule' as renamed
        from transactions
        where account_id = $1::text::uuid and external_id is not null
        order by created_at
        """,
        [account_id]
      )

    trades =
      Repo.rows!(
        """
        select id::text, 'Trade' as type, external_id, date, name, amount, false as renamed,
               security_id::text, qty as quantity, price
        from trades
        where account_id = $1::text::uuid and external_id is not null
        order by created_at
        """,
        [account_id]
      )

    transactions ++ trades
  end

  defp convert(%{"type" => type} = transaction, _securities) when type in @cash_types do
    %{
      type: "Transaction",
      external_id: transaction["investment_transaction_id"],
      name: transaction["name"],
      date: Date.from_iso8601!(transaction["date"]),
      amount: decimal(transaction["amount"]),
      label: label(transaction)
    }
  end

  defp convert(transaction, securities) do
    security_id = securities[transaction["security_id"]]
    quantity = signed_quantity(transaction)

    if security_id && quantity do
      price = transaction |> price() |> Decimal.round(10)

      %{
        type: "Trade",
        external_id: transaction["investment_transaction_id"],
        name: transaction["name"],
        date: Date.from_iso8601!(transaction["date"]),
        amount: quantity |> Decimal.mult(price) |> Decimal.round(4),
        label: label(transaction),
        security_id: security_id,
        quantity: quantity,
        price: price
      }
    end
  end

  # Banks disagree on the sign of the quantity, so the type and amount decide.
  defp signed_quantity(transaction) do
    quantity = decimal(transaction["quantity"])
    amount = decimal(transaction["amount"]) || @zero

    cond do
      quantity == nil -> nil
      transaction["type"] == "sell" or Decimal.negative?(amount) -> negative(quantity)
      transaction["type"] == "buy" or Decimal.positive?(amount) -> Decimal.abs(quantity)
      true -> quantity
    end
  end

  defp negative(quantity), do: quantity |> Decimal.abs() |> Decimal.negate()

  # The reported price is rounded, so it's worked out from the amount when possible.
  defp price(transaction) do
    [amount, quantity, price] =
      Enum.map(["amount", "quantity", "price"], &(decimal(transaction[&1]) || @zero))

    if transaction["amount"] == nil or zero?(quantity) or zero?(price),
      do: price,
      else: Decimal.div(Decimal.abs(amount), Decimal.abs(quantity))
  end

  defp label(%{"type" => "cash", "name" => name} = transaction) do
    subtype = String.downcase(transaction["subtype"] || "")

    cond do
      String.contains?(name || "", "REDEMPTION PAYOUT") -> "Exchange"
      String.contains?(subtype, "dividend") or subtype =~ "capital gain" -> "Dividend"
      subtype == "interest" -> "Interest"
      subtype in ["contribution", "withdrawal"] -> "Other"
      # A deposit that only looks like a contribution would count as spending.
      BankTransactions.activity_label(%{type: "Investment"}, name) == "Contribution" -> "Other"
      true -> nil
    end
  end

  defp label(%{"type" => "buy", "subtype" => "dividend reinvestment"}), do: "Reinvestment"
  defp label(%{"type" => "buy"}), do: "Buy"
  defp label(%{"type" => "sell"}), do: "Sell"
  defp label(%{"type" => "fee"}), do: "Fee"
  defp label(%{"type" => "transfer"}), do: "Transfer"
  defp label(%{"type" => "contribution"}), do: "Contribution"
  defp label(%{"type" => "withdrawal"}), do: "Withdrawal"
  defp label(_transaction), do: "Other"

  defp store_transaction(account, %{type: "Transaction"} = transaction, existing) do
    unless existing && existing.type == "Transaction" &&
             same_date_and_amount?(existing, transaction) do
      BankTransactions.store_one(
        account,
        Map.merge(transaction, %{
          pending: false,
          pending_id: nil,
          category_id: nil,
          merchant_name: nil
        })
      )
    end
  end

  defp store_transaction(account, %{type: "Trade"} = trade, nil) do
    Repo.query!(
      """
      insert into trades (
        account_id, external_id, name, date, security_id, qty, price, investment_activity_label,
        created_at, updated_at
      )
      values ($1::text::uuid, $2, $3, $4, $5::text::uuid, $6, $7, $8, now(), now())
      """,
      [
        account.id,
        trade.external_id,
        trade.name,
        trade.date,
        trade.security_id,
        trade.quantity,
        trade.price,
        trade.label
      ]
    )

    AccountHistory.changed_on(account.id, trade.date)
  end

  defp store_transaction(account, %{type: "Trade"} = trade, existing) do
    unless same_date_and_amount?(existing, trade) and existing.security_id == trade.security_id and
             Decimal.equal?(existing.quantity, trade.quantity) and
             Decimal.equal?(existing.price, trade.price) do
      Repo.query!(
        """
        update trades
        set name = $2, date = $3, security_id = $4::text::uuid, qty = $5, price = $6,
            updated_at = now()
        where id = $1::text::uuid
        """,
        [
          existing.id,
          trade.name,
          trade.date,
          trade.security_id,
          trade.quantity,
          trade.price
        ]
      )

      AccountHistory.changed_on(account.id, Enum.min([existing.date, trade.date], Date))
    end
  end

  # The name can differ because a rule changed it.
  defp same_date_and_amount?(existing, transaction) do
    existing.date == transaction.date and Decimal.equal?(existing.amount, transaction.amount)
  end

  defp set_external_id(existing, external_id) do
    table = if existing.type == "Trade", do: "trades", else: "transactions"

    Repo.query!(
      "update #{table} set external_id = $2, updated_at = now() where id = $1::text::uuid",
      [existing.id, external_id]
    )
  end

  defp value(holding) do
    decimal(holding["institution_value"]) ||
      (decimal(holding["quantity"]) || @zero)
      |> Decimal.mult(decimal(holding["institution_price"]) || @zero)
      |> Decimal.round(4)
  end

  # Everything the bank reported on this date is replaced, so a security that was
  # sold since an earlier sync of the same day disappears.
  defp store_holdings(account, holdings, securities, date) do
    rows =
      holdings
      |> Enum.filter(&(securities[&1["security_id"]] && &1["quantity"]))
      |> Enum.group_by(&securities[&1["security_id"]])
      |> Enum.map(fn {security_id, positions} -> combined(security_id, positions) end)

    %{num_rows: deleted} =
      Repo.query!(
        """
        delete from holdings
        where account_id = $1::text::uuid and reported_by_bank
          and (date > $2 or (date = $2 and security_id <> all($3::text[]::uuid[])))
        """,
        [account.id, date, Enum.map(rows, & &1.security_id)]
      )

    %{num_rows: changed} =
      Repo.query!(
        """
        insert into holdings (
          account_id, security_id, date, reported_by_bank, qty, price, amount, cost_basis,
          cost_basis_source, created_at, updated_at
        )
        select $1::text::uuid, security_id, $2, true, quantity, price, amount, cost,
               case when cost is not null then 'provider'::cost_basis_source end, now(), now()
        from unnest($3::text[]::uuid[], $4::numeric[], $5::numeric[], $6::numeric[], $7::numeric[])
          as row (security_id, quantity, price, amount, cost)
        on conflict (account_id, security_id, date) do update
        set reported_by_bank = true,
            qty = excluded.qty, price = excluded.price, amount = excluded.amount,
            cost_basis = coalesce(excluded.cost_basis, holdings.cost_basis),
            cost_basis_source = coalesce(excluded.cost_basis_source, holdings.cost_basis_source),
            updated_at = now()
        where (holdings.reported_by_bank, holdings.qty, holdings.price, holdings.amount,
               holdings.cost_basis, holdings.cost_basis_source)
          is distinct from (excluded.reported_by_bank, excluded.qty, excluded.price, excluded.amount,
                            coalesce(excluded.cost_basis, holdings.cost_basis),
                            coalesce(excluded.cost_basis_source, holdings.cost_basis_source))
        """,
        [
          account.id,
          date,
          Enum.map(rows, & &1.security_id),
          Enum.map(rows, & &1.quantity),
          Enum.map(rows, & &1.price),
          Enum.map(rows, & &1.amount),
          Enum.map(rows, & &1.average_cost)
        ]
      )

    if deleted + changed > 0, do: AccountHistory.changed_on(account.id, date)
  end

  defp combined(security_id, positions) do
    quantity = sum(Enum.map(positions, &decimal(&1["quantity"])))
    amount = sum(Enum.map(positions, &value/1))
    costs = Enum.map(positions, &decimal(&1["cost_basis"]))
    cost = if Enum.all?(costs), do: sum(costs), else: @zero

    %{
      security_id: security_id,
      quantity: quantity,
      amount: amount,
      price:
        if(zero?(quantity),
          do: decimal(hd(positions)["institution_price"]) || @zero,
          else: amount |> Decimal.div(quantity) |> Decimal.round(4)
        ),
      average_cost:
        if(Decimal.positive?(cost) and not zero?(quantity),
          do: cost |> Decimal.div(quantity) |> Decimal.round(4)
        )
    }
  end

  defp sum(decimals), do: Enum.reduce(decimals, @zero, &Decimal.add/2)
  defp zero?(decimal), do: Decimal.equal?(decimal, @zero)
end
