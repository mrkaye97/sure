defmodule Sure.MarketPrices do
  @moduledoc """
  Fetches daily closing prices from Yahoo Finance for every security the family
  holds or held. Only days with a quote are saved. `Sure.HoldingCalculation` uses
  the last known price for the others.
  """

  alias Sure.{AccountHistory, Repo}

  require Logger

  @days_before_first_needed 7
  @days_before_asking_again_about_unknown_tickers 30
  @seconds_between_requests 0.5
  @minutes_between_updates 60
  # In New York. Funds publish their price hours after the market closes.
  @market_opens "09:30"
  @closing_prices_are_out "20:00"

  def update(today) do
    for security <- securities_to_update(today) do
      case fetch(security.ticker, security.fetch_from, today) do
        {:ok, quotes} ->
          store(security, quotes, today)

        {:error, :unknown_ticker} ->
          mark_unknown(security.id)

        {:error, reason} ->
          Logger.warning("No new prices for #{security.ticker}: #{reason}")
      end
    end

    :ok
  end

  # Prices are fetched again from the last quote on, because a quote saved while
  # the market was open isn't the closing price.
  defp securities_to_update(today) do
    Repo.rows!(
      """
      with positions as (
        select tr.security_id, min(e.date) as needed_from,
               case when sum(tr.qty) <> 0 then $1 else max(e.date) end as needed_until
        from entries e
        join trades tr on tr.id = e.entryable_id and e.entryable_type = 'Trade'
        group by e.account_id, tr.security_id
        union all
        select h.security_id, (select min(e.date) from entries e where e.account_id = h.account_id),
               case when bool_or(h.date = latest.date and h.qty <> 0) then $1 else max(h.date) end
        from holdings h
        join (
          select account_id, max(date) as date from holdings
          where account_provider_id is not null group by account_id
        ) latest on latest.account_id = h.account_id
        where h.account_provider_id is not null
        group by h.account_id, h.security_id
      ),
      needed as (
        select security_id, min(needed_from) - $2::int as needed_from, max(needed_until) as needed_until
        from positions group by security_id
      ),
      known as (
        select security_id, min(date) as first_date,
               max(date) filter (where not carried_forward and not provisional) as last_quote_date
        from security_prices group by security_id
      ),
      clock as (
        select ny.now,
               ny.now::time between '#{@market_opens}' and '#{@closing_prices_are_out}'
                 and extract(isodow from ny.now) < 6 as prices_are_moving,
               last_day.date - greatest(extract(isodow from last_day.date)::int - 5, 0) as last_market_day
        from (select now() at time zone 'America/New_York' as now) ny
        cross join (
          select (now() at time zone 'America/New_York' - time '#{@closing_prices_are_out}')::date as date
        ) last_day
      )
      select s.id::text, s.ticker, n.needed_from,
             case
               when k.last_quote_date is null
                 or k.first_date > n.needed_from + $2::int and s.first_provider_price_on is null
                 then n.needed_from
               else k.last_quote_date
             end as fetch_from
      from needed n
      join securities s on s.id = n.security_id
      cross join clock
      left join known k on k.security_id = s.id
      where (not s.offline or s.failed_fetch_at is null or s.failed_fetch_at < now() - $3::int * interval '1 day')
        and (n.needed_until = $1 or k.last_quote_date is null)
        and (
          s.prices_fetched_at is null
          or s.prices_fetched_at < now() - interval '#{@minutes_between_updates} minutes'
            and (
              clock.prices_are_moving
              or k.last_quote_date is null
              or k.first_date > n.needed_from + $2::int and s.first_provider_price_on is null
              or k.last_quote_date < clock.last_market_day
              or s.prices_fetched_at at time zone 'UTC' at time zone 'America/New_York'
                   < clock.last_market_day + time '#{@closing_prices_are_out}'
            )
        )
      order by s.ticker
      """,
      [today, @days_before_first_needed, @days_before_asking_again_about_unknown_tickers]
    )
  end

  @doc "Closing prices and stock splits from `from` until `until`."
  def fetch(ticker, from, until) do
    options = Application.fetch_env!(:sure, :market_prices)
    Process.sleep(round(@seconds_between_requests * 1000))

    request =
      Req.new(
        base_url: "https://query1.finance.yahoo.com",
        headers: [{"user-agent", "Mozilla/5.0"}],
        params: [
          interval: "1d",
          events: "split",
          period1: unix_time(from),
          period2: unix_time(Date.add(until, 1))
        ]
      )

    path = "/v8/finance/chart/" <> URI.encode(ticker, &URI.char_unreserved?/1)

    case request |> Req.merge(options[:request] || []) |> Req.get(url: path) do
      {:ok, %{status: 200, body: %{"chart" => %{"result" => [chart]}}}} -> read_chart(chart)
      {:ok, %{status: 404}} -> {:error, :unknown_ticker}
      {:ok, %{status: status}} -> {:error, "HTTP #{status}"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp read_chart(%{"meta" => %{"currency" => "USD"} = meta} = chart) do
    date = &((&1 + (meta["gmtoffset"] || 0)) |> DateTime.from_unix!() |> DateTime.to_date())
    closes = get_in(chart, ["indicators", "quote", Access.at(0), "close"]) || []

    prices =
      for {timestamp, close} when is_number(close) and close > 0 <-
            Enum.zip(chart["timestamp"] || [], closes),
          into: %{},
          do: {date.(timestamp), close |> Kernel./(1) |> Decimal.from_float() |> Decimal.round(4)}

    splits =
      for {_, split} <- get_in(chart, ["events", "splits"]) || %{} do
        %{
          date: date.(split["date"]),
          numerator: round(split["numerator"]),
          denominator: round(split["denominator"])
        }
      end

    {:ok, %{prices: prices, splits: splits, name: meta["longName"]}}
  end

  defp read_chart(%{"meta" => %{"currency" => currency}}), do: {:error, "quoted in #{currency}"}

  defp store(security, quotes, today) do
    if new_splits?(security.id, quotes.splits) and security.fetch_from != security.needed_from do
      # Yahoo restates all earlier prices after a split, so they're replaced.
      case fetch(security.ticker, security.needed_from, today) do
        {:ok, all_quotes} ->
          store_quotes(security, all_quotes, _replace_all = true)

        {:error, reason} ->
          Logger.warning("No prices after a split of #{security.ticker}: #{reason}")
      end
    else
      store_quotes(security, quotes, false)
    end
  end

  defp new_splits?(security_id, splits) do
    known =
      Repo.rows!("select ex_date from security_splits where security_id = $1::text::uuid", [
        security_id
      ])

    Enum.any?(splits, fn split -> split.date not in Enum.map(known, & &1.ex_date) end)
  end

  defp store_quotes(security, quotes, replace_all) do
    {dates, prices} = Enum.unzip(quotes.prices)

    Repo.transact(fn ->
      if replace_all do
        Repo.query!("delete from security_prices where security_id = $1::text::uuid", [
          security.id
        ])
      end

      changed_prices =
        Repo.rows!(
          """
          insert into security_prices (security_id, date, price, currency, created_at, updated_at)
          select $1::text::uuid, date, price, 'USD', now(), now()
          from unnest($2::date[], $3::numeric[]) as row (date, price)
          on conflict (security_id, date, currency) do update
          set price = excluded.price, provisional = false, carried_forward = false, updated_at = now()
          where security_prices.price <> excluded.price
             or security_prices.provisional or security_prices.carried_forward
          returning date
          """,
          [security.id, dates, prices]
        )

      new_splits =
        for split <- quotes.splits do
          Repo.query!(
            """
            insert into security_splits (
              security_id, ex_date, numerator, denominator, source, created_at, updated_at
            )
            values ($1::text::uuid, $2, $3, $4, 'yahoo_finance', now(), now())
            on conflict (security_id, ex_date) do nothing
            """,
            [security.id, split.date, split.numerator, split.denominator]
          ).num_rows
        end

      cond do
        replace_all or Enum.sum(new_splits) > 0 ->
          mark_accounts_as_changed(security.id, security.needed_from)

        changed_prices != [] ->
          first_date = changed_prices |> Enum.map(& &1.date) |> Enum.min(Date)
          mark_accounts_as_changed(security.id, first_date)

        true ->
          :ok
      end

      # Remembers that there is nothing before this date, so it isn't asked for again.
      Repo.query!(
        """
        update securities
        set offline = false, offline_reason = null, failed_fetch_at = null,
            name = coalesce(name, $2),
            prices_fetched_at = now(),
            first_provider_price_on = case when $3 then $4 else first_provider_price_on end,
            updated_at = now()
        where id = $1::text::uuid
        """,
        [
          security.id,
          quotes.name,
          security.fetch_from == security.needed_from and dates != [],
          Enum.min(dates, Date, fn -> nil end)
        ]
      )

      {:ok, nil}
    end)
  end

  defp mark_accounts_as_changed(security_id, date) do
    for %{id: account_id} <-
          Repo.rows!(
            """
            select account_id::text as id from holdings where security_id = $1::text::uuid
            union
            select e.account_id::text from trades tr
            join entries e on e.entryable_id = tr.id and e.entryable_type = 'Trade'
            where tr.security_id = $1::text::uuid
            """,
            [security_id]
          ) do
      AccountHistory.changed_on(account_id, date)
    end
  end

  defp mark_unknown(security_id) do
    Repo.query!(
      "update securities set offline = true, failed_fetch_at = now(), updated_at = now() where id = $1::text::uuid",
      [security_id]
    )
  end

  defp unix_time(date), do: date |> DateTime.new!(~T[00:00:00]) |> DateTime.to_unix()
end
