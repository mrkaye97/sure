defmodule SureWeb.BudgetsLive do
  use SureWeb, :live_view

  import SureWeb.CategoryIcon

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
    socket |> assign(budget: Budgets.get(month), income: income) |> assign_totals()
  end

  defp assign_totals(%{assigns: %{budget: nil}} = socket), do: socket

  defp assign_totals(%{assigns: %{budget: budget}} = socket) do
    spent = Decimal.add(sum(budget.categories, :spent), budget.uncategorized_spent)
    budgeted = sum(budget.categories, :available)
    assign(socket, spent: spent, budgeted: budgeted, left: Decimal.sub(budgeted, spent))
  end

  defp sum(categories, field),
    do: Enum.reduce(categories, Decimal.new(0), &Decimal.add(&1[field], &2))

  defp month_path(month), do: ~p"/budgets?#{%{month: Calendar.strftime(month, "%Y-%m")}}"

  defp transactions_path(month, category_id) do
    ~p"/transactions?#{%{category_id: category_id, from: Date.to_iso8601(month), to: Date.to_iso8601(Date.end_of_month(month))}}"
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:budgets}>
      <.page_header title={month(@month)}>
        <.month_links
          previous={month_path(Date.shift(@month, month: -1))}
          next={month_path(Date.shift(@month, month: 1))}
        />
        <.error_message message={@error} />
      </.page_header>

      <div :if={@budget == nil}>
        <p class="mb-3 text-muted">There is no budget for {month(@month)}.</p>
        <button type="button" phx-click="create" class="button-primary">Copy the previous budget</button>
      </div>

      <div :if={@budget}>
        <dl class="mb-7 flex flex-wrap gap-x-8 gap-y-4">
          <.figure label="Spent" value={money(@spent)}>of {money(@budgeted)}</.figure>
          <.figure
            label="Left in budget"
            value={money(@left)}
            class={Decimal.negative?(@left) && "text-negative"}
          >
            <span :if={Date.beginning_of_month(@today) == @month}>
              {days_to_go(Date.diff(Date.end_of_month(@month), @today) + 1)}
            </span>
          </.figure>
          <.figure label="Income" value={money(@income)}>
            <form
              id="expected-income"
              phx-change="set_expected_income"
              phx-submit="set_expected_income"
              class="flex items-center gap-1.5"
            >
              of
              <.amount_input
                id="expected-income-amount"
                label="Expected income"
                amount={@budget.expected_income || 0}
              /> expected
            </form>
          </.figure>
        </dl>

        <table class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="text-left pb-1 font-normal">Category</th>
              <th class="hidden text-left pb-1 font-normal sm:table-cell">
                Used
              </th>
              <th class="text-right pb-1 font-normal">Budget</th>
              <th class="hidden text-right pb-1 font-normal sm:table-cell">Carried over</th>
              <th class="text-right pb-1 font-normal">Spent</th>
              <th class="text-right pb-1 font-normal">Left</th>
            </tr>
          </thead>
          <tbody>
            <.category_row
              :for={category <- Enum.filter(@budget.categories, &Budgets.used?/1)}
              category={category}
              month={@month}
            />
            <tr :if={Decimal.positive?(@budget.uncategorized_spent)}>
              <td class="py-1.5">
                <.link
                  navigate={transactions_path(@month, "uncategorized")}
                  class="inline-flex items-center gap-2.5 font-medium hover:underline"
                ><.category_icon />Uncategorized</.link>
              </td>
              <td class="hidden sm:table-cell"></td>
              <td></td>
              <td class="hidden sm:table-cell"></td>
              <td class="text-right">{money(@budget.uncategorized_spent)}</td>
              <td></td>
            </tr>
          </tbody>
        </table>

        <details :if={not Enum.all?(@budget.categories, &Budgets.used?/1)} class="mt-4">
          <summary class="accent-link">Categories without a budget</summary>
          <table class="mt-1 w-full">
            <tbody>
              <.category_row
                :for={category <- Enum.reject(@budget.categories, &Budgets.used?/1)}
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

  attr :category, :map, required: true
  attr :month, :any, required: true

  defp category_row(assigns) do
    ~H"""
    <tr>
      <td class="py-1.5 pr-1 sm:pr-3">
        <.link navigate={transactions_path(@month, @category.id)} class="font-medium hover:underline">
          <.category name={@category.name} color={@category.color} />
        </.link>
      </td>
      <td class="hidden w-1/4 pr-6 sm:table-cell">
        <.budget_bar category={@category} />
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
      <td class="pl-2 text-right sm:pl-3">{money(@category.spent)}</td>
      <td class={[
        "pl-2 text-right sm:pl-3 font-semibold",
        Decimal.negative?(@category.left) && "text-negative"
      ]}>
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
      class="field w-14 text-right sm:w-20"
    />
    """
  end
end
