defmodule Sure.Bills do
  @moduledoc """
  Recurring bills and income, the dates they are due, and the transactions that
  paid them.
  """

  alias Sure.{AutomaticFieldChanges, BillDetection, BillMatching, BillSchedule, Repo}

  @days_ahead 90
  @months_of_history 6
  @most_learned_tolerance 25

  # Split transactions are excluded themselves, but the whole can still pay a bill.
  @transactions """
  select e.id::text, e.parent_entry_id::text as parent_id, e.entryable_id::text as transaction_id,
         e.date, e.name, e.amount, e.account_id::text, a.name as account_name, a.accountable_type as account_type,
         t.merchant_id::text, m.name as merchant_name, t.category_id::text,
         coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true' as pending
  from entries e
  join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
  join accounts a on a.id = e.account_id
  left join merchants m on m.id = t.merchant_id
  where t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
    and (not e.excluded or exists (select 1 from entries part where part.parent_entry_id = e.id))
  """

  # An ended bill no longer claims the transactions that paid it.
  @not_linked """
  not exists (
    select 1
    from recurring_allocations paid
    join recurring_occurrences o on o.id = paid.recurring_occurrence_id
    join recurring_transactions r on r.id = o.recurring_transaction_id
    join entries paid_entry on paid_entry.id = paid.entry_id
    where paid.state = 'confirmed' and r.status <> 'ended'
      and (e.id in (paid_entry.id, paid_entry.parent_entry_id) or e.parent_entry_id = paid_entry.id)
  )
  """

  @doc "Active, paused and ended bills. Positive amounts are money out."
  def list do
    """
    select r.id::text, r.name, r.matcher_hints ->> 'detected_name' as detected_name,
           coalesce(r.matcher_hints -> 'name_aliases', '[]') as other_names,
           coalesce(r.name, m.name) as display_name, r.merchant_id::text, r.account_id::text,
           a.name as account_name, r.category_id::text, r.amount, r.status, r.bill_type, r.manual,
           r.matcher_hints ? 'schedule_pinned_at' as schedule_set_by_person,
           r.match_days_early as days_early, r.match_days_late as days_late,
           greatest(r.amount_tolerance_pct, (r.matcher_hints ->> 'learned_tolerance_pct')::numeric) as tolerance_percent,
           coalesce(rule.frequency, 'monthly') as frequency, coalesce(rule.interval, 1) as interval,
           coalesce(rule.day_of_month, r.expected_day_of_month) as day, rule.weekday, rule.month_of_year as month,
           coalesce(r.anchor_date, r.last_occurrence_date) as anchor,
           price.previous_amount, price.effective_on as price_changed_on
    from recurring_transactions r
    left join merchants m on m.id = r.merchant_id
    left join accounts a on a.id = r.account_id
    left join recurrence_rules rule on rule.recurring_transaction_id = r.id and rule.position = 0
    left join recurring_price_changes price on price.recurring_transaction_id = r.id and not exists (
      select 1 from recurring_price_changes newer
      where newer.recurring_transaction_id = r.id and newer.effective_on > price.effective_on
    )
    where r.status in ('active', 'paused', 'ended')
    order by lower(coalesce(r.name, m.name)), r.amount
    """
    |> Repo.rows!()
    |> Enum.map(fn row ->
      {schedule, bill} = Map.split(row, [:frequency, :interval, :day, :weekday, :month, :anchor])
      Map.put(bill, :schedule, schedule)
    end)
  end

  @doc """
  Due dates of active bills: every unpaid one up to `until`, and the ones paid or
  skipped since `closed_since`. Each has its payments.
  """
  def list_due_dates(bills, until, closed_since) do
    active = for %{status: "active"} = bill <- bills, into: %{}, do: {bill.id, bill}

    rows =
      Repo.rows!(
        """
        select o.id::text, o.recurring_transaction_id::text as bill_id, o.due_on, o.status, o.closed_source,
               coalesce(o.expected_amount, abs(r.amount)) as expected
        from recurring_occurrences o
        join recurring_transactions r on r.id = o.recurring_transaction_id
        where r.id = any($1::text[]::uuid[])
          and case when o.status = 'scheduled' then o.due_on <= $2 else o.due_on >= $3 end
        order by o.due_on, o.id
        """,
        [Map.keys(active), until, closed_since]
      )

    payments =
      """
      select p.id::text, p.recurring_occurrence_id::text as due_id, p.state, p.allocated_amount as amount,
             coalesce(e.date, p.paid_on) as date, e.name
      from recurring_allocations p
      left join entries e on e.id = p.entry_id
      where p.recurring_occurrence_id = any($1::text[]::uuid[])
      order by 5
      """
      |> Repo.rows!([Enum.map(rows, & &1.id)])
      |> Enum.group_by(& &1.due_id)

    for row <- rows do
      Map.merge(row, %{bill: active[row.bill_id], payments: Map.get(payments, row.id, [])})
    end
  end

  @doc "Monthly payments that aren't a bill yet and weren't dismissed."
  def list_suggested_bills(bills, today) do
    for payment <- monthly_payments(today),
        Decimal.compare(Decimal.abs(payment.average), 1) != :lt,
        BillDetection.matching_bill(payment, bills) == nil,
        do: payment
  end

  @doc "Adds the coming due dates and links new transactions to them. Runs after each sync."
  def update(today) do
    Repo.transact(fn ->
      update_from_monthly_payments(list(), today)

      for %{status: "active"} = bill <- list() do
        add_due_dates(bill, first_unpaid_date(bill, today), today)
      end

      link_payments(today, ["confirmed", "suggested"])
      update_prices()
      {:ok, nil}
    end)
  end

  def accept_suggested_bill(payment, today) do
    subscription =
      payment.same_amount and payment.account_type == "CreditCard" and
        Decimal.compare(payment.amount, 150) != :gt

    type =
      cond do
        Decimal.negative?(payment.amount) -> "income"
        subscription -> "subscription"
        true -> "bill"
      end

    insert_detected_bill(payment, "active", type, today)
  end

  @doc "An ended bill keeps the same payments from being suggested again."
  def dismiss_suggested_bill(payment, today) do
    insert_detected_bill(payment, "ended", "bill", today)
  end

  @doc "Creates a bill, or changes the given one."
  def save(bill, params, today) do
    with {:ok, values} <- parse(params, today) do
      Repo.transact(fn ->
        id = if bill, do: update_bill(bill, values, today), else: insert_bill(values)

        cond do
          id == nil ->
            {:error, "There already is a bill with this name and amount."}

          bill == nil ->
            replace_schedule(id, values)
            link_history(id, today)
            {:ok, nil}

          {values.frequency, values.interval} != {bill.schedule.frequency, bill.schedule.interval} or
              values.due_on != BillSchedule.next_due_date(bill.schedule, today) ->
            replace_schedule(id, values)
            delete_coming_due_dates(id, today)
            update(today)

          true ->
            update(today)
        end
      end)
    end
  end

  def set_status(bill_id, status, today) when status in ["active", "paused", "ended"] do
    Repo.query!(
      """
      update recurring_transactions
      set status = $2::text, cancelled_on = case when $2::text = 'ended' then $3::date end, updated_at = now()
      where id = $1::text::uuid
      """,
      [bill_id, status, today]
    )

    update(today)
  end

  def skip(due_id), do: close(due_id, "skipped")

  @doc "Marks a due date as paid without a transaction."
  def mark_paid(due_id, today) do
    Repo.transact(fn ->
      Repo.query!(
        """
        insert into recurring_allocations
          (recurring_occurrence_id, allocated_amount, currency, state, source, paid_on, created_at, updated_at)
        select due.id, due.remaining, 'USD', 'confirmed', 'user_created', $2, now(), now()
        from (
          select o.id, coalesce(o.expected_amount, abs(r.amount)) - coalesce((
            select sum(paid.allocated_amount) from recurring_allocations paid
            where paid.recurring_occurrence_id = o.id and paid.state = 'confirmed'
          ), 0) as remaining
          from recurring_occurrences o
          join recurring_transactions r on r.id = o.recurring_transaction_id
          where o.id = $1::text::uuid and o.status = 'scheduled'
        ) due
        where due.remaining > 0
        """,
        [due_id, today]
      )

      {:ok, close(due_id, "paid")}
    end)
  end

  @doc "Undoes a payment, a skip or a mark as paid. Unlinked transactions aren't matched with the bill again."
  def reopen(due_id, today) do
    Repo.transact(fn ->
      Repo.query!(
        """
        with deleted as (
          delete from recurring_allocations
          where recurring_occurrence_id = $1::text::uuid
          returning entry_id
        )
        insert into recurring_match_rejections (recurring_transaction_id, entry_id, created_at, updated_at)
        select o.recurring_transaction_id, deleted.entry_id, now(), now()
        from deleted
        join recurring_occurrences o on o.id = $1::text::uuid
        where deleted.entry_id is not null
        on conflict do nothing
        """,
        [due_id]
      )

      Repo.query!(
        """
        update recurring_occurrences
        set status = 'scheduled', closed_at = null, closed_source = null, expected_amount = null, updated_at = now()
        where id = $1::text::uuid
        """,
        [due_id]
      )

      update(today)
    end)
  end

  @doc "Turns down a suggested payment."
  def reject(payment_id, today) do
    Repo.transact(fn ->
      Repo.query!(
        """
        insert into recurring_match_rejections (recurring_transaction_id, entry_id, created_at, updated_at)
        select o.recurring_transaction_id, p.entry_id, now(), now()
        from recurring_allocations p
        join recurring_occurrences o on o.id = p.recurring_occurrence_id
        where p.id = $1::text::uuid and p.state = 'suggested'
        on conflict do nothing
        """,
        [payment_id]
      )

      update(today)
    end)
  end

  def confirm(payment_id, today) do
    case Repo.rows!(
           """
           select recurring_occurrence_id::text as due_id, entry_id::text
           from recurring_allocations
           where id = $1::text::uuid and state = 'suggested'
           """,
           [payment_id]
         ) do
      [payment] -> link(payment.due_id, payment.entry_id, today)
      [] -> {:ok, nil}
    end
  end

  @doc "Transactions a person could pick as the payment of a due date, closest in amount first."
  def list_possible_payments(due) do
    Repo.rows!(
      """
      select * from (#{@transactions} and #{@not_linked}) possible
      where date between $1::date - 45 and $1::date + 45
        and sign(amount) = sign($2::numeric)
        and ($3::text is null or account_id = $3)
      order by abs(abs(amount) - $4), abs(date - $1::date)
      limit 10
      """,
      [due.due_on, due.bill.amount, due.bill.account_id, due.expected]
    )
  end

  @doc """
  Links a transaction a person chose. The bill remembers its name, and how far its
  amount was off, for the next match.
  """
  def link(due_id, entry_id, today) do
    Repo.transact(fn ->
      Repo.query!(
        "delete from recurring_allocations where entry_id = $1::text::uuid and state = 'suggested'",
        [entry_id]
      )

      Repo.query!(
        """
        insert into recurring_allocations
          (recurring_occurrence_id, entry_id, allocated_amount, currency, source_amount, source_currency, state, source, paid_on, created_at, updated_at)
        select $1::text::uuid, e.id, abs(e.amount), 'USD', abs(e.amount), 'USD', 'confirmed', 'user_confirmed', e.date, now(), now()
        from (#{@transactions} and #{@not_linked}) possible
        join entries e on e.id = possible.id::uuid
        where e.id = $2::text::uuid
        """,
        [due_id, entry_id]
      )

      learn_from_payment(due_id, entry_id)
      after_linking([due_id])
      update(today)
    end)
  end

  defp monthly_payments(today) do
    Repo.rows!(
      "select * from (#{@transactions}) recent where date >= $1 and account_type <> 'Investment'",
      [Date.shift(today, month: -3)]
    )
    |> BillDetection.monthly_payments(today)
  end

  # A detected bill's day follows its payments, unless a person set the schedule.
  defp update_from_monthly_payments(bills, today) do
    for payment <- monthly_payments(today),
        bill = BillDetection.matching_bill(payment, bills),
        bill.status != "ended" and not bill.manual do
      day = if bill.schedule_set_by_person, do: bill.schedule.day, else: payment.day

      Repo.query!(
        """
        update recurring_transactions
        set expected_day_of_month = $2, last_occurrence_date = $3,
            category_id = coalesce(category_id, case when amount > 0 then $4::text::uuid end), updated_at = now()
        where id = $1::text::uuid
        """,
        [bill.id, day, payment.last_date, payment.category_id]
      )

      if day != bill.schedule.day, do: delete_coming_due_dates(bill.id, today)
    end
  end

  # The next due date a person entered is where a bill starts.
  defp first_unpaid_date(bill, today) do
    current = BillSchedule.current_due_date(bill.schedule, today)

    if bill.schedule_set_by_person,
      do: Enum.max([current, bill.schedule.anchor], Date),
      else: current
  end

  # After a bill's day has moved, a month can already have a due date on the old day.
  defp add_due_dates(bill, from, today) do
    until =
      Enum.max(
        [Date.add(today, @days_ahead), BillSchedule.next_due_date(bill.schedule, today)],
        Date
      )

    Repo.query!(
      """
      insert into recurring_occurrences
        (recurring_transaction_id, family_id, original_due_on, due_on, currency, status, created_at, updated_at)
      select r.id, r.family_id, new.due_on, new.due_on, 'USD', 'scheduled', now(), now()
      from recurring_transactions r
      cross join unnest($2::date[]) as new (due_on)
      where r.id = $1::text::uuid
        and not exists (
          select 1 from recurring_occurrences o
          where o.recurring_transaction_id = r.id and abs(o.due_on - new.due_on) <= $3
        )
      on conflict do nothing
      """,
      [
        bill.id,
        BillSchedule.due_dates(bill.schedule, from, until),
        max(div(BillSchedule.days_between(bill.schedule) - 1, 2), 1)
      ]
    )
  end

  defp delete_coming_due_dates(bill_id, today) do
    Repo.query!(
      """
      delete from recurring_occurrences o
      where o.recurring_transaction_id = $1::text::uuid and o.status = 'scheduled' and o.due_on >= $2
        and not exists (select 1 from recurring_allocations p where p.recurring_occurrence_id = o.id)
      """,
      [bill_id, today]
    )
  end

  # Suggestions are worked out again each time, so one whose transaction has
  # posted since then becomes a payment.
  defp link_payments(today, states) do
    Repo.query!("""
    delete from recurring_allocations p
    using recurring_occurrences o
    where o.id = p.recurring_occurrence_id and p.state = 'suggested' and o.status = 'scheduled'
    """)

    bills =
      for %{status: status} = bill <- list(), status != "ended", into: %{}, do: {bill.id, bill}

    due_dates =
      for row <-
            Repo.rows!(
              """
              select o.id::text, o.recurring_transaction_id::text as bill_id, greatest(o.due_on, o.snoozed_until) as due_on,
                     coalesce(o.expected_amount, abs(r.amount)) as expected
              from recurring_occurrences o
              join recurring_transactions r on r.id = o.recurring_transaction_id
              where o.status = 'scheduled' and r.id = any($1::text[]::uuid[])
                and o.due_on <= $2::date + r.match_days_early
              """,
              [Map.keys(bills), today]
            ),
          do: Map.put(row, :bill, bills[row.bill_id])

    earliest =
      due_dates
      |> Enum.map(&Date.add(&1.due_on, -&1.bill.days_early))
      |> Enum.min(Date, fn -> today end)

    transactions =
      Repo.rows!(
        "select * from (#{@transactions} and #{@not_linked}) recent where date between $1 and $2",
        [earliest, today]
      )

    rejected =
      for row <-
            Repo.rows!(
              "select recurring_transaction_id::text as bill_id, entry_id::text from recurring_match_rejections"
            ),
          into: MapSet.new(),
          do: {row.bill_id, row.entry_id}

    matches =
      due_dates
      |> BillMatching.match(transactions, rejected, today)
      |> Enum.filter(&(&1.state in states))

    Repo.query!(
      """
      insert into recurring_allocations
        (recurring_occurrence_id, entry_id, allocated_amount, currency, source_amount, source_currency, state, source,
         match_confidence, match_signals, paid_on, created_at, updated_at)
      select new.due_id, e.id, abs(e.amount), 'USD', abs(e.amount), 'USD', new.state, 'auto_matched',
             new.confidence, new.signals, e.date, now(), now()
      from unnest($1::text[]::uuid[], $2::text[]::uuid[], $3::text[], $4::float8[], $5::jsonb[])
        as new (due_id, entry_id, state, confidence, signals)
      join entries e on e.id = new.entry_id
      """,
      [
        Enum.map(matches, & &1.due.id),
        Enum.map(matches, & &1.transaction.id),
        Enum.map(matches, & &1.state),
        Enum.map(matches, & &1.confidence),
        Enum.map(matches, & &1.signals)
      ]
    )

    after_linking(for %{state: "confirmed"} = match <- matches, do: match.due.id)
  end

  # One payment close to the expected amount settles a due date. Several have to
  # add up to it.
  defp after_linking(due_ids) do
    Repo.query!(
      """
      update recurring_occurrences o
      set status = 'paid', closed_at = now(), closed_source = 'auto', expected_amount = due.expected, updated_at = now()
      from (
        select o.id, coalesce(o.expected_amount, abs(r.amount)) as expected,
               greatest(r.amount_tolerance_pct, (r.matcher_hints ->> 'learned_tolerance_pct')::numeric) / 100 as tolerance,
               count(*) as payments, sum(p.allocated_amount) as paid
        from recurring_occurrences o
        join recurring_transactions r on r.id = o.recurring_transaction_id
        join recurring_allocations p on p.recurring_occurrence_id = o.id and p.state = 'confirmed'
        where o.id = any($1::text[]::uuid[]) and o.status = 'scheduled'
        group by o.id, r.id
      ) due
      where due.id = o.id
        and (due.paid >= due.expected - 0.01
             or (due.payments = 1 and abs(due.paid - due.expected) <= due.expected * due.tolerance))
      """,
      [due_ids]
    )

    uncategorized =
      Repo.rows!(
        """
        select distinct on (t.id) t.id::text as transaction_id, r.category_id::text
        from recurring_allocations p
        join recurring_occurrences o on o.id = p.recurring_occurrence_id
        join recurring_transactions r on r.id = o.recurring_transaction_id
        join entries e on e.id = p.entry_id
        join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
        where o.id = any($1::text[]::uuid[]) and p.state = 'confirmed'
          and t.category_id is null and r.category_id is not null
        """,
        [due_ids]
      )

    AutomaticFieldChanges.set_field(
      "transactions",
      "category_id",
      "uuid",
      "recurring_bill",
      Enum.map(uncategorized, &{&1.transaction_id, &1.category_id})
    )
  end

  # The price changed when the last two payments agree on a different amount. An
  # amount a person entered is kept, and the change is only recorded.
  defp update_prices do
    Repo.query!("""
    with settled as (
      select o.recurring_transaction_id as bill_id, o.due_on, count(*) as payments, max(p.allocated_amount) as paid,
             (array_agg(p.entry_id))[1] as entry_id,
             row_number() over (partition by o.recurring_transaction_id order by o.due_on desc) as position
      from recurring_occurrences o
      join recurring_allocations p on p.recurring_occurrence_id = o.id and p.state = 'confirmed'
      where o.status = 'paid'
      group by o.id
    ),
    changes as (
      insert into recurring_price_changes
        (recurring_transaction_id, effective_on, previous_amount, new_amount, currency, source, entry_id, created_at, updated_at)
      select r.id, latest.due_on, r.amount, latest.paid, 'USD', 'detected', latest.entry_id, now(), now()
      from recurring_transactions r
      join settled latest on latest.bill_id = r.id and latest.position = 1
      join settled previous on previous.bill_id = r.id and previous.position = 2
      where r.status = 'active' and r.amount > 0
        and latest.payments = 1 and previous.payments = 1
        and abs(latest.paid - previous.paid) <= 0.01
        and abs(latest.paid - r.amount) > 0.01
        and not exists (
          select 1 from recurring_price_changes known
          where known.recurring_transaction_id = r.id
            and (known.effective_on >= latest.due_on or known.new_amount = latest.paid)
        )
      returning recurring_transaction_id, new_amount
    )
    update recurring_transactions r
    set amount = changes.new_amount, updated_at = now()
    from changes
    where r.id = changes.recurring_transaction_id and not r.manual
    """)
  end

  defp learn_from_payment(due_id, entry_id) do
    [%{bill_id: bill_id, expected: expected, amount: amount, name: name}] =
      Repo.rows!(
        """
        select o.recurring_transaction_id::text as bill_id, coalesce(o.expected_amount, abs(r.amount)) as expected,
               abs(e.amount) as amount, e.name
        from recurring_occurrences o
        join recurring_transactions r on r.id = o.recurring_transaction_id
        join entries e on e.id = $2::text::uuid
        where o.id = $1::text::uuid
        """,
        [due_id, entry_id]
      )

    bill = Enum.find(list(), &(&1.id == bill_id))
    known_names = Enum.reject([bill.name, bill.detected_name | bill.other_names], &is_nil/1)

    names =
      if bill.merchant_id == nil and
           BillMatching.normalize_name(name) not in Enum.map(
             known_names,
             &BillMatching.normalize_name/1
           ),
         do: %{name_aliases: bill.other_names ++ [name]},
         else: %{}

    percent_off =
      amount
      |> Decimal.sub(expected)
      |> Decimal.abs()
      |> Decimal.div(expected)
      |> Decimal.mult(100)

    tolerance =
      if Decimal.gt?(percent_off, bill.tolerance_percent) and
           Decimal.compare(percent_off, @most_learned_tolerance) != :gt,
         do: %{
           learned_tolerance_pct: percent_off |> Decimal.round(1, :ceiling) |> Decimal.to_float()
         },
         else: %{}

    Repo.query!(
      "update recurring_transactions set matcher_hints = matcher_hints || $2, updated_at = now() where id = $1::text::uuid",
      [bill_id, Map.merge(names, tolerance)]
    )
  end

  defp close(due_id, status) do
    Repo.query!(
      """
      update recurring_occurrences o
      set status = $2, closed_at = now(), closed_source = 'user',
          expected_amount = coalesce(o.expected_amount, abs(r.amount)), updated_at = now()
      from recurring_transactions r
      where r.id = o.recurring_transaction_id and o.id = $1::text::uuid and o.status = 'scheduled'
      """,
      [due_id, status]
    )
  end

  # Rails stored its suggestions as bills, which would clash with the new one.
  defp insert_detected_bill(payment, status, type, today) do
    Repo.transact(fn ->
      Repo.query!(
        """
        delete from recurring_transactions
        where status = 'suggested' and account_id = $1::text::uuid
          and merchant_id is not distinct from $2::text::uuid and name is not distinct from $3
        """,
        [payment.account_id, payment.merchant_id, payment.name]
      )

      [%{id: id}] =
        Repo.rows!(
          """
          insert into recurring_transactions
            (family_id, account_id, merchant_id, name, matcher_hints, amount, currency, expected_day_of_month,
             last_occurrence_date, next_expected_date, occurrence_count, status, bill_type, category_id, manual, declared_on, created_at, updated_at)
          select id, $1::text::uuid, $2::text::uuid, $3, $4, $5, 'USD', $6, $7, $7, $8, $9, $10, $11::text::uuid, false, $12, now(), now()
          from families
          returning id::text
          """,
          [
            payment.account_id,
            payment.merchant_id,
            payment.name,
            if(payment.name, do: %{detected_name: payment.name}, else: %{}),
            payment.amount,
            payment.day,
            payment.last_date,
            payment.count,
            status,
            type,
            if(type != "income", do: payment.category_id),
            today
          ]
        )

      if status == "active", do: link_history(id, today)
      {:ok, nil}
    end)
  end

  # A new bill starts with the payments of the last months. Older due dates
  # without one say nothing, so they are removed again.
  defp link_history(bill_id, today) do
    bill = Enum.find(list(), &(&1.id == bill_id))
    add_due_dates(bill, Date.shift(today, month: -@months_of_history), today)
    link_payments(today, ["confirmed"])

    Repo.query!(
      """
      delete from recurring_occurrences o
      where o.recurring_transaction_id = $1::text::uuid and o.status = 'scheduled' and o.due_on < $2
        and not exists (select 1 from recurring_allocations p where p.recurring_occurrence_id = o.id)
      """,
      [bill_id, first_unpaid_date(bill, today)]
    )

    update(today)
  end

  defp insert_bill(values) do
    rows =
      Repo.rows!(
        """
        insert into recurring_transactions
          (family_id, name, amount, bill_type, account_id, category_id, currency, expected_day_of_month,
           last_occurrence_date, next_expected_date, status, manual, declared_on, created_at, updated_at)
        select id, $1, $2, $3, $4::text::uuid, $5::text::uuid, 'USD', $6, $7, $7, 'active', true, current_date, now(), now()
        from families
        on conflict do nothing
        returning id::text
        """,
        [
          values.name,
          values.amount,
          values.type,
          values.account_id,
          values.category_id,
          values.due_on.day,
          values.due_on
        ]
      )

    with [%{id: id}] <- rows, do: id, else: ([] -> nil)
  end

  # Dates that are already due keep the old amount.
  defp update_bill(bill, values, today) do
    if not Decimal.equal?(bill.amount, values.amount) do
      Repo.query!(
        """
        update recurring_occurrences
        set expected_amount = $2, updated_at = now()
        where recurring_transaction_id = $1::text::uuid and status = 'scheduled' and expected_amount is null and due_on <= $3
        """,
        [bill.id, Decimal.abs(bill.amount), today]
      )

      Repo.query!(
        """
        insert into recurring_price_changes
          (recurring_transaction_id, effective_on, previous_amount, new_amount, currency, source, created_at, updated_at)
        select $1::text::uuid, $2, $3, $4, 'USD', 'user', now(), now()
        where $3::numeric > 0 and $4::numeric > 0
        on conflict (recurring_transaction_id, effective_on) do update
        set new_amount = excluded.new_amount, source = 'user', updated_at = now()
        """,
        [bill.id, today, bill.amount, values.amount]
      )
    end

    # The name the bank uses stays known when a bill is renamed.
    Repo.query!(
      """
      update recurring_transactions
      set matcher_hints = case
            when name is not null and name <> $2 and not matcher_hints ? 'detected_name'
              then matcher_hints || jsonb_build_object('detected_name', name)
            else matcher_hints
          end,
          name = case when merchant_id is not null and $2 = (select m.name from merchants m where m.id = merchant_id) then name else $2 end,
          amount = $3, bill_type = $4, account_id = $5::text::uuid, category_id = $6::text::uuid, updated_at = now()
      where id = $1::text::uuid
      """,
      [bill.id, values.name, values.amount, values.type, values.account_id, values.category_id]
    )

    bill.id
  end

  defp replace_schedule(bill_id, values) do
    %{frequency: frequency, interval: interval, due_on: due_on} = values

    Repo.query!(
      """
      update recurring_transactions
      set expected_day_of_month = $2, anchor_date = $3, updated_at = now(),
          matcher_hints = matcher_hints || jsonb_build_object('schedule_pinned_at', now())
      where id = $1::text::uuid
      """,
      [bill_id, due_on.day, due_on]
    )

    Repo.query!(
      "delete from recurrence_rules where recurring_transaction_id = $1::text::uuid",
      [bill_id]
    )

    Repo.query!(
      """
      insert into recurrence_rules
        (recurring_transaction_id, position, frequency, interval, day_of_month, weekday, month_of_year, created_at, updated_at)
      values ($1::text::uuid, 0, $2, $3, $4, $5, $6, now(), now())
      """,
      [
        bill_id,
        frequency,
        interval,
        if(frequency != "weekly", do: due_on.day),
        if(frequency == "weekly", do: rem(Date.day_of_week(due_on), 7)),
        if(frequency == "yearly", do: due_on.month)
      ]
    )
  end

  defp parse(params, today) do
    with {:ok, amount} <- Sure.TransactionEditing.parse_amount(params["amount"]),
         {:amount, true} <- {:amount, Decimal.positive?(amount)},
         {:name, name} when name != "" <- {:name, String.trim(params["name"] || "")},
         {:ok, due_on} <- Date.from_iso8601(params["due_on"] || ""),
         {:due_on, true} <- {:due_on, Date.compare(due_on, today) == :gt},
         {:ok, {frequency, interval}} <- parse_frequency(params["frequency"]) do
      type = if params["type"] in ~w(bill subscription income), do: params["type"], else: "bill"

      {:ok,
       %{
         name: name,
         amount: if(type == "income", do: Decimal.negate(amount), else: amount),
         type: type,
         account_id: blank_to_nil(params["account_id"]),
         category_id: blank_to_nil(params["category_id"]),
         frequency: frequency,
         interval: interval,
         due_on: due_on
       }}
    else
      {:amount, _} -> {:error, "Enter an amount above zero."}
      {:name, _} -> {:error, "Enter a name."}
      {:due_on, _} -> {:error, "Enter the next date it's due, after today."}
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, _} -> {:error, "Enter the next date it's due."}
    end
  end

  defp parse_frequency(text) do
    with [frequency, interval] when frequency in ~w(weekly monthly yearly) <-
           String.split(text || "", "-"),
         {interval, ""} when interval in 1..12 <- Integer.parse(interval) do
      {:ok, {frequency, interval}}
    else
      _ -> {:error, "Choose how often it's due."}
    end
  end

  defp blank_to_nil(blank) when blank in [nil, ""], do: nil
  defp blank_to_nil(text), do: text
end
