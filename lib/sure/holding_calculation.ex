defmodule Sure.HoldingCalculation do
  @moduledoc """
  Works out what an account held on every day from its trades, the holdings its
  bank reported and market prices.

  The bank's latest report gives today's quantities. Earlier quantities come from
  undoing trades day by day, because banks don't send the trades from before an
  account was linked. An account entered by hand has only its trades.
  """

  @zero Decimal.new(0)
  @internal_movements ["Transfer", "Sweep In", "Sweep Out", "Exchange"]

  @doc """
  Returns one holding per security and day, from `first_date` on.

  `trades` must be in the order they happened. `bank_holdings` must be ordered by
  date. `market_prices` maps `{security_id, date}` to a price in today's shares,
  the way price providers publish them. `splits` maps a security to its stock
  splits: a 2-for-1 split has the numerator 2 and the denominator 1. Trades, bank
  holdings and prices from before `first_date` count towards the days after it.
  """
  def daily_holdings(first_date, today, trades, bank_holdings, market_prices, splits \\ %{}) do
    trades_by_security =
      trades |> Enum.map(&in_todays_shares(&1, splits)) |> Enum.group_by(& &1.security_id)

    bank_holdings_in_todays_shares = Enum.map(bank_holdings, &in_todays_shares(&1, splits))
    bank_holdings_by_security = Enum.group_by(bank_holdings_in_todays_shares, & &1.security_id)
    latest_bank_holdings = latest_bank_holdings(bank_holdings_in_todays_shares)

    market_prices_before = latest_prices_before(first_date, market_prices)
    security_ids = Enum.uniq(Map.keys(trades_by_security) ++ Map.keys(latest_bank_holdings))

    calculated =
      for security_id <- security_ids,
          security_trades = Map.get(trades_by_security, security_id, []),
          security_bank_holdings = Map.get(bank_holdings_by_security, security_id, []),
          quantity_today =
            quantity_today(security_id, latest_bank_holdings, security_trades, today),
          days = Date.range(first_date, today),
          prices = prices_by_date(security_trades, security_bank_holdings),
          price_on = &(market_prices[{security_id, &1}] || prices[&1]),
          holding <-
            holdings_of_security(
              days,
              quantity_today,
              security_trades,
              price_on,
              price_before(first_date, prices, market_prices_before[security_id])
            ),
          into: %{} do
        {{security_id, holding.date}, Map.put(holding, :security_id, security_id)}
      end

    reported =
      for holding <- bank_holdings_in_todays_shares,
          not Date.before?(holding.date, first_date),
          into: %{} do
        {{holding.security_id, holding.date},
         Map.take(holding, [:security_id, :date, :quantity, :price, :amount])}
      end

    calculated
    |> Map.merge(reported)
    |> Map.values()
    |> Enum.group_by(& &1.security_id)
    |> Enum.flat_map(fn {security_id, holdings} ->
      put_average_costs(
        Enum.sort_by(holdings, & &1.date, Date),
        Map.get(trades_by_security, security_id, []),
        Map.get(bank_holdings_by_security, security_id, [])
      )
    end)
    |> Enum.map(&in_shares_of_that_day(&1, splits))
  end

  # A split changes the number of shares and the price per share, not the value.
  # Everything is calculated in today's shares so quantities can be added up.
  defp in_todays_shares(row, splits) do
    {numerator, denominator} = later_splits(row, splits)
    scale_shares(row, numerator, denominator)
  end

  defp in_shares_of_that_day(holding, splits) do
    {numerator, denominator} = later_splits(holding, splits)
    holding = scale_shares(holding, denominator, numerator)

    %{
      holding
      | price: Decimal.round(holding.price, 4),
        average_cost: holding.average_cost && Decimal.round(holding.average_cost, 4)
    }
  end

  defp later_splits(row, splits) do
    for split <- Map.get(splits, row.security_id, []),
        Date.after?(split.date, row.date),
        reduce: {1, 1} do
      {numerator, denominator} -> {numerator * split.numerator, denominator * split.denominator}
    end
  end

  defp scale_shares(row, same, same), do: row

  defp scale_shares(row, numerator, denominator) do
    row
    |> Map.update!(:quantity, &multiply(&1, numerator, denominator))
    |> Map.update!(:price, &multiply(&1, denominator, numerator))
    |> Map.replace_lazy(:average_cost, &(&1 && multiply(&1, denominator, numerator)))
  end

  defp multiply(decimal, numerator, denominator),
    do: decimal |> Decimal.mult(numerator) |> Decimal.div(denominator)

  defp latest_bank_holdings([]), do: %{}

  defp latest_bank_holdings(bank_holdings) do
    latest_date = List.last(bank_holdings).date

    for holding <- bank_holdings,
        holding.date == latest_date,
        into: %{},
        do: {holding.security_id, holding.quantity}
  end

  # Without any bank report, the trades are the whole position.
  defp quantity_today(_security_id, latest_bank_holdings, trades, today)
       when latest_bank_holdings == %{} do
    sum(for trade <- trades, not Date.after?(trade.date, today), do: trade.quantity)
  end

  defp quantity_today(security_id, latest_bank_holdings, _trades, _today) do
    Map.get(latest_bank_holdings, security_id, @zero)
  end

  defp prices_by_date(trades, bank_holdings) do
    bank_prices = for h <- bank_holdings, not zero?(h.quantity), into: %{}, do: {h.date, h.price}

    trade_prices =
      for trade <- Enum.reverse(trades),
          not zero?(trade.quantity) and Decimal.positive?(trade.price),
          into: %{},
          do: {trade.date, trade.price}

    Map.merge(bank_prices, trade_prices)
  end

  defp latest_prices_before(first_date, market_prices) do
    for {{security_id, date}, price} <- market_prices,
        Date.before?(date, first_date),
        reduce: %{} do
      latest ->
        Map.update(latest, security_id, {date, price}, &later_price(&1, {date, price}))
    end
  end

  defp price_before(first_date, prices, market_price) do
    latest =
      for {date, price} <- prices, Date.before?(date, first_date), reduce: market_price do
        nil -> {date, price}
        latest -> later_price(latest, {date, price})
      end

    if latest, do: elem(latest, 1)
  end

  defp later_price({date, _} = price, {other_date, _} = other_price),
    do: if(Date.after?(other_date, date), do: other_price, else: price)

  # Days before the first known price are left out. A day without a price uses the
  # last known one.
  defp holdings_of_security(days, quantity_today, trades, price_on, price_before) do
    traded_by_date = Enum.group_by(trades, & &1.date, & &1.quantity)

    {quantities_newest_first, _} =
      Enum.map_reduce(Enum.reverse(days), quantity_today, fn date, quantity ->
        {{date, quantity}, Decimal.sub(quantity, sum(Map.get(traded_by_date, date, [])))}
      end)

    {holdings, _} =
      quantities_newest_first
      |> Enum.reverse()
      |> Enum.flat_map_reduce(price_before, fn {date, quantity}, last_price ->
        case price_on.(date) || last_price do
          nil ->
            {[], nil}

          price ->
            {[
               %{
                 date: date,
                 quantity: quantity,
                 price: price,
                 amount: quantity |> Decimal.mult(price) |> Decimal.round(4)
               }
             ], price}
        end
      end)

    holdings
  end

  # The bank's figure applies from the day it was first reported. Before that, the
  # average comes from the trades.
  defp put_average_costs(holdings, trades, bank_holdings) do
    bank_costs = for h <- bank_holdings, h.average_cost, do: {h.date, h.average_cost}
    trade_costs = average_costs_from_trades(trades)

    {holdings, _} =
      Enum.map_reduce(holdings, {bank_costs, nil, trade_costs, nil}, fn holding, state ->
        {bank_costs, bank_cost, trade_costs, trade_cost} = state
        {bank_costs, bank_cost} = latest_on(bank_costs, bank_cost, holding.date)
        {trade_costs, trade_cost} = latest_on(trade_costs, trade_cost, holding.date)

        {Map.put(holding, :average_cost, bank_cost || trade_cost),
         {bank_costs, bank_cost, trade_costs, trade_cost}}
      end)

    holdings
  end

  defp latest_on([{change_date, value} | later] = changes, current, date) do
    if Date.after?(change_date, date), do: {changes, current}, else: latest_on(later, value, date)
  end

  defp latest_on([], current, _date), do: {[], current}

  # Selling keeps the average the same. Shares moved in from another account have
  # no known cost, which makes the average unknown until everything is sold.
  defp average_costs_from_trades(trades) do
    {costs, _} =
      Enum.map_reduce(trades, {@zero, @zero}, fn trade, {quantity, average} ->
        new_quantity = Decimal.add(quantity, trade.quantity)

        new_average =
          cond do
            not Decimal.positive?(new_quantity) -> @zero
            Decimal.negative?(trade.quantity) -> average
            average == :unknown or trade.label in @internal_movements -> :unknown
            true -> average_after_purchase(quantity, average, trade, new_quantity)
          end

        known_average =
          if Decimal.positive?(new_quantity) and new_average != :unknown, do: new_average

        {{trade.date, known_average}, {Decimal.max(new_quantity, @zero), new_average}}
      end)

    costs
  end

  defp average_after_purchase(quantity, average, trade, new_quantity) do
    quantity
    |> Decimal.mult(average)
    |> Decimal.add(Decimal.mult(trade.quantity, trade.price))
    |> Decimal.add(trade.fee)
    |> Decimal.div(new_quantity)
  end

  defp sum(decimals), do: Enum.reduce(decimals, @zero, &Decimal.add/2)
  defp zero?(decimal), do: Decimal.equal?(decimal, @zero)
end
