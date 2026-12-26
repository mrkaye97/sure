defmodule SureWeb.DashboardLive do
  use SureWeb, :live_view

  import SureWeb.{CategoryIcon, LineChart}

  alias Sure.{
    Accounts,
    BalanceHistory,
    Budgets,
    Categories,
    Spending,
    Today,
    TransactionEditing,
    Transactions
  }

  alias Sure.Transactions.Filters
  alias SureWeb.Period

  @review_limit 6
  @recent_limit 8

  def handle_params(params, _uri, socket) do
    today = Today.date()
    month = month_from_params(params, today)

    {:noreply,
     socket
     |> assign(
       page_title: "Dashboard",
       today: today,
       period: Period.key(params),
       month: month,
       month_end: Enum.min([Date.end_of_month(month), today], Date),
       previous_month: Date.shift(month, month: -1),
       is_current_month: month == Date.beginning_of_month(today),
       shows_all_to_review: false,
       chosen_category_ids: %{}
     )
     |> load()}
  end

  def handle_event("create_budget", _params, socket) do
    Budgets.create(socket.assigns.month)
    {:noreply, load(socket)}
  end

  def handle_event("show_all_to_review", _params, socket) do
    {:noreply, assign(socket, shows_all_to_review: true)}
  end

  def handle_event("choose_categories", %{"category_ids" => category_ids}, socket) do
    {:noreply, assign(socket, chosen_category_ids: category_ids)}
  end

  def handle_event("confirm_categories", %{"category_ids" => category_ids} = params, socket) do
    confirmed =
      case params do
        %{"transaction_id" => transaction_id} -> Map.take(category_ids, [transaction_id])
        _ -> category_ids
      end

    confirmed
    |> Enum.reject(fn {_transaction_id, category_id} -> category_id == "" end)
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.each(fn {category_id, transaction_ids} ->
      TransactionEditing.set_category(transaction_ids, category_id)
    end)

    {:noreply, socket |> assign(chosen_category_ids: category_ids) |> load()}
  end

  defp load(socket) do
    %{today: today, period: period, month: month, month_end: month_end} = socket.assigns
    previous_month = socket.assigns.previous_month
    accounts = Accounts.list_open_accounts()
    categories = Categories.list()

    assign(socket,
      accounts: accounts,
      net_worth: Accounts.net_worth(accounts),
      net_worth_history: BalanceHistory.net_worth(Period.first_date(period, today), today),
      spending: Spending.cumulative_daily_spending(month, month_end),
      previous_spending:
        Spending.cumulative_daily_spending(previous_month, Date.end_of_month(previous_month)),
      pending: Spending.pending_spending(month, month_end),
      budget: Budgets.get(month),
      months: Spending.monthly_income_and_expenses(Date.shift(month, month: -5), month_end),
      categories: categories,
      categories_by_id: Map.new(categories, &{&1.id, &1}),
      to_review: Spending.list_transactions_to_review(month, month_end),
      recent: Transactions.list(%Filters{from: month, to: month_end}, @recent_limit, 0)
    )
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:dashboard}>
      <header class="mb-4 flex items-center gap-3">
        <h1 class="text-2xl font-bold">{month(@month)}</h1>
        <nav aria-label="Month" class="flex gap-1">
          <.link
            patch={dashboard_path(@period, @previous_month)}
            aria-label="Previous month"
            class="rounded-md bg-line px-2.5 py-1"
          >←</.link>
          <.link
            :if={!@is_current_month}
            patch={dashboard_path(@period, Date.shift(@month, month: 1))}
            aria-label="Next month"
            class="rounded-md bg-line px-2.5 py-1"
          >→</.link>
        </nav>
      </header>

      <div class="grid gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
        <div class="space-y-9">
          <.month_spending
            month={@month}
            previous_month={@previous_month}
            days_left={@is_current_month && Date.diff(Date.end_of_month(@month), @today) + 1}
            spending={@spending}
            previous_spending={@previous_spending}
            pending={@pending}
            budget={@budget}
            income={List.last(@months).income}
          />
          <.budget budget={@budget} month={@month} />
        </div>
        <div class="space-y-9">
          <.review
            :if={@to_review != []}
            transactions={
              if(@shows_all_to_review, do: @to_review, else: Enum.take(@to_review, review_limit()))
            }
            all={@to_review}
            chosen_category_ids={@chosen_category_ids}
            categories={@categories}
            categories_by_id={@categories_by_id}
          />
          <.recent_transactions :if={@to_review == []} transactions={@recent} />
          <.income_and_expenses months={@months} />
        </div>
      </div>

      <div class="mt-12 grid gap-x-12 gap-y-9 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]">
        <section>
          <header class="flex flex-wrap items-end justify-between gap-2">
            <div>
              <h2 class="text-base font-semibold">Net worth</h2>
              <p class="text-2xl font-semibold">{money(@net_worth)}</p>
              <p class="text-muted">
                {signed_money(change(@net_worth_history))} since {short_date(
                  hd(@net_worth_history).date
                )}
              </p>
            </div>
            <.period_links selected={@period} path_for={&dashboard_path(&1, @month)} />
          </header>
          <.line_chart
            id="net-worth-chart"
            label="Net worth over time"
            class="mt-5 h-28"
            lines={[
              %{points: Enum.map(@net_worth_history, &balance_point/1), class: "text-investments"}
            ]}
          />
        </section>
        <section aria-label="Accounts" class="gap-x-10 sm:columns-2">
          <table
            :for={{type, accounts} <- accounts_by_type(@accounts)}
            class="mb-5 w-full break-inside-avoid"
          >
            <thead>
              <tr>
                <th class="pb-1 text-left font-semibold">
                  <span class={["mr-2 inline-block size-2.5 rounded-xs", account_type_color(type)]}></span>{account_type(
                    type
                  )}
                </th>
                <td class="pb-1 text-right font-semibold">
                  {money(total(accounts, &account_value/1))}
                </td>
              </tr>
            </thead>
            <tbody>
              <tr :for={account <- accounts}>
                <td class="py-1 pl-4.5">
                  <.link navigate={~p"/accounts/#{account.id}"} class="hover:underline">{account.name}</.link>
                </td>
                <td class="py-1 text-right text-muted">{money(account_value(account))}</td>
              </tr>
            </tbody>
          </table>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :month, Date, required: true
  attr :previous_month, Date, required: true
  attr :days_left, :any, required: true, doc: "false for a past month"
  attr :spending, :list, required: true
  attr :previous_spending, :list, required: true
  attr :pending, Decimal, required: true
  attr :budget, :map, required: true
  attr :income, Decimal, required: true

  defp month_spending(assigns) do
    spent = List.last(assigns.spending).total

    same_day =
      if assigns.days_left, do: Enum.at(assigns.previous_spending, length(assigns.spending) - 1)

    previously_spent = (same_day || List.last(assigns.previous_spending)).total
    budgeted = assigns.budget && total(assigns.budget.categories, & &1.available)

    assigns =
      assign(assigns,
        spent: spent,
        difference: Decimal.sub(spent, previously_spent),
        budgeted: budgeted,
        left: budgeted && Decimal.sub(budgeted, spent)
      )

    ~H"""
    <section>
      <dl class="mb-5 flex flex-wrap items-end gap-x-8 gap-y-4">
        <div>
          <dt class="text-muted">Spent</dt>
          <dd class="text-5xl font-semibold tracking-tight proportional-nums">{money(@spent)}</dd>
          <dd class="mt-1 text-muted">
            <span class={["font-semibold", Decimal.negative?(@difference) && "text-positive"]}>{money(
              Decimal.abs(@difference)
            )} {if Decimal.negative?(@difference), do: "less", else: "more"}</span>
            than {if @days_left, do: "by this day "}in {Calendar.strftime(@previous_month, "%B")}
          </dd>
        </div>
        <div :if={@budget}>
          <dt class="text-muted">Left in budget</dt>
          <dd class={["text-2xl font-semibold", Decimal.negative?(@left) && "text-negative"]}>
            {money(@left)}
          </dd>
          <dd class="text-muted">
            <span :if={@days_left}>{@days_left} {if @days_left == 1, do: "day", else: "days"} to go</span>
            <span :if={@days_left && Decimal.positive?(@pending)}> · {money(@pending)} pending</span>
            <span :if={!@days_left}>of {money(@budgeted)}</span>
          </dd>
        </div>
        <div>
          <dt class="text-muted">Income</dt>
          <dd class="text-2xl font-semibold">{money(@income)}</dd>
          <dd :if={@budget && @budget.expected_income} class="text-muted">
            of {money(@budget.expected_income)} expected
          </dd>
        </div>
      </dl>
      <ul class="flex flex-wrap justify-end gap-x-4 text-xs text-muted" aria-hidden="true">
        <li class="flex items-center gap-1.5">
          <span class="w-4 border-t-2 border-accent"></span>{Calendar.strftime(@month, "%B")}
        </li>
        <li class="flex items-center gap-1.5">
          <span class="w-4 border-t-2 border-faint"></span>{Calendar.strftime(@previous_month, "%B")}
        </li>
        <li :if={@budget} class="flex items-center gap-1.5">
          <span class="w-4 border-t border-dashed border-muted"></span>Budget {money(@budgeted)}
        </li>
      </ul>
      <.line_chart
        id="spending-chart"
        label={"Total spent by day in #{month(@month)}, compared with #{month(@previous_month)}"}
        class="h-60"
        includes_zero
        limit={@budgeted}
        x_labels={[{0, "1"}, {9, "10"}, {19, "20"}]}
        lines={[
          %{points: Enum.map(@spending, &spending_point/1), class: "text-accent"},
          %{points: Enum.map(@previous_spending, &spending_point/1), class: "text-faint"}
        ]}
      />
    </section>
    """
  end

  attr :budget, :map, required: true
  attr :month, Date, required: true

  defp budget(%{budget: nil} = assigns) do
    ~H"""
    <.section title="Budget">
      <p class="mb-3 text-muted">There is no budget for {month(@month)}.</p>
      <button type="button" phx-click="create_budget" class="button-primary">Copy the previous budget</button>
    </.section>
    """
  end

  defp budget(assigns) do
    assigns =
      assign(assigns,
        categories:
          assigns.budget.categories |> Enum.filter(&Budgets.used?/1) |> Enum.sort_by(&urgency/1)
      )

    ~H"""
    <.section title="Budget">
      <:actions>
        <.link
          navigate={~p"/budgets?#{%{month: month_param(@month)}}"}
          class="font-medium text-accent hover:underline"
        >Edit budget</.link>
      </:actions>
      <table class="w-full">
        <thead>
          <tr class="text-muted">
            <th class="pb-1 text-left font-normal">Category</th>
            <th class="pb-1 text-left font-normal">Used</th>
            <th class="pb-1 text-right font-normal">Spent</th>
            <th class="pb-1 text-right font-normal">Left</th>
            <th class="hidden pb-1 text-right font-normal sm:table-cell">Budget</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={category <- @categories}>
            <td class="py-1.5 pr-4">
              <.link
                navigate={category_path(category.id, @month)}
                class="flex items-center gap-2.5 font-medium hover:underline"
              >
                <.category_icon name={category.name} color={category.color} />{category.name}
              </.link>
            </td>
            <td class="w-1/4 pr-3 sm:pr-6"><.budget_bar category={category} /></td>
            <td class="text-right">{money(category.spent)}</td>
            <td class={[
              "pl-3 text-right font-semibold",
              Decimal.negative?(category.left) && "text-negative"
            ]}>
              {money(category.left)}
            </td>
            <td class="hidden pl-3 text-right text-muted sm:table-cell">
              {money(category.available)}
            </td>
          </tr>
          <tr :if={Decimal.positive?(@budget.uncategorized_spent)}>
            <td class="py-1.5 pr-4" colspan="2">
              <.link
                navigate={category_path("uncategorized", @month)}
                class="flex items-center gap-2.5 font-medium hover:underline"
              >
                <.category_icon />Uncategorized
              </.link>
            </td>
            <td class="text-right">{money(@budget.uncategorized_spent)}</td>
            <td></td>
            <td class="hidden sm:table-cell"></td>
          </tr>
        </tbody>
      </table>
    </.section>
    """
  end

  attr :category, :map, required: true

  defp budget_bar(assigns) do
    %{left: left, spent: spent, available: available} = assigns.category
    is_over = Decimal.negative?(left)

    assigns =
      assign(assigns,
        is_over: is_over,
        colored: if(is_over, do: share(available, spent), else: share(spent, available))
      )

    ~H"""
    <div
      class={["flex h-2 overflow-hidden rounded-full", @is_over && "bg-negative"]}
      style={!@is_over && "background: color-mix(in srgb, #{@category.color} 25%, var(--color-line))"}
    >
      <div style={"width: #{@colored}%; background: color-mix(in srgb, #{@category.color} 50%, var(--color-faint))"}>
      </div>
    </div>
    """
  end

  attr :transactions, :list, required: true, doc: "the ones on screen"
  attr :all, :list, required: true
  attr :chosen_category_ids, :map, required: true, doc: "by transaction id, not saved yet"
  attr :categories, :list, required: true
  attr :categories_by_id, :map, required: true

  defp review(assigns) do
    without_category = Enum.count(assigns.all, &(&1.category_id == nil))

    rows =
      for transaction <- assigns.transactions do
        category_id =
          Map.get(assigns.chosen_category_ids, transaction.id, transaction.category_id || "")

        Map.put(transaction, :chosen_category_id, category_id)
      end

    assigns =
      assign(assigns,
        rows: rows,
        confirmable_count: Enum.count(rows, &(&1.chosen_category_id != "")),
        without_category: without_category,
        categorized: length(assigns.all) - without_category
      )

    ~H"""
    <.section title="To review">
      <:actions><.all_transactions_link /></:actions>
      <p class="-mt-2 mb-2 text-muted">
        {[
          @without_category > 0 && "#{@without_category} without a category",
          @categorized > 0 && "#{@categorized} categorized automatically"
        ]
        |> Enum.filter(& &1)
        |> Enum.join(", ")}
      </p>
      <form id="review" phx-change="choose_categories" phx-submit="confirm_categories">
        <ul>
          <li :for={row <- @rows} id={"review-#{row.id}"} class="flex gap-3 py-2">
            <.category_icon {top_level_category(@categories_by_id, row.chosen_category_id)} />
            <div class="min-w-0 flex-1 space-y-1.5">
              <.transaction_summary transaction={row} />
              <div class="flex gap-2">
                <.category_select
                  name={"category_ids[#{row.id}]"}
                  label={"Category for #{row.name}"}
                  empty_label="Choose category"
                  categories={@categories}
                  selected={row.chosen_category_id}
                />
                <button
                  name="transaction_id"
                  value={row.id}
                  disabled={row.chosen_category_id == ""}
                  aria-label={"Confirm #{row.name}"}
                  class="cursor-pointer rounded-md bg-highlight px-3 font-medium text-accent disabled:cursor-default disabled:bg-line disabled:text-muted"
                >Confirm</button>
              </div>
            </div>
          </li>
        </ul>
        <button
          :if={length(@rows) < length(@all)}
          type="button"
          phx-click="show_all_to_review"
          class="w-full cursor-pointer py-1.5 font-medium text-accent hover:underline"
        >Show all {length(@all)}</button>
        <button :if={@confirmable_count > 1} class="button-primary mt-2 w-full">
          Confirm these {@confirmable_count} categories
        </button>
      </form>
    </.section>
    """
  end

  attr :transactions, :list, required: true

  defp recent_transactions(assigns) do
    ~H"""
    <.section title="Recent transactions">
      <:actions><.all_transactions_link /></:actions>
      <p class="-mt-2 mb-2 text-muted">Nothing left to review.</p>
      <ul>
        <li :for={transaction <- @transactions} class="flex items-center gap-3 py-2">
          <.category_icon name={transaction.category_name} color={transaction.category_color} />
          <div class="min-w-0 flex-1"><.transaction_summary transaction={transaction} /></div>
        </li>
      </ul>
    </.section>
    """
  end

  defp all_transactions_link(assigns) do
    ~H"""
    <.link navigate={~p"/transactions"} class="font-medium text-accent hover:underline">All transactions</.link>
    """
  end

  attr :transaction, :map, required: true

  defp transaction_summary(assigns) do
    ~H"""
    <div class="flex justify-between gap-3">
      <div class="min-w-0">
        <p class="truncate font-semibold" title={@transaction.name}>{@transaction.name}</p>
        <p class="truncate text-xs text-muted">
          {Calendar.strftime(@transaction.date, "%b %-d")} · {@transaction.account_name}
        </p>
      </div>
      <p class="font-semibold">
        {if Decimal.negative?(@transaction.amount),
          do: signed_money(Decimal.negate(@transaction.amount)),
          else: money(@transaction.amount)}
      </p>
    </div>
    """
  end

  attr :months, :list, required: true

  defp income_and_expenses(assigns) do
    assigns = assign(assigns, largest: largest_monthly_amount(assigns.months))

    ~H"""
    <.section title="Income and expenses">
      <:actions>
        <ul class="flex gap-4 text-xs text-muted" aria-hidden="true">
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-income"></span>Income
          </li>
          <li class="flex items-center gap-1.5">
            <span class="size-2.5 rounded-xs bg-expenses"></span>Expenses
          </li>
        </ul>
      </:actions>
      <ul class="grid grid-cols-6 gap-1 text-center">
        <li
          :for={row <- @months}
          title={"Income #{money(row.income)}, expenses #{money(row.expenses)}"}
        >
          <div class="flex h-28 items-end justify-center gap-0.5 border-b border-line">
            <div class="w-5 rounded-t bg-income" style={"height: #{share(row.income, @largest)}%"}>
            </div>
            <div class="w-5 rounded-t bg-expenses" style={"height: #{share(row.expenses, @largest)}%"}>
            </div>
          </div>
          <p class="mt-1">{Calendar.strftime(row.month, "%b")}</p>
          <p class="sr-only">Income {money(row.income)}, expenses {money(row.expenses)}, net</p>
          <p class="text-xs text-muted">{net(row)}</p>
        </li>
      </ul>
    </.section>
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

  defp review_limit, do: @review_limit

  defp month_param(month), do: Calendar.strftime(month, "%Y-%m")

  defp dashboard_path(period, month),
    do: ~p"/?#{%{period: period, month: month_param(month)}}"

  defp category_path(category_id, month) do
    filters = %Filters{category_id: category_id, from: month, to: Date.end_of_month(month)}
    ~p"/transactions?#{Filters.to_params(filters)}"
  end

  # Over budget first, then the ones closest to their limit. Nothing can be done
  # about a category that spent exactly its budget, such as rent, so it's last.
  defp urgency(category) do
    cond do
      Decimal.negative?(category.left) -> {0, Decimal.to_float(category.left)}
      Decimal.equal?(category.left, 0) -> {2, 0}
      true -> {1, -Budgets.percent_used(category)}
    end
  end

  defp top_level_category(categories_by_id, category_id) do
    case categories_by_id[category_id] do
      nil -> %{}
      %{parent_id: nil} = category -> Map.take(category, [:name, :color])
      %{parent_id: parent_id} -> Map.take(categories_by_id[parent_id], [:name, :color])
    end
  end

  defp accounts_by_type(accounts),
    do: Enum.chunk_by(accounts, & &1.type) |> Enum.map(&{hd(&1).type, &1})

  defp account_type_color("Depository"), do: "bg-income"
  defp account_type_color("Investment"), do: "bg-investments"
  defp account_type_color("CreditCard"), do: "bg-expenses"

  defp account_value(%{classification: "liability", balance: balance}),
    do: Decimal.negate(balance)

  defp account_value(%{balance: balance}), do: balance

  defp total(rows, amount), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(amount.(&1), &2))

  defp change(history), do: Decimal.sub(List.last(history).value, hd(history).value)

  defp net(month) do
    difference = Decimal.sub(month.income, month.expenses)
    sign = if Decimal.positive?(difference), do: "+", else: ""
    sign <> money(difference, decimals: 0)
  end

  defp balance_point(%{date: date, value: value}),
    do: %{label: short_date(date), value: value, text: money(value)}

  defp spending_point(%{date: date, total: total}),
    do: %{label: short_date(date), value: total, text: money(total)}

  defp largest_monthly_amount(months) do
    months |> Enum.flat_map(&[&1.income, &1.expenses]) |> Enum.reduce(&Decimal.max/2)
  end

  defp share(_amount, %Decimal{coef: 0}), do: 0

  defp share(amount, largest),
    do: amount |> Decimal.div(largest) |> Decimal.mult(100) |> Decimal.round(1)
end
