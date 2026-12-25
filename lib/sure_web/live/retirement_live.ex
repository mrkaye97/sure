defmodule SureWeb.RetirementLive do
  use SureWeb, :live_view

  import SureWeb.LineChart

  alias Sure.{Retirement, RetirementSimulation, Today}

  @new_stream %{
    id: nil,
    kind: "expense",
    name: "",
    annual_amount: nil,
    start_year: nil,
    end_year: nil,
    indexed: true
  }

  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Retirement", today: Today.date()) |> load()}
  end

  def handle_event("edit_settings", _params, socket) do
    {:noreply, assign(socket, editing: :settings, error: nil)}
  end

  def handle_event("new_stream", _params, socket) do
    {:noreply, assign(socket, editing: @new_stream, error: nil)}
  end

  def handle_event("edit_stream", %{"id" => id}, socket) do
    stream = Enum.find(socket.assigns.plan_streams, &(&1.id == id))
    {:noreply, assign(socket, editing: stream, error: nil)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, error: nil)}
  end

  def handle_event("save_settings", params, socket) do
    {:noreply, show_result(socket, Retirement.save_settings(socket.assigns.plan.id, params))}
  end

  def handle_event("save_stream", params, socket) do
    %{plan: plan, editing: editing, today: today} = socket.assigns

    {:noreply, show_result(socket, Retirement.save_stream(plan.id, editing.id, params, today))}
  end

  def handle_event("delete_stream", %{"id" => id}, socket) do
    Retirement.delete_stream(id)
    {:noreply, load(socket)}
  end

  defp show_result(socket, {:ok, _}), do: load(socket)
  defp show_result(socket, {:error, message}), do: assign(socket, error: message)

  defp load(socket) do
    today = socket.assigns.today
    plan = Retirement.get_plan()
    streams = Retirement.list_streams(plan.id)
    accounts = Retirement.list_accounts(plan.id)
    start = Retirement.starting_point(plan, accounts, today)
    simulation_plan = Retirement.simulation_plan(plan, streams, start, today)

    last_spending_year =
      simulation_plan && RetirementSimulation.last_spending_year(simulation_plan)

    earliest_year =
      if last_spending_year && plan.mode == "fire",
        do: RetirementSimulation.earliest_retirement_year(simulation_plan)

    # With no year that works, the forecast shows retiring as late as possible.
    retirement_year =
      cond do
        last_spending_year == nil -> nil
        plan.mode == "fire" -> earliest_year || last_spending_year
        plan.retirement_year -> max(plan.retirement_year, today.year)
        true -> nil
      end

    socket
    |> assign(
      plan: plan,
      plan_streams: streams,
      accounts: accounts,
      start: start,
      editing: nil,
      error: nil,
      missing: missing(plan, simulation_plan, last_spending_year, retirement_year),
      retirement_year: retirement_year,
      years: []
    )
    |> assign_forecast(simulation_plan, retirement_year)
  end

  defp assign_forecast(socket, _simulation_plan, nil), do: socket

  defp assign_forecast(socket, simulation_plan, retirement_year) do
    %{plan: plan, start: start} = socket.assigns
    income = Decimal.to_float(start.yearly_income)
    savings_rate = Decimal.to_float(start.savings_rate)
    target = Decimal.to_float(plan.success_target)

    socket
    |> assign(years: RetirementSimulation.years(simulation_plan, retirement_year))
    |> assign_async(
      :chances,
      fn ->
        {:ok,
         %{
           chances:
             RetirementSimulation.chances(
               simulation_plan,
               retirement_year,
               income,
               savings_rate,
               target
             )
         }}
      end,
      reset: true
    )
  end

  defp missing(plan, simulation_plan, last_spending_year, retirement_year) do
    cond do
      plan.birth_year == nil ->
        "Add your year of birth in the settings to see your plan."

      simulation_plan == nil ->
        "Your year of birth and the age you plan to leave no years to plan."

      last_spending_year == nil ->
        "Add the spending your retirement has to pay for."

      retirement_year == nil ->
        "Add the year you want to retire in the settings."

      true ->
        nil
    end
  end

  defp outcome(plan, years, retirement_year) do
    run_out = Enum.find(years, & &1.runs_out)

    case {plan.mode, run_out} do
      {"fire", nil} ->
        "You could retire in #{retirement_year}, at #{retirement_year - plan.birth_year}"

      {"fire", year} ->
        "No retirement year lasts to #{plan.end_age}. The latest one runs out at #{year.age}"

      {_, nil} ->
        "Retiring in #{retirement_year}, the money lasts to #{plan.end_age}"

      {_, year} ->
        "Retiring in #{retirement_year}, the money runs out at #{year.age}"
    end
  end

  defp milestones(start, years) do
    RetirementSimulation.milestones(
      Decimal.to_float(start.assets),
      years,
      Decimal.to_float(start.independence_number)
    )
  end

  defp dollars(amount) when is_float(amount), do: amount |> Decimal.from_float() |> dollars()
  defp dollars(amount), do: money(amount, decimals: 0)

  defp share(value), do: "#{round(value * 100)}%"

  defp percent_value(nil), do: ""

  defp percent_value(rate),
    do: rate |> Decimal.mult(100) |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp stream_years(%{kind: "one_off"} = stream), do: "once, in #{stream.start_year}"

  defp stream_years(stream),
    do: "#{stream.start_year || "now"} to #{stream.end_year || "end of plan"}"

  defp stream_kind("expense"), do: "Spending"
  defp stream_kind("income"), do: "Income"
  defp stream_kind("one_off"), do: "One-off spending"

  defp chart_point(year) do
    value = Decimal.from_float(year.value_in_todays_money)
    %{label: "#{year.year}, age #{year.age}", value: value, text: money(value, decimals: 0)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:retirement}>
      <header class="mb-4 flex items-baseline justify-between gap-4">
        <h1 class="text-base font-semibold">
          {@missing || outcome(@plan, @years, @retirement_year)}
        </h1>
        <button type="button" phx-click="edit_settings" class="button-link">Settings</button>
      </header>

      <.settings_form
        :if={@editing == :settings}
        plan={@plan}
        accounts={@accounts}
        start={@start}
        error={@error}
      />

      <dl class="mb-5 flex flex-wrap gap-x-10 gap-y-3">
        <.figure label="Cash and investments in the plan" value={dollars(@start.assets)} />
        <.figure
          label="Financial independence number"
          value={dollars(@start.independence_number)}
          note={"#{dollars(@start.yearly_spending)} spent in the last 12 months ÷ #{percent_value(@plan.safe_withdrawal_rate)}%"}
        />
        <.figure
          label="Savings rate"
          value={"#{@start.savings_rate |> Decimal.mult(100) |> Decimal.round() |> Decimal.to_string(:normal)}%"}
          note={"of #{dollars(@start.yearly_income)} income a year"}
        />
      </dl>

      <div :if={@years != []} class="grid gap-x-10 gap-y-7 lg:grid-cols-3">
        <.section title="Savings at the end of each year, in today's money" class="lg:col-span-2">
          <.line_chart
            id="retirement-chart"
            label="Savings at the end of each year, in today's money"
            class="h-48"
            includes_zero
            lines={[%{points: Enum.map(@years, &chart_point/1), class: "stroke-accent"}]}
          />
        </.section>
        <.section
          :if={Decimal.positive?(@start.independence_number)}
          title="Share of your financial independence number"
        >
          <dl>
            <div
              :for={{share, reached} <- milestones(@start, @years)}
              class="flex justify-between border-t border-line py-1 first:border-t-0"
            >
              <dt>{share(share)}</dt>
              <dd class="text-muted">
                {case reached do
                  :reached -> "Reached"
                  nil -> "Not within the plan"
                  year -> "#{year}, at #{year - @plan.birth_year}"
                end}
              </dd>
            </div>
          </dl>
        </.section>
        <.section title="Chance that the money lasts" class="lg:col-span-3">
          <.async_result :let={chances} assign={@chances}>
            <:loading>
              <p class="py-2 text-muted">Simulating…</p>
            </:loading>
            <:failed>
              <p class="py-2 text-negative">The simulation failed.</p>
            </:failed>
            <.chances chances={chances} plan={@plan} retirement_year={@retirement_year} />
          </.async_result>
        </.section>
      </div>

      <.section title="Spending and income in the plan" class="mt-7">
        <:actions>
          <button type="button" phx-click="new_stream" class="button-link">Add</button>
        </:actions>
        <.stream_form
          :if={is_map(@editing) and @editing.id == nil}
          stream={@editing}
          error={@error}
        />
        <p :if={@plan_streams == []} class="py-2 text-muted">
          Nothing added yet. Start with what you expect to spend each year once you retire.
        </p>
        <ul>
          <li :for={stream <- @plan_streams} class="border-t border-line first:border-t-0">
            <.stream_form
              :if={is_map(@editing) and @editing.id == stream.id}
              stream={stream}
              error={@error}
            />
            <div
              :if={not is_map(@editing) or @editing.id != stream.id}
              class="flex flex-wrap items-baseline gap-x-4 py-1"
            >
              <span>{stream.name}</span>
              <span class="text-muted">
                {stream_kind(stream.kind)}, {stream_years(stream)}{if !stream.indexed,
                  do: ", doesn't rise with inflation"}
              </span>
              <span class="ml-auto">{dollars(stream.annual_amount)}</span>
              <button
                type="button"
                phx-click="edit_stream"
                phx-value-id={stream.id}
                class="button-link"
              >Edit</button>
              <button
                type="button"
                phx-click="delete_stream"
                phx-value-id={stream.id}
                data-confirm={"Delete #{stream.name}?"}
                class="button-link"
              >Delete</button>
            </div>
          </li>
        </ul>
      </.section>

      <details :if={@years != []} class="mt-7">
        <summary class="cursor-pointer text-muted">Year by year</summary>
        <div class="mt-1 overflow-x-auto">
          <table class="w-full">
            <thead>
              <tr class="text-right text-muted">
                <th class="text-left font-normal">Year</th>
                <th class="pl-3 font-normal">Age</th>
                <th class="pl-3 font-normal">Paid in</th>
                <th class="pl-3 font-normal">Taken out</th>
                <th class="pl-3 font-normal">Growth</th>
                <th class="pl-3 font-normal">End of year</th>
                <th class="pl-3 font-normal">In today's money</th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={year <- @years}
                class={["border-t border-line text-right", year.runs_out && "text-negative"]}
              >
                <td class="py-1 text-left">
                  {year.year}
                  <span :if={year.year == @retirement_year} class="ml-1 text-muted">retired</span>
                </td>
                <td class="pl-3">{year.age}</td>
                <td class="pl-3">{dollars(year.paid_in)}</td>
                <td class="pl-3">{dollars(year.taken_out)}</td>
                <td class="pl-3">{dollars(year.growth)}</td>
                <td class="pl-3">{dollars(year.value)}</td>
                <td class="pl-3">{dollars(year.value_in_todays_money)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :note, :string, default: nil

  defp figure(assigns) do
    ~H"""
    <div>
      <dt class="text-muted">{@label}</dt>
      <dd class="text-lg font-semibold">{@value}</dd>
      <dd :if={@note} class="text-muted">{@note}</dd>
    </div>
    """
  end

  attr :chances, :map, required: true
  attr :plan, :map, required: true
  attr :retirement_year, :integer, required: true

  defp chances(assigns) do
    assigns = assign(assigns, target: Decimal.to_float(assigns.plan.success_target))

    ~H"""
    <div class="grid gap-x-10 gap-y-4 pt-1 lg:grid-cols-2">
      <dl class="space-y-3">
        <.figure
          label={"Retiring in #{@retirement_year}"}
          value={share(@chances.success)}
          note={"of #{RetirementSimulation.paths()} simulations, with yearly returns varying by #{percent_value(@plan.return_volatility)}%"}
        />
        <.figure
          label="The same returns with the worst years right after retiring"
          value={share(@chances.worst_years_first)}
        />
        <.figure
          label={"Earliest year with a #{share(@target)} chance"}
          value={
            if @chances.earliest_year_reaching_target,
              do:
                "#{@chances.earliest_year_reaching_target}, at #{@chances.earliest_year_reaching_target - @plan.birth_year}",
              else: "None"
          }
        />
      </dl>
      <table class="self-start">
        <caption class="text-left text-muted">
          Retiring in {@retirement_year}, by yearly return and savings rate
        </caption>
        <thead>
          <tr class="text-right text-muted">
            <th class="text-left font-normal">Return</th>
            <th :for={{rate, _} <- elem(hd(@chances.by_return_and_savings), 1)} class="font-normal">
              Save {share(rate)}
            </th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={{annual_return, chances} <- @chances.by_return_and_savings}
            class="border-t border-line text-right"
          >
            <th class="py-1 text-left font-normal text-muted">{share(annual_return)}</th>
            <td :for={{_, chance} <- chances} class={chance >= @target && "text-positive"}>
              {share(chance)}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :plan, :map, required: true
  attr :accounts, :list, required: true
  attr :start, :map, required: true
  attr :error, :string, required: true

  defp settings_form(assigns) do
    ~H"""
    <form
      id="retirement-settings"
      phx-submit="save_settings"
      class="mb-6 max-w-2xl space-y-3 rounded border border-line p-3"
    >
      <div class="grid gap-3 sm:grid-cols-3">
        <label class="sm:col-span-2">
          <span class="block text-muted">Retire</span>
          <select name="mode" class="field w-full">
            <option value="fire" selected={@plan.mode == "fire"}>As early as the money allows</option>
            <option value="traditional" selected={@plan.mode == "traditional"}>
              In the year below
            </option>
          </select>
        </label>
        <.input label="Retirement year" name="retirement_year" value={@plan.retirement_year} />
        <.input label="Year of birth" name="birth_year" value={@plan.birth_year} />
        <.input label="Plan to age" name="end_age" value={@plan.end_age} />
        <.input
          label="Savings rate, %"
          name="savings_rate"
          value={percent_value(@plan.savings_rate)}
          placeholder="What you save now"
        />
        <.input
          label="Return per year, %"
          name="expected_annual_return"
          value={percent_value(@plan.expected_annual_return)}
        />
        <.input
          label="Inflation, %"
          name="inflation_rate"
          value={percent_value(@plan.inflation_rate)}
        />
        <.input
          label="Withdrawal rate, %"
          name="safe_withdrawal_rate"
          value={percent_value(@plan.safe_withdrawal_rate)}
        />
        <.input
          label="How much returns vary, %"
          name="return_volatility"
          value={percent_value(@plan.return_volatility)}
        />
        <.input
          label="Chance to aim for, %"
          name="success_target"
          value={percent_value(@plan.success_target)}
        />
      </div>
      <fieldset>
        <legend class="text-muted">
          Accounts the plan draws on. With none chosen, it uses all of them.
        </legend>
        <label :for={account <- @accounts} class="mr-4 inline-flex items-center gap-1.5">
          <input type="checkbox" name="account_ids[]" value={account.id} checked={account.chosen} />
          {account.name}
        </label>
      </fieldset>
      <p class="text-muted">
        The return is before inflation. Amounts are before tax.
      </p>
      <div class="flex items-center gap-2">
        <button class="button-primary">Save</button>
        <button type="button" phx-click="cancel" class="button-link">Cancel</button>
        <.error_message message={@error} />
      </div>
    </form>
    """
  end

  attr :stream, :map, required: true
  attr :error, :string, required: true

  defp stream_form(assigns) do
    ~H"""
    <form id="stream-form" phx-submit="save_stream" class="flex flex-wrap items-end gap-2 py-2">
      <label>
        <span class="block text-muted">Type</span>
        <select name="kind" class="field">
          <option
            :for={kind <- ~w(expense income one_off)}
            value={kind}
            selected={kind == @stream.kind}
          >
            {stream_kind(kind)}
          </option>
        </select>
      </label>
      <div class="w-44"><.input label="Name" name="name" value={@stream.name} /></div>
      <div class="w-32">
        <.input
          label="Amount a year"
          name="annual_amount"
          value={@stream.annual_amount && Decimal.to_string(Decimal.round(@stream.annual_amount, 2))}
        />
      </div>
      <div class="w-24">
        <.input label="From year" name="start_year" value={@stream.start_year} placeholder="Now" />
      </div>
      <div class="w-24">
        <.input label="To year" name="end_year" value={@stream.end_year} placeholder="End" />
      </div>
      <label class="flex items-center gap-1.5 py-1">
        <input type="checkbox" name="indexed" value="true" checked={@stream.indexed} />
        Rises with inflation
      </label>
      <button class="button-primary">Save</button>
      <button type="button" phx-click="cancel" class="button-link">Cancel</button>
      <.error_message message={@error} />
    </form>
    """
  end

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :placeholder, :string, default: nil

  defp input(assigns) do
    ~H"""
    <label>
      <span class="block text-muted">{@label}</span>
      <input name={@name} value={@value} placeholder={@placeholder} class="field w-full" />
    </label>
    """
  end
end
