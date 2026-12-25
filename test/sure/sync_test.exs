defmodule Sure.SyncTest do
  use SureWeb.ConnCase, async: true

  import ExUnit.CaptureLog

  alias Sure.{AccountHistory, RailsEncryption, Repo, Sync, Today}

  setup do
    Repo.query!("""
    insert into families (name, timezone, created_at, updated_at)
    values ('Test', 'America/New_York', now(), now())
    """)

    Repo.query!(
      """
      insert into plaid_items (family_id, name, plaid_id, access_token, created_at, updated_at)
      select id, 'Bank', 'bank', $1, now(), now() from families
      """,
      [RailsEncryption.encrypt("secret token")]
    )

    Req.Test.stub(Sure.MarketPrices, &Plug.Conn.send_resp(&1, 404, ""))
    %{today: Today.date()}
  end

  test "a sync adds accounts, keeps edits, replaces pending transactions and links transfers", %{
    today: today
  } do
    accounts = [
      account("checking", "depository", "checking", 1000),
      account("savings", "depository", "savings", 50),
      account("card", "credit", "credit card", 90),
      account("broker", "investment", "brokerage", 550)
    ]

    pending = transaction("pending", "card", 20, today, %{"pending" => true})

    stub_plaid(accounts, "position 1", %{
      "added" => [
        pending,
        transaction("shop", "card", 70, today),
        transaction("mistake", "savings", 5, Date.add(today, -3)),
        transaction("old", "savings", 11, Date.add(today, -10)),
        transaction("payment out", "checking", 300, today),
        transaction("payment in", "card", -300, Date.add(today, -1))
      ]
    })

    assert Sync.run() == []

    assert %{"checking" => "1000", "card" => "90", "broker" => "550"} = balances()
    assert [%{quantity: quantity}] = Repo.rows!("select distinct qty as quantity from holdings")
    assert Decimal.equal?(quantity, 5)

    assert %{"payment out" => %{kind: "cc_payment"}, "payment in" => %{kind: "funds_movement"}} =
             transactions()

    pending_entry_id = transactions()["pending"].entry_id

    Repo.query!("""
    update entries set name = 'My name', user_modified = true, locked_attributes = '{"name": "now"}'
    where external_id = 'shop'
    """)

    stub_plaid(accounts, "position 2", %{
      "added" => [
        transaction("posted", "card", 24, today, %{"pending_transaction_id" => "pending"}),
        transaction("late", "checking", 8, Date.add(today, -5))
      ],
      "modified" => [transaction("shop", "card", 70, today)],
      "removed" => [%{"transaction_id" => "mistake", "account_id" => "savings"}]
    })

    assert Sync.run() == []

    saved_history = history()
    Repo.query!("update accounts set history_valid_until = null")
    AccountHistory.bring_all_up_to_date(today)
    assert history() == saved_history

    saved = transactions()
    assert saved["shop"].name == "My name"
    assert Decimal.equal?(saved["posted"].amount, 24)
    assert saved["posted"].entry_id == pending_entry_id
    refute Map.has_key?(saved, "pending")
    refute Map.has_key?(saved, "mistake")
    assert_received {:cursor, nil}
    assert_received {:cursor, "position 1"}
  end

  test "when saving fails, nothing is saved and the next sync asks for the same changes", %{
    today: today
  } do
    accounts = [account("checking", "depository", "checking", 1000)]

    stub_plaid(accounts, "position 1", %{
      "added" => [
        transaction("good", "checking", 1, today),
        transaction("bad", "checking", 1, today, %{"date" => "not a date"})
      ]
    })

    log = capture_log(fn -> assert [{"Bank", _reason}] = Sync.run() end)
    assert log =~ "Could not sync Bank"
    assert transactions() == %{}
    assert [%{next_cursor: nil}] = Repo.rows!("select next_cursor from plaid_items")
  end

  defp stub_plaid(accounts, next_cursor, changes) do
    test = self()

    Req.Test.stub(Sure.Plaid, fn conn ->
      response =
        case conn.request_path do
          "/accounts/get" ->
            products = ["transactions", "investments"]
            %{"accounts" => accounts, "item" => %{"billed_products" => products}}

          "/item/get" ->
            %{
              "status" => %{
                "investments" => %{"last_successful_update" => "2026-01-01T00:00:00Z"}
              }
            }

          "/transactions/sync" ->
            assert conn.body_params["access_token"] == "secret token"
            send(test, {:cursor, conn.body_params["cursor"]})

            Map.merge(
              %{"added" => [], "modified" => [], "removed" => []},
              Map.merge(changes, %{"has_more" => false, "next_cursor" => next_cursor})
            )

          "/investments/holdings/get" ->
            %{
              "holdings" => [
                %{
                  "account_id" => "broker",
                  "security_id" => "fund",
                  "quantity" => 5,
                  "institution_price" => 100,
                  "institution_value" => 500.0,
                  "institution_price_as_of" => nil,
                  "cost_basis" => 400
                }
              ],
              "securities" => [%{"security_id" => "fund", "ticker_symbol" => "FUND"}]
            }

          "/investments/transactions/get" ->
            %{
              "investment_transactions" => [],
              "securities" => [],
              "total_investment_transactions" => 0
            }
        end

      Req.Test.json(conn, response)
    end)
  end

  defp account(id, type, subtype, balance) do
    %{
      "account_id" => id,
      "name" => id,
      "mask" => "1234",
      "type" => type,
      "subtype" => subtype,
      "balances" => %{"current" => balance, "available" => nil, "iso_currency_code" => "USD"}
    }
  end

  defp transaction(id, account_id, amount, date, fields \\ %{}) do
    Map.merge(
      %{
        "transaction_id" => id,
        "account_id" => account_id,
        "amount" => amount,
        "date" => Date.to_iso8601(date),
        "name" => id,
        "original_description" => id,
        "pending" => false
      },
      fields
    )
  end

  defp history do
    Repo.rows!(
      "select account_id::text, date, end_balance, end_cash_balance from balances order by 1, 2"
    ) ++
      Repo.rows!(
        "select account_id::text, security_id::text, date, qty, amount from holdings order by 1, 2, 3"
      )
  end

  defp balances do
    Map.new(Repo.rows!("select name, balance from accounts"), fn account ->
      {account.name, account.balance |> Decimal.normalize() |> Decimal.to_string(:normal)}
    end)
  end

  defp transactions do
    """
    select e.id::text as entry_id, e.external_id, e.name, e.amount, t.kind
    from entries e join transactions t on t.id = e.entryable_id
    """
    |> Repo.rows!()
    |> Map.new(&{&1.external_id, &1})
  end
end
