defmodule SureWeb.AccountLive do
  use SureWeb, :live_view

  import SureWeb.LineChart

  alias Sure.{Accounts, BalanceHistory, Categories, Today}
  alias SureWeb.{PageNumber, Period, TransactionPanel}

  @page_size 100

  def mount(_params, _session, socket) do
    {:ok, assign(socket, categories: Categories.list(), editing_id: nil)}
  end

  def handle_params(%{"id" => id} = params, _uri, socket) do
    {:noreply,
     socket
     |> assign(period: Period.key(params), page: PageNumber.from_params(params))
     |> load_account(id)}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionPanel, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionPanel, :saved}, socket) do
    {:noreply, load_account(socket, socket.assigns.account.id)}
  end

  defp load_account(socket, id) do
    case Accounts.get_account(id) do
      nil ->
        push_navigate(socket, to: ~p"/")

      account ->
        %{period: period, page: page} = socket.assigns
        today = Today.date()
        entries = Accounts.list_entries(id, @page_size + 1, (page - 1) * @page_size)

        assign(socket,
          page_title: account.name,
          account: account,
          history: BalanceHistory.account_balance(id, Period.first_date(period, today), today),
          holdings: Accounts.current_holdings(id),
          entries: Enum.take(entries, @page_size),
          has_next_page: length(entries) > @page_size
        )
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app>
      <header class="flex flex-wrap items-end justify-between gap-x-6 gap-y-2">
        <div>
          <h1 class="text-muted">
            {@account.name}<span :if={@account.institution_name}> · {@account.institution_name}</span>
          </h1>
          <p class="text-2xl font-semibold">
            {money(@account.balance)}
            <span
              :if={@account.classification == "liability"}
              class="ml-1 text-sm font-normal text-muted"
            >owed</span>
            <span :if={@account.type == "Investment"} class="ml-2 text-sm font-normal text-muted">{money(
              @account.cash_balance
            )} in cash</span>
          </p>
        </div>
        <.period_links selected={@period} path_for={&~p"/accounts/#{@account.id}?#{%{period: &1}}"} />
      </header>
      <.line_chart
        id="balance-chart"
        label={"Balance of #{@account.name} over time"}
        class="mt-3 h-40"
        lines={[
          %{
            points:
              Enum.map(
                @history,
                &%{label: short_date(&1.date), value: &1.value, text: money(&1.value)}
              ),
            class: "text-accent"
          }
        ]}
      />

      <.section :if={@holdings != []} title="Holdings" class="mt-6">
        <:actions><span class="text-muted">as of {short_date(hd(@holdings).date)}</span></:actions>
        <table class="w-full">
          <thead>
            <tr class="text-muted">
              <th class="text-left font-normal">Security</th>
              <th class="hidden text-right font-normal sm:table-cell">Quantity</th>
              <th class="hidden text-right font-normal sm:table-cell">Price</th>
              <th class="hidden text-right font-normal sm:table-cell">Average cost</th>
              <th class="text-right font-normal">Value</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={holding <- @holdings} class="border-t border-line">
              <td class="py-1 pr-3">
                <span class="font-medium">{holding.ticker}</span>
                <span class="ml-1 text-muted">{holding.name}</span>
              </td>
              <td class="hidden py-1 text-right sm:table-cell">{quantity(holding.qty)}</td>
              <td class="hidden py-1 text-right sm:table-cell">{money(holding.price)}</td>
              <td class="hidden py-1 text-right sm:table-cell">
                {if holding.cost_basis, do: money(holding.cost_basis), else: "–"}
              </td>
              <td class="py-1 text-right">{money(holding.amount)}</td>
            </tr>
          </tbody>
        </table>
      </.section>

      <.section title="Activity" class="mt-6">
        <.entries_table entries={@entries} />
        <.page_links
          page={@page}
          has_next_page={@has_next_page}
          path_for={&~p"/accounts/#{@account.id}?#{%{period: @period, page: &1}}"}
        />
      </.section>
      <.live_component
        :if={@editing_id}
        module={TransactionPanel}
        id="transaction-panel"
        transaction_id={@editing_id}
        categories={@categories}
      />
    </Layouts.app>
    """
  end
end
