defmodule SureWeb.AppTest do
  use SureWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Sure.Repo

  setup do
    [family] =
      Repo.rows!("""
      insert into families (name, timezone, created_at, updated_at)
      values ('Test', 'America/New_York', now(), now())
      returning id::text
      """)

    Repo.query!(
      """
      insert into users (family_id, email, password_digest, created_at, updated_at)
      values ($1::text::uuid, 'person@example.com', $2, now(), now())
      """,
      [family.id, Bcrypt.hash_pwd_salt("correct password")]
    )

    [groceries] =
      Repo.rows!(
        """
        insert into categories (family_id, name, created_at, updated_at)
        values ($1::text::uuid, 'Groceries', now(), now())
        returning id::text
        """,
        [family.id]
      )

    checking = insert_account(family.id, "Checking", "Depository", 1000)
    card = insert_account(family.id, "Card", "CreditCard", 300)

    insert_transaction(checking, "Paycheck", -500, "standard", nil)
    insert_transaction(card, "Corner shop", 80, "standard", groceries.id)
    insert_transaction(card, "Corner shop refund", -30, "standard", groceries.id)
    insert_transaction(checking, "Card payment", 200, "cc_payment", nil)

    %{checking: checking, card: card, groceries: groceries.id}
  end

  test "signing in shows net worth, spending, transactions and an account", %{
    conn: conn,
    checking: checking
  } do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/")

    rejected = post(conn, ~p"/sign-in", email: "person@example.com", password: "wrong")
    assert html_response(rejected, 422) =~ "Invalid email or password."

    conn = post(conn, ~p"/sign-in", email: " Person@Example.com ", password: "correct password")
    assert redirected_to(conn) == "/"

    {:ok, _dashboard, html} = live(conn, ~p"/")
    assert html =~ "$700.00"
    # Groceries are net of the refund, and the card payment isn't spending.
    assert html =~ "$50.00"
    refute html =~ "$280.00"

    {:ok, transactions, _html} = live(conn, ~p"/transactions")
    assert render(transactions) =~ "4 transactions · $530.00 in · $80.00 out"

    transactions |> form("#transaction-filters", %{search: "SHOP"}) |> render_change()
    assert_patch(transactions, ~p"/transactions?search=SHOP")
    assert render(transactions) =~ "2 transactions · $30.00 in · $80.00 out"

    {:ok, _account, html} = live(conn, ~p"/accounts/#{checking}")
    assert html =~ "Paycheck"
    refute html =~ "Corner shop"
  end

  test "edits, imports and rules change transactions and the account's balance", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/accounts/#{card}")

    page |> element("button", ~r/^Corner shop$/) |> render_click()

    page
    |> form("#transaction-panel form", %{amount: "-100", category_id: "", name: "Book shop"})
    |> render_submit()

    # The card starts at zero: 100 spent and 30 refunded.
    assert render(page) =~ "$70.00"

    {:ok, page, _html} = live(conn, ~p"/import")

    csv =
      "date,description,amount,category\n2026-01-05,Fruit shop,12.50,\n2026-01-06,Toy shop,20,Toys\n"

    page
    |> file_input("#upload-form", :csv, [%{name: "card.csv", content: csv, type: "text/csv"}])
    |> render_upload("card.csv")

    page |> form("#import-settings", %{account_id: card}) |> render_change()
    page |> form("#import-settings") |> render_submit()
    assert render(page) =~ "Added 2 transactions."

    {:ok, _page, html} = live(conn, ~p"/accounts/#{card}")
    assert html =~ "$102.50"

    {:ok, page, _html} = live(conn, ~p"/rules?name=shop")

    page |> form("#rule-form", %{set_transaction_category: groceries}) |> render_submit()
    page |> element("button", "Run now") |> render_click()

    # The person chose no category for the book shop, so the rule leaves it alone.
    assert %{"Book shop" => nil, "Fruit shop" => "Groceries", "Toy shop" => "Groceries"} =
             "select e.name, c.name as category from entries e join transactions t on t.id = e.entryable_id left join categories c on c.id = t.category_id"
             |> Repo.rows!()
             |> Map.new(&{&1.name, &1.category})
  end

  defp insert_account(family_id, name, type, balance) do
    [account] =
      Repo.rows!(
        """
        insert into accounts (family_id, name, accountable_type, balance, currency, created_at, updated_at)
        values ($1::text::uuid, $2, $3, $4, 'USD', now(), now())
        returning id::text
        """,
        [family_id, name, type, balance]
      )

    Repo.query!(
      """
      insert into balances (account_id, date, balance, start_cash_balance, flows_factor, created_at, updated_at)
      values ($1::text::uuid, current_date - 1, $2, $2, case when $3::text = 'CreditCard' then -1 else 1 end, now(), now())
      """,
      [account.id, balance, type]
    )

    account.id
  end

  defp insert_transaction(account_id, name, amount, kind, category_id) do
    Repo.query!(
      """
      with new_transaction as (
        insert into transactions (kind, category_id, created_at, updated_at)
        values ($4, $5::text::uuid, now(), now())
        returning id
      )
      insert into entries (account_id, entryable_type, entryable_id, name, amount, currency, date, created_at, updated_at)
      select $1::text::uuid, 'Transaction', id, $2, $3, 'USD',
             (now() at time zone 'America/New_York')::date, now(), now()
      from new_transaction
      """,
      [account_id, name, amount, kind, category_id]
    )
  end
end
