defmodule SureWeb.AppTest do
  use SureWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Sure.Repo

  setup do
    Repo.query!(
      """
      insert into users (email, password_digest, timezone)
      values ('person@example.com', $1, 'America/New_York')
      """,
      [Bcrypt.hash_pwd_salt("correct password")]
    )

    [groceries] =
      Repo.rows!("insert into categories (name) values ('Groceries') returning id::text")

    checking = insert_account("Checking", "Depository", 1000)
    card = insert_account("Card", "CreditCard", 300)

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
    # The refund isn't income.
    assert html =~ "Income $500.00, expenses $50.00"

    {:ok, transactions, _html} = live(conn, ~p"/transactions")
    assert render(transactions) =~ "4 transactions · $530.00 in · $80.00 out"

    transactions |> form("#transaction-filters", %{search: "SHOP"}) |> render_change()
    assert_patch(transactions, ~p"/transactions?search=SHOP")
    assert render(transactions) =~ "2 transactions · $30.00 in · $80.00 out"

    {:ok, _account, html} = live(conn, ~p"/accounts/#{checking}")
    assert html =~ "Paycheck"
    refute html =~ "Corner shop"
  end

  test "the retirement page forecasts savings from the last year's income and spending", %{
    conn: conn
  } do
    Repo.query!("""
    with plan as (
      insert into retirement_plans (user_id, birth_year, retirement_date)
      select id, 1990, '2055-01-01' from users
      returning id
    )
    insert into retirement_plan_streams (retirement_plan_id, kind, name, annual_amount, valued_on)
    select id, 'expense', 'Living costs', 40000, current_date from plan
    """)

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/retirement")

    assert has_element?(page, "#retirement-chart")

    assert render_async(page, 5000) =~
             "The same returns with the worst years right after retiring"
  end

  test "a category that the classifier chose is reviewed until a person confirms it", %{
    conn: conn,
    card: card,
    groceries: groceries
  } do
    insert_transaction(card, "Fruit stand", 12, "standard", groceries)

    Repo.query!(
      """
      insert into data_enrichments (enrichable_type, enrichable_id, attribute_name, source, value)
      select 'Transaction', entryable_id, 'category_id', 'bayes', to_jsonb($1::text)
      from entries where name = 'Fruit stand'
      """,
      [groceries]
    )

    conn = post(conn, ~p"/sign-in", email: "person@example.com", password: "correct password")
    {:ok, page, _html} = live(conn, ~p"/")

    assert has_element?(page, "#review", "Fruit stand")
    assert has_element?(page, "#review", "Paycheck")
    refute has_element?(page, "#review", "Corner shop")

    page |> element("#review") |> render_submit(%{"entry_id" => entry_id("Fruit stand")})

    refute has_element?(page, "#review", "Fruit stand")
    assert has_element?(page, "#review", "Paycheck")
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

  defp entry_id(name) do
    [%{id: id}] = Repo.rows!("select id::text from entries where name = $1", [name])
    id
  end

  defp insert_account(name, type, balance) do
    [account] =
      Repo.rows!(
        """
        insert into accounts (name, type, balance) values ($1, $2, $3)
        returning id::text
        """,
        [name, type, balance]
      )

    Repo.query!(
      """
      insert into balances (account_id, date, balance)
      values ($1::text::uuid, current_date - 1, $2)
      """,
      [account.id, balance]
    )

    account.id
  end

  defp insert_transaction(account_id, name, amount, kind, category_id) do
    Repo.query!(
      """
      with new_transaction as (
        insert into transactions (kind, category_id) values ($4, $5::text::uuid)
        returning id
      )
      insert into entries (account_id, entryable_type, entryable_id, name, amount, date)
      select $1::text::uuid, 'Transaction', id, $2, $3, (now() at time zone 'America/New_York')::date
      from new_transaction
      """,
      [account_id, name, amount, kind, category_id]
    )
  end
end
