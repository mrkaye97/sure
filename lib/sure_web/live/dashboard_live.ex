defmodule SureWeb.DashboardLive do
  use SureWeb, :live_view

  import SureWeb.LineChart

  alias Sure.{Accounts, BalanceHistory, Spending, Today}
  alias Sure.Transactions.Filters
  alias SureWeb.Period

  def handle_params(params, _uri, socket) do
    today = Today.date()
    period = Period.key(params)
    month = month_from_params(params, today)
    month_end = Enum.min([Date.end_of_month(month), today], Date)
    previous_month = Date.shift(month, month: -1)
    accounts = Accounts.list_open_accounts()

    {:noreply,
     assign(socket,
       page_title: "Dashboard",
       period: period,
       month: month,
       month_end: month_end,
       previous_month: previous_month,
       is_current_month: month_end == today,
       accounts: accounts,
       net_worth: Accounts.net_worth(accounts),
       net_worth_history: BalanceHistory.net_worth(Period.first_date(period, today), today),
       spending: Spending.cumulative_daily_spending(month, month_end),
       previous_spending:
         Spending.cumulative_daily_spending(previous_month, Date.end_of_month(previous_month)),
       categories: Spending.net_spending_by_category(month, month_end),
       months: Spending.monthly_income_and_expenses(Date.shift(month, month: -5), month_end)
     )}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:dashboard}>
      <section>
        <header class="flex flex-wrap items-end justify-between gap-x-6 gap-y-2">
          <div>
            <h1 class="text-muted">Net worth</h1>
            <p class="text-2xl font-semibold">
              {money(@net_worth)}
              <span class="ml-2 text-sm font-normal text-muted">{signed_money(
                change(@net_worth_history)
              )} in this period</span>
            </p>
          </div>
          <.period_links selected={@period} path_for={&dashboard_path(&1, @month)} />
        </header>
        <.line_chart
          id="net-worth-chart"
          label="Net worth over time"
          class="mt-3 h-44"
          lines={[%{points: Enum.map(@net_worth_history, &balance_point/1), class: "stroke-accent"}]}
        />
      </section>

      <div class="mt-5 grid gap-x-10 gap-y-7 lg:grid-cols-2">
        <.section title="Accounts">
          <table class="w-full">
            <tbody :for={{type, accounts} <- accounts_by_type(@accounts)}>
              <tr class="text-muted">
                <th class="pt-2 text-left font-normal">{account_type(type)}</th>
                <td class="pt-2 text-right">{money(total(accounts, :balance))}</td>
              </tr>
              <tr :for={account <- accounts} class="border-t border-line">
                <td class="py-1">
                  <.link navigate={~p"/accounts/#{account.id}"} class="hover:underline">{account.name}</.link>
                </td>
                <td class="py-1 text-right">{money(account.balance)}</td>
              </tr>
            </tbody>
          </table>
        </.section>

        <div class="space-y-7">
          <.section title={"Spending in #{month(@month)}"}>
            <:actions>
              <nav aria-label="Month" class="flex gap-3">
                <.link patch={dashboard_path(@period, @previous_month)} aria-label="Previous month">←</.link>
                <.link
                  :if={!@is_current_month}
                  patch={dashboard_path(@period, Date.shift(@month, month: 1))}
                  aria-label="Next month"
                >→</.link>
              </nav>
            </:actions>
            <p>
              <span class="text-lg font-semibold">{money(List.last(@spending).total)}</span>
              <span class="ml-2 text-muted">{comparison(
                @spending,
                @previous_spending,
                @previous_month
              )}</span>
            </p>
            <.line_chart
              id="spending-chart"
              label={"Total spent by day in #{month(@month)}, compared with #{month(@previous_month)}"}
              class="mt-2 h-28"
              includes_zero
              lines={[
                %{points: Enum.map(@spending, &spending_point/1), class: "stroke-accent"},
                %{points: Enum.map(@previous_spending, &spending_point/1), class: "stroke-faint"}
              ]}
            />
          </.section>

          <.section title={"Categories in #{month(@month)}"}>
            <p :if={@categories == []} class="py-3 text-muted">No spending this month.</p>
            <table class="w-full">
              <tr :for={category <- @categories} class="border-t border-line first:border-t-0">
                <td class="py-1">
                  <.link
                    navigate={category_path(category, @month, @month_end)}
                    class="hover:underline"
                  >
                    <.category name={category.name} color={category.color} />
                  </.link>
                </td>
                <td class="w-1/3 py-1">
                  <div
                    class="h-1.5 rounded-sm"
                    style={"background: #{category.color}; width: #{share(category.total, hd(@categories).total)}%"}
                  >
                  </div>
                </td>
                <td class="w-16 py-1 text-right text-muted">
                  {percent(category.total, total(@categories, :total))}
                </td>
                <td class="w-28 py-1 text-right">{money(category.total)}</td>
              </tr>
            </table>
          </.section>
        </div>

        <.section title="Income and expenses" class="lg:col-span-2">
          <table class="w-full">
            <thead>
              <tr class="text-muted">
                <th class="text-left font-normal">Month</th>
                <th class="hidden w-1/3 sm:table-cell"><span class="sr-only">Comparison</span></th>
                <th class="text-right font-normal">Income</th>
                <th class="text-right font-normal">Expenses</th>
                <th class="text-right font-normal">Net</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- Enum.reverse(@months)} class="border-t border-line">
                <td class="py-1">{month(row.month)}</td>
                <td class="hidden py-1 sm:table-cell" aria-hidden="true">
                  <div
                    class="h-1 rounded-sm bg-positive"
                    style={"width: #{share(row.income, largest_monthly_amount(@months))}%"}
                  >
                  </div>
                  <div
                    class="mt-0.5 h-1 rounded-sm bg-faint"
                    style={"width: #{share(row.expenses, largest_monthly_amount(@months))}%"}
                  >
                  </div>
                </td>
                <td class="py-1 text-right">{money(row.income)}</td>
                <td class="py-1 text-right">{money(row.expenses)}</td>
                <td class="py-1 text-right">{signed_money(Decimal.sub(row.income, row.expenses))}</td>
              </tr>
            </tbody>
          </table>
        </.section>
      </div>
    </Layouts.app>
    """
  end

  defp month_from_params(params, today) do
    with month when is_binary(month) <- params["month"],
         {:ok, date} <- Date.from_iso8601(month <> "-01"),
         false <- Date.after?(date, today) do
      date
    else
      _ -> Date.beginning_of_month(today)
    end
  end

  defp dashboard_path(period, month) do
    ~p"/?#{%{period: period, month: Calendar.strftime(month, "%Y-%m")}}"
  end

  defp category_path(category, from, to) do
    category_id = category.category_id || "uncategorized"
    filters = %Filters{category_id: category_id, from: from, to: to}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end

  defp accounts_by_type(accounts),
    do: Enum.chunk_by(accounts, & &1.type) |> Enum.map(&{hd(&1).type, &1})

  defp total(rows, field),
    do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(Map.fetch!(&1, field), &2))

  defp change(history), do: Decimal.sub(List.last(history).value, hd(history).value)

  defp balance_point(%{date: date, value: value}),
    do: %{label: short_date(date), value: value, text: money(value)}

  defp spending_point(%{date: date, total: total}),
    do: %{label: short_date(date), value: total, text: money(total)}

  defp comparison(spending, previous_spending, previous_month) do
    same_day = Enum.at(previous_spending, length(spending) - 1) || List.last(previous_spending)
    difference = Decimal.sub(List.last(spending).total, same_day.total)
    direction = if Decimal.negative?(difference), do: "less", else: "more"

    "#{money(Decimal.abs(difference))} #{direction} than by the same day in #{Calendar.strftime(previous_month, "%B")}"
  end

  defp largest_monthly_amount(months) do
    months |> Enum.flat_map(&[&1.income, &1.expenses]) |> Enum.reduce(&Decimal.max/2)
  end

  defp share(_amount, %Decimal{coef: 0}), do: 0

  defp share(amount, largest),
    do: amount |> Decimal.div(largest) |> Decimal.mult(100) |> Decimal.round(1)
end
