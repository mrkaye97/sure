defmodule Sure.BillsTest do
  use Sure.DataCase, async: true

  alias Sure.{Bills, BillSchedule}

  @today ~D[2026-12-10]

  setup do
    [%{id: account_id}] =
      Repo.rows!("""
      with family as (
        insert into families (name, timezone, created_at, updated_at)
        values ('Test', 'America/New_York', now(), now())
        returning id
      )
      insert into accounts (family_id, name, accountable_type, balance, currency, created_at, updated_at)
      select id, 'Checking', 'Depository', 1000, 'USD', now(), now() from family
      returning id::text
      """)

    %{account_id: account_id}
  end

  test "a monthly payment becomes a bill, and later payments are linked to it", %{
    account_id: account_id
  } do
    for {date, amount} <- [
          {~D[2026-10-01], 100},
          {~D[2026-10-31], 100},
          {~D[2026-12-01], 102},
          {~D[2026-11-15], 100}
        ],
        do: insert_transaction(account_id, "Power Co", date, amount)

    # The payment on the 15th doesn't fit, so this isn't a monthly payment yet.
    assert Bills.list_suggested_bills(Bills.list(), @today) == []

    Repo.query!("update entries set date = '2026-09-30' where date = '2026-11-15'")
    assert [%{day: 1, count: 4} = payment] = Bills.list_suggested_bills(Bills.list(), @today)

    {:ok, _} = Bills.accept_suggested_bill(payment, @today)
    assert Bills.list_suggested_bills(Bills.list(), @today) == []

    assert [
             {~D[2026-10-01], "paid", ["confirmed"]},
             {~D[2026-11-01], "paid", ["confirmed"]},
             {~D[2026-12-01], "paid", ["confirmed"]},
             {~D[2027-01-01], "scheduled", []}
           ] = due_dates()

    # One is still pending, so it's only suggested until it posts.
    entry_id =
      insert_transaction(account_id, "Power Co", ~D[2027-01-01], 102, %{plaid: %{pending: true}})

    {:ok, _} = Bills.update(~D[2027-01-01])
    assert {~D[2027-01-01], "scheduled", ["suggested"]} = Enum.at(due_dates(), 3)

    Repo.query!(
      "update transactions set extra = '{}' where id = (select entryable_id from entries where id = $1::text::uuid)",
      [entry_id]
    )

    {:ok, _} = Bills.update(~D[2027-01-02])
    assert {~D[2027-01-01], "paid", ["confirmed"]} = Enum.at(due_dates(), 3)

    # A payment that a person unlinked isn't linked again.
    due = Enum.find(all_due_dates(), &(&1.due_on == ~D[2027-01-01]))
    {:ok, _} = Bills.reopen(due.id, ~D[2027-01-02])
    assert {~D[2027-01-01], "scheduled", []} = Enum.at(due_dates(), 3)
  end

  test "due dates" do
    for {schedule, expected} <- [
          {%{frequency: "monthly", interval: 1, day: 31},
           [~D[2027-01-31], ~D[2027-02-28], ~D[2027-03-31]]},
          {%{frequency: "monthly", interval: 3, day: 5, anchor: ~D[2026-11-05]},
           [~D[2027-02-05]]},
          {%{frequency: "weekly", interval: 2, weekday: 1, anchor: ~D[2027-03-01]},
           [
             ~D[2027-01-04],
             ~D[2027-01-18],
             ~D[2027-02-01],
             ~D[2027-02-15],
             ~D[2027-03-01],
             ~D[2027-03-15],
             ~D[2027-03-29]
           ]},
          {%{frequency: "yearly", interval: 1, day: 29, month: 2, anchor: ~D[2024-02-29]},
           [~D[2027-02-28]]}
        ] do
      assert BillSchedule.due_dates(schedule, ~D[2027-01-01], ~D[2027-03-31]) == expected
    end
  end

  defp all_due_dates do
    Bills.list_due_dates(Bills.list(), ~D[2027-01-31], ~D[2026-10-01])
  end

  defp due_dates do
    for due <- all_due_dates(), do: {due.due_on, due.status, Enum.map(due.payments, & &1.state)}
  end

  defp insert_transaction(account_id, name, date, amount, extra \\ %{}) do
    [%{id: id}] =
      Repo.rows!(
        """
        with added as (
          insert into transactions (kind, extra, created_at, updated_at)
          values ('standard', $5, now(), now())
          returning id
        )
        insert into entries (account_id, entryable_id, entryable_type, name, date, amount, currency, created_at, updated_at)
        select $1::text::uuid, id, 'Transaction', $2, $3, $4, 'USD', now(), now() from added
        returning id::text
        """,
        [account_id, name, date, amount, extra]
      )

    id
  end
end
