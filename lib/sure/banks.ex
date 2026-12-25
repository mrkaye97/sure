defmodule Sure.Banks do
  @moduledoc "The family's bank connections at Plaid."

  alias Sure.{BankImport, Plaid, RailsEncryption, Repo}

  def list do
    Repo.rows!("""
    select pi.id::text, pi.name, pi.status, pi.updated_at,
           coalesce(array_agg(a.name order by a.name) filter (where a.id is not null), '{}') as accounts
    from plaid_items pi
    left join plaid_accounts pa on pa.plaid_item_id = pi.id
    left join account_providers ap on ap.provider_type = 'PlaidAccount' and ap.provider_id = pa.id
    left join accounts a on a.id = ap.account_id
    where not pi.scheduled_for_deletion
    group by pi.id
    order by pi.name
    """)
  end

  def request_new_transactions(bank_id) do
    Plaid.request_new_transactions(credentials(bank_id).access_token)
  end

  @doc "Gets the changes since the last sync and saves them."
  def sync(bank_id, today) do
    bank = credentials(bank_id)
    cursor = bank.next_cursor

    with {:ok, fetched} <-
           Plaid.fetch(bank.access_token, cursor, bank.investments_updated_at, today),
         {:ok, _} <- BankImport.store(bank_id, cursor, fetched, today) do
      :ok
    else
      {:error, "ITEM_LOGIN_REQUIRED" = code} ->
        Repo.query!(
          "update plaid_items set status = 'requires_update' where id = $1::text::uuid",
          [
            bank_id
          ]
        )

        {:error, code}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def link_token_to_add(user_id), do: Plaid.create_link_token(user_id)

  def link_token_to_reconnect(user_id, bank_id) do
    Plaid.create_link_token(user_id, credentials(bank_id).access_token)
  end

  def add(public_token, name) do
    with {:ok, %{access_token: access_token, plaid_id: plaid_id}} <-
           Plaid.exchange_public_token(public_token) do
      Repo.query!(
        """
        insert into plaid_items (family_id, owner_id, name, plaid_id, access_token, created_at, updated_at)
        select family_id, id, $1, $2, $3, now(), now() from users
        """,
        [name, plaid_id, RailsEncryption.encrypt(access_token)]
      )

      :ok
    end
  end

  # Accounts can be added while reconnecting, so the next sync gets their investments
  # even when Plaid reports no newer update.
  def mark_as_reconnected(bank_id) do
    Repo.query!(
      "update plaid_items set status = 'good', investments_updated_at = null where id = $1::text::uuid",
      [bank_id]
    )
  end

  defp credentials(bank_id) do
    [bank] =
      Repo.rows!(
        "select access_token, next_cursor, investments_updated_at from plaid_items where id = $1::text::uuid",
        [bank_id]
      )

    %{bank | access_token: RailsEncryption.decrypt(bank.access_token)}
  end
end
