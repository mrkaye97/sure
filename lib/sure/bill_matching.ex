defmodule Sure.BillMatching do
  @moduledoc """
  Decides which transactions paid which due dates. A clear match is linked. A
  likely one is only suggested, and so is every match with a pending transaction.
  """

  alias Sure.BillSchedule

  @link_from 0.85
  @suggest_from 0.60
  @clearly_better_by 0.15
  @days_until_overdue 3

  @doc """
  Takes unpaid due dates, each with its `:bill`, and returns
  `%{due, transaction, confidence, signals, state}` with state "confirmed" or
  "suggested". `rejected` holds the `{bill_id, transaction_id}` pairs a person
  turned down.
  """
  def match(due_dates, transactions, rejected, today) do
    candidates =
      for transaction <- transactions,
          {bill_id, bill_due_dates} <- Enum.group_by(due_dates, & &1.bill.id),
          {bill_id, transaction.id} not in rejected,
          same_payee?(hd(bill_due_dates).bill, transaction),
          candidate =
            bill_due_dates
            |> Enum.flat_map(&candidate(&1, transaction, today))
            |> Enum.min_by(&days_from_due(&1.due, transaction), fn -> nil end),
          do: candidate

    candidate_ids = MapSet.new(candidates, & &1.transaction.id)

    # A split transaction and its parts are the same money, and the whole goes first.
    candidates
    |> Enum.sort_by(
      &{&1.transaction.parent_id in candidate_ids, -&1.confidence, &1.due.id, &1.transaction.id}
    )
    |> Enum.reduce([], fn candidate, matches ->
      state = state(candidate, candidates)

      if state && not Enum.any?(matches, &conflicts?(&1, candidate)),
        do: [Map.put(candidate, :state, state) | matches],
        else: matches
    end)
  end

  def overdue?(due, today), do: Date.diff(today, due.due_on) > @days_until_overdue

  @doc "How far a payment may be from the expected amount, as a share of it."
  def tolerance(bill), do: Decimal.div(bill.tolerance_percent, 100)

  def normalize_name(name) do
    name |> String.downcase() |> String.split() |> Enum.join(" ")
  end

  defp same_payee?(bill, transaction) do
    bill.account_id in [nil, transaction.account_id] and
      Decimal.negative?(bill.amount) == Decimal.negative?(transaction.amount) and
      if bill.merchant_id,
        do: bill.merchant_id == transaction.merchant_id,
        else: same_name?(bill, transaction)
  end

  defp same_name?(bill, transaction) do
    own_names = for name <- [bill.name, bill.detected_name], name, do: normalize_name(name)
    other_names = Enum.map(bill.other_names, &normalize_name/1)

    normalize_name(transaction.name) in (own_names ++ other_names) or
      (transaction.merchant_name != nil and
         normalize_name(transaction.merchant_name) in own_names)
  end

  defp candidate(due, transaction, today) do
    {first, last} = window(due, today)
    amount_score = amount_score(due, transaction)

    if amount_score && transaction.date in Date.range(first, last, 1) do
      payee = if due.bill.merchant_id, do: %{merchant: 0.4}, else: %{name: 0.35}
      days = max(Date.diff(last, first), 1)
      distance = min(days_from_due(due, transaction), days)

      signals =
        Map.merge(payee, %{
          amount: amount_score,
          date: Float.round(0.2 - distance / days * 0.15, 4),
          account: 0.1
        })

      confidence = signals |> Map.values() |> Enum.sum() |> Float.round(4)
      [%{due: due, transaction: transaction, confidence: confidence, signals: signals}]
    else
      []
    end
  end

  # Each side stays under half the time between two due dates, so that two due
  # dates of one bill can't both claim a payment. An overdue one waits until today.
  defp window(due, today) do
    limit = max(div(BillSchedule.days_between(due.bill.schedule) - 1, 2), 1)
    last = Date.add(due.due_on, min(due.bill.days_late, limit))

    {Date.add(due.due_on, -min(due.bill.days_early, limit)),
     if(overdue?(due, today), do: Enum.max([last, today], Date), else: last)}
  end

  defp amount_score(due, transaction) do
    difference = transaction.amount |> Decimal.abs() |> Decimal.sub(due.expected) |> Decimal.abs()
    allowed = Decimal.mult(due.expected, tolerance(due.bill))

    cond do
      Decimal.compare(difference, "0.01") == :lt ->
        0.3

      Decimal.compare(difference, allowed) == :gt ->
        nil

      true ->
        Float.round(0.25 - Decimal.to_float(Decimal.div(difference, allowed)) * 0.1, 4)
    end
  end

  defp state(candidate, candidates) do
    clearly_best =
      not Enum.any?(candidates, fn other ->
        other.transaction.id == candidate.transaction.id and other.due.id != candidate.due.id and
          candidate.confidence - other.confidence < @clearly_better_by
      end)

    cond do
      candidate.confidence >= @link_from and clearly_best and not candidate.transaction.pending ->
        "confirmed"

      candidate.confidence >= @suggest_from and Decimal.positive?(candidate.due.bill.amount) ->
        "suggested"

      true ->
        nil
    end
  end

  defp conflicts?(match, candidate) do
    match.due.id == candidate.due.id or
      match.transaction.id in [candidate.transaction.id, candidate.transaction.parent_id] or
      match.transaction.parent_id == candidate.transaction.id
  end

  defp days_from_due(due, transaction), do: abs(Date.diff(transaction.date, due.due_on))
end
