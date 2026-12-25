defmodule Sure.BillDetection do
  @moduledoc "Finds charges and deposits that come back every month on about the same day."

  @tolerance Decimal.new("0.075")
  @days_apart 2

  @doc """
  Payments of about the same amount, to the same merchant or under the same name,
  that came at least three times and last within 45 days. Different amounts to one
  merchant are different bills.
  """
  def monthly_payments(transactions, today) do
    for {{merchant_id, name, account_id}, group} <- Enum.group_by(transactions, &payee/1),
        payments <- group_by_amount(group),
        length(payments) >= 3,
        last = Enum.max_by(payments, & &1.date, Date),
        Date.diff(today, last.date) <= 45,
        day = usual_day(payments),
        Enum.all?(payments, &(days_apart(&1.date.day, day) <= @days_apart)) do
      %{
        merchant_id: merchant_id,
        merchant_name: last.merchant_name,
        name: name,
        account_id: account_id,
        account_type: last.account_type,
        amount: last.amount,
        average: average(payments),
        same_amount: Enum.all?(payments, &Decimal.equal?(&1.amount, last.amount)),
        day: day,
        last_date: last.date,
        count: length(payments),
        category_id: most_common(for %{category_id: id} when id != nil <- payments, do: id)
      }
    end
  end

  @doc "The bill a monthly payment belongs to: the one closest in amount for the same payee and account."
  def matching_bill(payment, bills) do
    bills
    |> Enum.filter(fn bill ->
      {bill.merchant_id, if(bill.merchant_id == nil, do: bill.detected_name || bill.name),
       bill.account_id} == {payment.merchant_id, payment.name, payment.account_id} and
        close?(payment.average, bill.amount)
    end)
    |> Enum.min_by(&difference(&1.amount, payment.average), Decimal, fn -> nil end)
  end

  defp payee(%{merchant_id: nil} = transaction),
    do: {nil, transaction.name, transaction.account_id}

  defp payee(transaction), do: {transaction.merchant_id, nil, transaction.account_id}

  # Comparing with the group's average instead of the previous amount keeps many
  # small steps from joining prices that are far apart.
  defp group_by_amount(transactions) do
    transactions
    |> Enum.sort_by(& &1.amount, Decimal)
    |> Enum.chunk_while(
      [],
      fn transaction, group ->
        if group == [] or close?(average(group), transaction.amount),
          do: {:cont, [transaction | group]},
          else: {:cont, group, [transaction]}
      end,
      &{:cont, &1, []}
    )
  end

  defp close?(reference, amount) do
    limit = reference |> Decimal.abs() |> Decimal.mult(@tolerance)
    Decimal.compare(difference(amount, reference), limit) != :gt
  end

  defp difference(a, b), do: a |> Decimal.sub(b) |> Decimal.abs()

  defp average(transactions) do
    transactions
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.amount, &2))
    |> Decimal.div(length(transactions))
  end

  # Days 30, 31 and 1 are neighbours, so the days are first shifted to where
  # they lie closest together. The middle one is the usual day.
  defp usual_day(payments) do
    days = Enum.map(payments, &(&1.date.day - 1))

    {shift, shifted} =
      0..30
      |> Enum.map(fn shift ->
        {shift, days |> Enum.map(&Integer.mod(&1 - shift, 31)) |> Enum.sort()}
      end)
      |> Enum.min_by(fn {_, shifted} -> List.last(shifted) - hd(shifted) end)

    middle = div(length(shifted), 2)

    median =
      if rem(length(shifted), 2) == 1,
        do: Enum.at(shifted, middle),
        else: round((Enum.at(shifted, middle - 1) + Enum.at(shifted, middle)) / 2)

    Integer.mod(median + shift, 31) + 1
  end

  defp days_apart(day, other_day) do
    apart = abs(day - other_day)
    min(apart, 31 - apart)
  end

  defp most_common([]), do: nil

  defp most_common(values),
    do: values |> Enum.frequencies() |> Enum.max_by(&elem(&1, 1)) |> elem(0)
end
