defmodule SureWeb.BillsLive do
  use SureWeb, :live_view

  alias Sure.{Accounts, BillMatching, Bills, BillSchedule, Categories, Today}

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Bills",
       today: Today.date(),
       accounts: Accounts.list_open_accounts(),
       categories: Categories.list()
     )
     |> load()}
  end

  def handle_event("new", _params, socket) do
    {:noreply, assign(socket, editing: :new, linking: nil, error: nil)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing: find(socket.assigns.bills, id), linking: nil, error: nil)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, linking: nil, error: nil)}
  end

  def handle_event("save", params, socket) do
    bill = if socket.assigns.editing != :new, do: socket.assigns.editing

    case Bills.save(bill, params, socket.assigns.today) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, assign(socket, error: message)}
    end
  end

  def handle_event("set_status", %{"id" => id, "status" => status}, socket) do
    {:ok, _} = Bills.set_status(id, status, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("choose_payment", %{"id" => id}, socket) do
    due = find(socket.assigns.due_dates, id)
    linking = %{due_id: id, possible_payments: Bills.list_possible_payments(due)}
    {:noreply, assign(socket, linking: linking, editing: nil)}
  end

  def handle_event("link", %{"id" => entry_id}, socket) do
    {:ok, _} = Bills.link(socket.assigns.linking.due_id, entry_id, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("confirm", %{"id" => id}, socket) do
    {:ok, _} = Bills.confirm(id, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("reject", %{"id" => id}, socket) do
    {:ok, _} = Bills.reject(id, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("mark_paid", %{"id" => id}, socket) do
    Bills.mark_paid(id, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("skip", %{"id" => id}, socket) do
    Bills.skip(id)
    {:noreply, load(socket)}
  end

  def handle_event("reopen", %{"id" => id}, socket) do
    {:ok, _} = Bills.reopen(id, socket.assigns.today)
    {:noreply, load(socket)}
  end

  def handle_event("accept_suggested", %{"index" => index}, socket) do
    {:noreply, answer_suggested(socket, index, &Bills.accept_suggested_bill/2)}
  end

  def handle_event("dismiss_suggested", %{"index" => index}, socket) do
    {:noreply, answer_suggested(socket, index, &Bills.dismiss_suggested_bill/2)}
  end

  defp answer_suggested(socket, index, answer) do
    payment = Enum.at(socket.assigns.suggested_bills, String.to_integer(index))
    {:ok, _} = answer.(payment, socket.assigns.today)
    load(socket)
  end

  defp load(socket) do
    today = socket.assigns.today
    bills = Bills.list()

    due_dates =
      Bills.list_due_dates(
        bills,
        Date.add(today, 30),
        Date.add(today, -30)
      )

    assign(socket,
      bills: Enum.reject(bills, &(&1.status == "ended")),
      due_dates: due_dates,
      suggested_bills: Bills.list_suggested_bills(bills, today),
      editing: nil,
      linking: nil,
      error: nil
    )
  end

  defp find(rows, id), do: Enum.find(rows, &(&1.id == id))

  defp income?(bill), do: Decimal.negative?(bill.amount)

  defp unpaid(due_dates), do: Enum.filter(due_dates, &(&1.status == "scheduled"))

  defp closed(due_dates),
    do: due_dates |> Enum.reject(&(&1.status == "scheduled")) |> Enum.reverse()

  defp left_to_pay(due_dates) do
    for due <- unpaid(due_dates), not income?(due.bill), reduce: Decimal.new(0) do
      total -> total |> Decimal.add(due.expected) |> Decimal.sub(paid(due))
    end
  end

  defp paid(due) do
    for %{state: "confirmed"} = payment <- due.payments, reduce: Decimal.new(0) do
      total -> Decimal.add(total, payment.amount)
    end
  end

  defp per_month(bill) do
    Decimal.mult(
      Decimal.abs(bill.amount),
      Decimal.from_float(BillSchedule.times_per_year(bill.schedule) / 12)
    )
  end

  defp total_per_month(bills) do
    for %{status: "active"} = bill <- bills, not income?(bill), reduce: Decimal.new(0) do
      total -> Decimal.add(total, per_month(bill))
    end
  end

  defp state(due, today) do
    days = Date.diff(due.due_on, today)

    cond do
      BillMatching.overdue?(due, today) and income?(due.bill) -> "not received"
      BillMatching.overdue?(due, today) -> "overdue"
      days < 0 -> "was due"
      days == 0 -> "today"
      days == 1 -> "tomorrow"
      true -> "in #{days} days"
    end
  end

  defp frequency(%{frequency: "weekly", interval: 1}), do: "Every week"
  defp frequency(%{frequency: "monthly", interval: 1, day: day}), do: "Monthly, day #{day}"
  defp frequency(%{frequency: "yearly", interval: 1}), do: "Every year"

  defp frequency(%{frequency: frequency, interval: interval}) do
    "Every #{interval} #{%{"weekly" => "weeks", "monthly" => "months", "yearly" => "years"}[frequency]}"
  end

  defp frequency_options(bill) do
    common = [
      {"weekly-1", "Every week"},
      {"weekly-2", "Every 2 weeks"},
      {"monthly-1", "Every month"},
      {"monthly-3", "Every 3 months"},
      {"monthly-6", "Every 6 months"},
      {"yearly-1", "Every year"}
    ]

    own = {frequency_key(bill), bill && frequency(bill.schedule)}
    if List.keymember?(common, elem(own, 0), 0), do: common, else: [own | common]
  end

  defp frequency_key(nil), do: "monthly-1"
  defp frequency_key(bill), do: "#{bill.schedule.frequency}-#{bill.schedule.interval}"

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:bills}>
      <.section title="Due in the next 30 days">
        <:actions>
          <span class="text-muted">{money(left_to_pay(@due_dates))} left to pay</span>
        </:actions>
        <p :if={unpaid(@due_dates) == []} class="py-2 text-muted">Nothing is due.</p>
        <ul id="unpaid">
          <li
            :for={due <- unpaid(@due_dates)}
            id={"due-#{due.id}"}
            class="border-t border-line py-1 first:border-t-0"
          >
            <div class="flex flex-wrap items-baseline gap-x-4">
              <span class="w-24 text-muted">{short_date(due.due_on)}</span>
              <span>{due.bill.display_name}</span>
              <span class={
                if BillMatching.overdue?(due, @today), do: "text-negative", else: "text-muted"
              }>
                {state(due, @today)}
              </span>
              <span :if={Decimal.positive?(paid(due))} class="text-muted">{money(paid(due))} paid</span>
              <span class={["ml-auto", income?(due.bill) && "text-positive"]}>
                {if income?(due.bill), do: signed_money(due.expected), else: money(due.expected)}
              </span>
              <span class="flex gap-3">
                <button
                  type="button"
                  phx-click="choose_payment"
                  phx-value-id={due.id}
                  class="button-link"
                >Link</button>
                <button type="button" phx-click="mark_paid" phx-value-id={due.id} class="button-link">
                  {if income?(due.bill), do: "Received", else: "Paid"}
                </button>
                <button type="button" phx-click="skip" phx-value-id={due.id} class="button-link">Skip</button>
              </span>
            </div>
            <div
              :for={%{state: "suggested"} = payment <- due.payments}
              class="flex flex-wrap items-baseline gap-x-3 sm:pl-28"
            >
              <span class="text-muted">
                Is this it? {payment.name}, {short_date(payment.date)}, {money(payment.amount)}
              </span>
              <button type="button" phx-click="confirm" phx-value-id={payment.id} class="button-link">Yes</button>
              <button type="button" phx-click="reject" phx-value-id={payment.id} class="button-link">No</button>
            </div>
            <div :if={@linking && @linking.due_id == due.id} class="py-1 sm:pl-28">
              <p :if={@linking.possible_payments == []} class="text-muted">
                There is no transaction to link within 45 days.
              </p>
              <button
                :for={payment <- @linking.possible_payments}
                type="button"
                phx-click="link"
                phx-value-id={payment.id}
                class="flex w-full cursor-pointer gap-4 border-t border-line py-1 text-left hover:text-accent"
              >
                <span class="w-24 shrink-0 text-muted">{short_date(payment.date)}</span>
                <span class="truncate">{payment.name}</span>
                <span class="ml-auto">{money(Decimal.abs(payment.amount))}</span>
              </button>
              <button type="button" phx-click="cancel" class="button-link mt-1">Cancel</button>
            </div>
          </li>
        </ul>
      </.section>

      <.section :if={@suggested_bills != []} title="Looks like a bill" class="mt-7">
        <ul>
          <li
            :for={{payment, index} <- Enum.with_index(@suggested_bills)}
            class="flex flex-wrap items-baseline gap-x-4 border-t border-line py-1 first:border-t-0"
          >
            <span>{payment.name || payment.merchant_name}</span>
            <span class="text-muted">
              {payment.count} times in 3 months, around day {payment.day}
            </span>
            <span class="ml-auto">{money(Decimal.abs(payment.amount))}</span>
            <button
              type="button"
              phx-click="accept_suggested"
              phx-value-index={index}
              class="button-link"
            >
              {if income?(payment), do: "Add income", else: "Add bill"}
            </button>
            <button
              type="button"
              phx-click="dismiss_suggested"
              phx-value-index={index}
              class="button-link"
            >Dismiss</button>
          </li>
        </ul>
      </.section>

      <.section title="Bills and income" class="mt-7">
        <:actions>
          <span class="flex gap-4">
            <span class="text-muted">{money(total_per_month(@bills))} in bills a month</span>
            <button type="button" phx-click="new" class="button-link">Add</button>
          </span>
        </:actions>
        <.bill_form :if={@editing == :new} bill={nil} {form_assigns(assigns)} />
        <ul>
          <li :for={bill <- @bills} class="border-t border-line first:border-t-0">
            <.bill_form
              :if={is_map(@editing) and @editing.id == bill.id}
              bill={bill}
              {form_assigns(assigns)}
            />
            <div
              :if={not is_map(@editing) or @editing.id != bill.id}
              class={[
                "flex flex-wrap items-baseline gap-x-4 py-1",
                bill.status == "paused" && "text-muted"
              ]}
            >
              <span>{bill.display_name}</span>
              <span class="text-muted">
                {frequency(bill.schedule)}{if bill.status == "paused", do: ", paused"}{if bill.price_changed_on,
                  do:
                    ", was #{money(bill.previous_amount)} until #{short_date(bill.price_changed_on)}"}
              </span>
              <span class={["ml-auto", income?(bill) && "text-positive"]}>
                {if income?(bill),
                  do: signed_money(Decimal.abs(bill.amount)),
                  else: money(bill.amount)}
              </span>
              <span class="flex gap-3">
                <button type="button" phx-click="edit" phx-value-id={bill.id} class="button-link">Edit</button>
                <button
                  type="button"
                  phx-click="set_status"
                  phx-value-id={bill.id}
                  phx-value-status={if bill.status == "paused", do: "active", else: "paused"}
                  class="button-link"
                >{if bill.status == "paused", do: "Resume", else: "Pause"}</button>
                <button
                  type="button"
                  phx-click="set_status"
                  phx-value-id={bill.id}
                  phx-value-status="ended"
                  data-confirm={"End #{bill.display_name}? Its payment history is kept."}
                  class="button-link"
                >End</button>
              </span>
            </div>
          </li>
        </ul>
      </.section>

      <.section
        :if={closed(@due_dates) != []}
        title="Paid in the last 30 days"
        class="mt-7"
      >
        <ul id="paid">
          <li
            :for={due <- closed(@due_dates)}
            class="flex flex-wrap items-baseline gap-x-4 border-t border-line py-1 first:border-t-0"
          >
            <span class="w-24 text-muted">{short_date(due.due_on)}</span>
            <span>{due.bill.display_name}</span>
            <span class="text-muted">
              {if due.status == "skipped",
                do: "skipped",
                else: Enum.map_join(due.payments, ", ", &"paid #{short_date(&1.date)}")}
            </span>
            <span class="ml-auto">
              {if due.status == "skipped", do: money(due.expected), else: money(paid(due))}
            </span>
            <button type="button" phx-click="reopen" phx-value-id={due.id} class="button-link">Undo</button>
          </li>
        </ul>
      </.section>
    </Layouts.app>
    """
  end

  defp form_assigns(assigns), do: Map.take(assigns, [:accounts, :categories, :error, :today])

  attr :bill, :any, required: true
  attr :accounts, :list, required: true
  attr :categories, :list, required: true
  attr :today, :any, required: true
  attr :error, :string, required: true

  defp bill_form(assigns) do
    ~H"""
    <form id="bill-form" phx-submit="save" class="flex flex-wrap items-end gap-2 py-2">
      <label>
        <span class="block text-muted">Type</span>
        <select name="type" class="field">
          <option
            :for={
              {type, label} <- [
                {"bill", "Bill"},
                {"subscription", "Subscription"},
                {"income", "Income"}
              ]
            }
            value={type}
            selected={@bill && @bill.bill_type == type}
          >
            {label}
          </option>
        </select>
      </label>
      <label>
        <span class="block text-muted">Name</span>
        <input
          name="name"
          value={@bill && @bill.display_name}
          required
          autofocus
          class="field w-56"
        />
      </label>
      <label>
        <span class="block text-muted">Amount</span>
        <input
          name="amount"
          value={@bill && @bill.amount |> Decimal.abs() |> Decimal.round(2) |> Decimal.to_string()}
          inputmode="decimal"
          required
          class="field w-24"
        />
      </label>
      <label>
        <span class="block text-muted">Due</span>
        <select name="frequency" class="field">
          <option
            :for={{key, label} <- frequency_options(@bill)}
            value={key}
            selected={key == frequency_key(@bill)}
          >
            {label}
          </option>
        </select>
      </label>
      <label>
        <span class="block text-muted">Next on</span>
        <input
          type="date"
          name="due_on"
          value={@bill && BillSchedule.next_due_date(@bill.schedule, @today)}
          required
          class="field"
        />
      </label>
      <label>
        <span class="block text-muted">Paid from or into</span>
        <select name="account_id" class="field w-48">
          <option value="">Any account</option>
          <option
            :for={account <- @accounts}
            value={account.id}
            selected={@bill && @bill.account_id == account.id}
          >
            {account.name}
          </option>
        </select>
      </label>
      <label class="w-48">
        <span class="block text-muted">Category</span>
        <.category_select
          name="category_id"
          categories={@categories}
          selected={@bill && @bill.category_id}
          empty_label="No category"
        />
      </label>
      <button class="button-primary">Save</button>
      <button type="button" phx-click="cancel" class="button-link">Cancel</button>
      <.error_message message={@error} />
    </form>
    """
  end
end
