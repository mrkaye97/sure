defmodule SureWeb.BudgetsLive do
  use SureWeb, :live_view

  alias Sure.{Budgets, Spending, Today, TransactionEditing}

  def handle_params(params, _uri, socket) do
    today = Today.date()

    month =
      case Date.from_iso8601("#{params["month"]}-01") do
        {:ok, date} -> date
        {:error, _} -> Date.beginning_of_month(today)
      end

    {:noreply,
     socket |> assign(page_title: "Budget", month: month, today: today, error: nil) |> load()}
  end

  def handle_event("create", _params, socket) do
    Budgets.create(socket.assigns.month)
    {:noreply, load(socket)}
  end

  def handle_event("set_amount", %{"category_id" => category_id, "amount" => amount}, socket) do
    {:noreply,
     save_amount(socket, amount, &Budgets.set_amount(socket.assigns.budget.id, category_id, &1))}
  end

  def handle_event("set_expected_income", %{"amount" => amount}, socket) do
    {:noreply,
     save_amount(socket, amount, &Budgets.set_expected_income(socket.assigns.budget.id, &1))}
  end

  def handle_event("toggle_carries_over", %{"id" => category_id}, socket) do
    budget = socket.assigns.budget
    category = Enum.find(budget.categories, &(&1.id == category_id))
    Budgets.set_carries_over(budget.id, category_id, not category.carries_over)
    {:noreply, load(socket)}
  end

  defp save_amount(socket, text, save) do
    with {:ok, amount} <- TransactionEditing.parse_amount(if(text == "", do: "0", else: text)),
         false <- Decimal.negative?(amount) do
      save.(amount)
      socket |> assign(error: nil) |> load()
    else
      _ -> assign(socket, error: "Enter an amount of zero or more.")
    end
  end

  defp load(socket) do
    month = socket.assigns.month
    [%{income: income}] = Spending.monthly_income_and_expenses(month, Date.end_of_month(month))
    assign(socket, budget: Budgets.get(month), income: income)
  end

  defp sum(categories, field),
    do: Enum.reduce(categories, Decimal.new(0), &Decimal.add(&1[field], &2))

  defp used?(category) do
    Enum.any?([category.budgeted, category.carried_over, category.spent], &Decimal.positive?/1)
  end

  defp percent_used(category) do
    cond do
      Decimal.positive?(category.available) ->
        category.spent
        |> Decimal.div(category.available)
        |> Decimal.mult(100)
        |> Decimal.min(100)
        |> Decimal.to_float()

      Decimal.positive?(category.spent) ->
        100

      true ->
        0
    end
  end

  defp month_path(month), do: ~p"/budgets?#{%{month: Calendar.strftime(month, "%Y-%m")}}"

  defp transactions_path(month, category_id) do
    ~p"/transactions?#{%{category_id: category_id, from: Date.to_iso8601(month), to: Date.to_iso8601(Date.end_of_month(month))}}"
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:budgets}>
      <header class="mb-4 flex items-baseline gap-4">
        <h1 class="text-base font-semibold">{month(@month)}</h1>
        <.link patch={month_path(Date.shift(@month, month: -1))} class="text-muted hover:text-text">← Previous</.link>
        <.link patch={month_path(Date.shift(@month, month: 1))} class="text-muted hover:text-text">Next →</.link>
        <.error_message message={@error} />
      </header>

      <div :if={@budget == nil} class="py-6">
        <p class="mb-3 text-muted">There is no budget for {month(@month)}.</p>
        <button type="button" phx-click="create" class="button-primary">Copy the previous budget</button>
      </div>

      <div :if={@budget}>
        <dl class="mb-5 flex flex-wrap gap-x-10 gap-y-3">
          <.total
            label="Spent"
            amount={Decimal.add(sum(@budget.categories, :spent), @budget.uncategorized_spent)}
            of={sum(@budget.categories, :available)}
          />
          <div>
            <dt class="text-muted">Income</dt>
            <dd class="flex items-baseline gap-1.5">
              <span class="text-lg font-semibold">{money(@income)}</span>
              <span class="text-muted">of</span>
              <form
                id="expected-income"
                phx-change="set_expected_income"
                phx-submit="set_expected_income"
              >
                <.amount_input
                  id="expected-income-amount"
                  label="Expected income"
                  amount={@budget.expected_income || 0}
                />
              </form>
            </dd>
          </div>
          <div :if={Date.beginning_of_month(@today) == @month}>
            <dt class="text-muted">Days left</dt>
            <dd class="text-lg font-semibold">{Date.diff(Date.end_of_month(@month), @today) + 1}</dd>
          </div>
        </dl>

        <table class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="text-left font-normal">Category</th>
              <th class="hidden text-left font-normal sm:table-cell">
                <span class="sr-only">Used</span>
              </th>
              <th class="text-right font-normal">Budget</th>
              <th class="hidden text-right font-normal sm:table-cell">Carried over</th>
              <th class="text-right font-normal">Spent</th>
              <th class="text-right font-normal">Left</th>
            </tr>
          </thead>
          <tbody>
            <.category_row
              :for={category <- Enum.filter(@budget.categories, &used?/1)}
              category={category}
              month={@month}
            />
            <tr :if={Decimal.positive?(@budget.uncategorized_spent)} class="border-t border-line">
              <td class="py-1">
                <.link navigate={transactions_path(@month, "uncategorized")} class="hover:underline">Uncategorized</.link>
              </td>
              <td class="hidden sm:table-cell"></td>
              <td></td>
              <td class="hidden sm:table-cell"></td>
              <td class="text-right">{money(@budget.uncategorized_spent)}</td>
              <td></td>
            </tr>
          </tbody>
        </table>

        <details :if={not Enum.all?(@budget.categories, &used?/1)} class="mt-4">
          <summary class="cursor-pointer text-muted">Categories without a budget</summary>
          <table class="mt-1 w-full">
            <tbody>
              <.category_row
                :for={category <- Enum.reject(@budget.categories, &used?/1)}
                category={category}
                month={@month}
              />
            </tbody>
          </table>
        </details>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :amount, :any, required: true
  attr :of, :any, required: true

  defp total(assigns) do
    ~H"""
    <div>
      <dt class="text-muted">{@label}</dt>
      <dd>
        <span class="text-lg font-semibold">{money(@amount)}</span>
        <span class="text-muted">of {money(@of)}</span>
      </dd>
    </div>
    """
  end

  attr :category, :map, required: true
  attr :month, :any, required: true

  defp category_row(assigns) do
    ~H"""
    <tr class="border-t border-line">
      <td class="py-1 pr-3">
        <.link navigate={transactions_path(@month, @category.id)} class="hover:underline">
          <.category name={@category.name} color={@category.color} />
        </.link>
      </td>
      <td class="hidden w-1/4 pr-6 sm:table-cell">
        <div class="h-1 rounded bg-line">
          <div
            class={[
              "h-1 rounded",
              if(Decimal.negative?(@category.left), do: "bg-negative", else: "bg-accent")
            ]}
            style={"width: #{percent_used(@category)}%"}
          >
          </div>
        </div>
      </td>
      <td class="py-0.5 text-right">
        <form id={"budget-#{@category.id}"} phx-change="set_amount" phx-submit="set_amount">
          <input type="hidden" name="category_id" value={@category.id} />
          <.amount_input
            id={"budget-amount-#{@category.id}"}
            label={"Budget for #{@category.name}"}
            amount={@category.budgeted}
          />
        </form>
      </td>
      <td class="hidden text-right sm:table-cell">
        <label class="inline-flex items-center gap-1.5">
          <span :if={@category.carries_over}>{money(@category.carried_over)}</span>
          <input
            type="checkbox"
            id={"carries-over-#{@category.id}"}
            checked={@category.carries_over}
            phx-click="toggle_carries_over"
            phx-value-id={@category.id}
            aria-label={"Carry over what's left of #{@category.name}"}
          />
        </label>
      </td>
      <td class="pl-3 text-right">{money(@category.spent)}</td>
      <td class={["pl-3 text-right", Decimal.negative?(@category.left) && "text-negative"]}>
        {money(@category.left)}
      </td>
    </tr>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :amount, :any, required: true

  defp amount_input(assigns) do
    ~H"""
    <input
      id={@id}
      name="amount"
      value={
        @amount
        |> Decimal.new()
        |> Decimal.round(2)
        |> Decimal.normalize()
        |> Decimal.to_string(:normal)
      }
      inputmode="decimal"
      phx-debounce="blur"
      aria-label={@label}
      class="field w-16 text-right sm:w-20"
    />
    """
  end
end
