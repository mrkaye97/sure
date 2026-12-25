defmodule Sure.Plaid do
  @moduledoc "Requests to Plaid's API."

  @days_of_history 730
  @page_size 500
  @maximum_restarts 3
  @products_not_available ~w(PRODUCTS_NOT_SUPPORTED ACCESS_NOT_GRANTED NO_INVESTMENT_ACCOUNTS NO_LIABILITY_ACCOUNTS)

  @doc """
  Everything a sync needs from one bank. Transactions are the changes since
  `cursor`. Investments and credit cards are nil when the bank doesn't have them.
  Investments are `:unchanged` when Plaid hasn't asked the bank for them again since
  `investments_updated_at`, the value a previous call returned.
  """
  def fetch(access_token, cursor, investments_updated_at, today) do
    with {:ok, %{"accounts" => accounts, "item" => item}} <-
           post("/accounts/get", %{access_token: access_token}),
         products = products(item),
         {:ok, transactions} <-
           fetch_if("transactions" in products, fn -> transactions(access_token, cursor) end),
         has_investments = "investments" in products and has_account?(accounts, "investment"),
         {:ok, latest_update} <-
           fetch_if(has_investments, fn -> latest_investments_update(access_token) end),
         {:ok, investments} <-
           fetch_if(has_investments, fn ->
             if latest_update != nil and latest_update == investments_updated_at,
               do: {:ok, :unchanged},
               else: investments(access_token, today)
           end),
         {:ok, credit_cards} <-
           fetch_if("liabilities" in products and has_account?(accounts, "credit"), fn ->
             credit_cards(access_token)
           end) do
      {:ok,
       %{
         accounts: accounts,
         transactions: transactions,
         investments: investments,
         investments_updated_at: latest_update,
         credit_cards: credit_cards,
         available_products: item["available_products"] || [],
         billed_products: item["billed_products"] || []
       }}
    end
  end

  @doc """
  Asks Plaid to check the bank for new transactions now. It answers before that is
  done, so the result comes with a later `fetch/3`.
  """
  def request_new_transactions(access_token) do
    fetch_if(true, fn -> post("/transactions/refresh", %{access_token: access_token}) end)
  end

  @doc "A token for Plaid's sign-in window. With an access token it repairs that connection."
  def create_link_token(user_id, access_token \\ nil) do
    products =
      if access_token do
        %{access_token: access_token}
      else
        %{
          products: ["transactions"],
          additional_consented_products: ["investments", "liabilities"],
          transactions: %{days_requested: @days_of_history}
        }
      end

    request =
      Map.merge(products, %{
        user: %{client_user_id: user_id},
        client_name: "Sure",
        country_codes: ["US"],
        language: "en"
      })

    with {:ok, response} <- post("/link/token/create", request), do: {:ok, response["link_token"]}
  end

  def exchange_public_token(public_token) do
    with {:ok, response} <-
           post("/item/public_token/exchange", %{public_token: public_token}) do
      {:ok, %{access_token: response["access_token"], plaid_id: response["item_id"]}}
    end
  end

  defp products(item) do
    (item["billed_products"] || []) ++ (item["consented_products"] || [])
  end

  defp has_account?(accounts, type), do: Enum.any?(accounts, &(&1["type"] == type))

  defp fetch_if(false, _fetch), do: {:ok, nil}

  defp fetch_if(true, fetch) do
    case fetch.() do
      {:error, code} when code in @products_not_available -> {:ok, nil}
      result -> result
    end
  end

  # Plaid asks for all pages again when the data changes between two pages.
  defp transactions(access_token, cursor, restarts \\ 0) do
    case transaction_pages(access_token, cursor, %{added: [], modified: [], removed: []}) do
      {:error, "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"}
      when restarts < @maximum_restarts ->
        transactions(access_token, cursor, restarts + 1)

      result ->
        result
    end
  end

  defp transaction_pages(access_token, cursor, changes) do
    request = %{
      access_token: access_token,
      cursor: cursor,
      count: @page_size,
      options: %{include_original_description: true, days_requested: @days_of_history}
    }

    with {:ok, page} <- post("/transactions/sync", request) do
      changes = %{
        added: changes.added ++ page["added"],
        modified: changes.modified ++ page["modified"],
        removed: changes.removed ++ page["removed"]
      }

      if page["has_more"] do
        transaction_pages(access_token, page["next_cursor"], changes)
      else
        {:ok, Map.put(changes, :cursor, page["next_cursor"])}
      end
    end
  end

  defp latest_investments_update(access_token) do
    with {:ok, response} <- post("/item/get", %{access_token: access_token}) do
      {:ok, get_in(response, ["status", "investments", "last_successful_update"])}
    end
  end

  defp investments(access_token, today) do
    with {:ok, %{"holdings" => holdings, "securities" => held}} <-
           post("/investments/holdings/get", %{access_token: access_token}),
         {:ok, transactions, traded} <- investment_transactions(access_token, today, [], []) do
      {:ok,
       %{
         holdings: holdings,
         transactions: transactions,
         securities: Map.new(held ++ traded, &{&1["security_id"], &1})
       }}
    end
  end

  defp investment_transactions(access_token, today, transactions, securities) do
    request = %{
      access_token: access_token,
      start_date: Date.add(today, -@days_of_history),
      end_date: today,
      options: %{count: @page_size, offset: length(transactions)}
    }

    with {:ok, page} <- post("/investments/transactions/get", request) do
      transactions = transactions ++ page["investment_transactions"]
      securities = securities ++ page["securities"]

      if page["investment_transactions"] == [] or
           length(transactions) >= page["total_investment_transactions"] do
        {:ok, transactions, securities}
      else
        investment_transactions(access_token, today, transactions, securities)
      end
    end
  end

  defp credit_cards(access_token) do
    with {:ok, response} <- post("/liabilities/get", %{access_token: access_token}) do
      {:ok, response["liabilities"]["credit"] || []}
    end
  end

  defp post(path, body) do
    options = Application.fetch_env!(:sure, :plaid)

    request =
      Req.new(
        base_url: options[:url],
        headers: [
          {"plaid-client-id", options[:client_id]},
          {"plaid-secret", options[:secret]}
        ],
        json: body,
        decoders: [json: &Jason.decode(&1, floats: :decimals)],
        receive_timeout: :timer.minutes(2),
        retry: :transient
      )

    case request |> Req.merge(options[:request] || []) |> Req.post(url: path) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      {:ok, %{body: %{"error_code" => code}}} -> {:error, code}
      {:ok, %{status: status}} -> {:error, "HTTP #{status}"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end
end
