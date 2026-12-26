defmodule SureWeb.TransactionsLive do
  use SureWeb, :live_view

  alias Sure.{Accounts, Categories, TransactionEditing, Transactions}
  alias Sure.Transactions.Filters
  alias SureWeb.{PageNumber, TransactionPanel}

  @page_size 100

  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Transactions",
       accounts: Accounts.list_open_accounts(),
       categories: Categories.list(),
       editing_id: nil
     )}
  end

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       filters: Filters.from_params(params),
       page: PageNumber.from_params(params),
       selected_ids: MapSet.new()
     )
     |> load_transactions()}
  end

  defp load_transactions(socket) do
    %{filters: filters, page: page} = socket.assigns
    transactions = Transactions.list(filters, @page_size + 1, (page - 1) * @page_size)

    assign(socket,
      totals: Transactions.totals(filters),
      transactions: Enum.take(transactions, @page_size),
      has_next_page: length(transactions) > @page_size
    )
  end

  def handle_event("filter", params, socket) do
    {:noreply,
     push_patch(socket, to: transactions_path(Filters.from_params(params)), replace: true)}
  end

  def handle_event("edit_transaction", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_event("toggle_selected", %{"id" => id}, socket) do
    {:noreply, update(socket, :selected_ids, &MapSet.symmetric_difference(&1, MapSet.new([id])))}
  end

  def handle_event("select_page", _params, socket) do
    {:noreply, assign(socket, selected_ids: MapSet.new(socket.assigns.transactions, & &1.id))}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, assign(socket, selected_ids: MapSet.new())}
  end

  def handle_event("set_category", %{"category_id" => category_id}, socket) do
    category_id = if category_id != "uncategorized", do: category_id
    TransactionEditing.set_category(MapSet.to_list(socket.assigns.selected_ids), category_id)
    {:noreply, socket |> assign(selected_ids: MapSet.new()) |> load_transactions()}
  end

  def handle_info({TransactionPanel, {:edit, id}}, socket) do
    {:noreply, assign(socket, editing_id: id)}
  end

  def handle_info({TransactionPanel, :saved}, socket), do: {:noreply, load_transactions(socket)}

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:transactions}>
      <h1 class="sr-only">Transactions</h1>
      <form
        id="transaction-filters"
        phx-change="filter"
        phx-submit="filter"
        class="flex flex-wrap items-center gap-2"
      >
        <input
          type="search"
          name="search"
          value={@filters.search}
          placeholder="Search names and notes"
          aria-label="Search"
          phx-debounce="200"
          class="field w-56"
        />
        <.filter_select
          name="account_id"
          label="All accounts"
          selected={@filters.account_id}
          options={Enum.map(@accounts, &{&1.id, &1.name})}
        />
        <.filter_select
          name="category_id"
          label="All categories"
          selected={@filters.category_id}
          options={[
            {"uncategorized", "Uncategorized"} | Enum.map(@categories, &{&1.id, &1.full_name})
          ]}
        />
        <.filter_select
          name="type"
          label="All types"
          selected={@filters.type}
          options={[{"expense", "Expenses"}, {"income", "Income"}, {"transfer", "Transfers"}]}
        />
        <input type="date" name="from" value={@filters.from} aria-label="From" class="field" />
        <input type="date" name="to" value={@filters.to} aria-label="To" class="field" />
        <.filter_select
          name="sort"
          label="Newest first"
          selected={@filters.sort}
          options={[
            {"date_asc", "Oldest first"},
            {"amount_desc", "Largest amount first"},
            {"amount_asc", "Smallest amount first"},
            {"name_asc", "Name (A–Z)"},
            {"name_desc", "Name (Z–A)"}
          ]}
        />
        <.link
          :if={@filters != %Filters{sort: @filters.sort}}
          patch={transactions_path(%Filters{sort: @filters.sort})}
          class="text-muted hover:text-text"
        >Clear</.link>
      </form>
      <div class="my-3 flex min-h-7 flex-wrap items-center gap-3 text-muted">
        <p id="transaction-totals">
          {@totals.count} transactions · {money(@totals.income)} in · {money(@totals.expenses)} out
        </p>
        <button
          :if={@transactions != [] and MapSet.size(@selected_ids) == 0}
          type="button"
          phx-click="select_page"
          class="button-link ml-auto"
        >Select page</button>
        <form
          :if={MapSet.size(@selected_ids) > 0}
          id="selected-transactions"
          phx-submit="set_category"
          class="ml-auto flex items-center gap-2"
        >
          <span class="whitespace-nowrap">{MapSet.size(@selected_ids)} selected</span>
          <select name="category_id" aria-label="New category" required class="field w-44">
            <option value="">Set category…</option>
            <option value="uncategorized">Uncategorized</option>
            <option :for={category <- @categories} value={category.id}>{category.full_name}</option>
          </select>
          <button class="button">Apply</button>
          <button type="button" phx-click="clear_selection" class="button-link">Clear</button>
        </form>
      </div>
      <.entries_table entries={@transactions} show_account selected_ids={@selected_ids} />
      <.page_links
        page={@page}
        has_next_page={@has_next_page}
        path_for={&transactions_path(@filters, &1)}
      />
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

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :selected, :string, required: true
  attr :options, :list, required: true

  defp filter_select(assigns) do
    ~H"""
    <select name={@name} aria-label={@label} class="field w-44">
      <option value="">{@label}</option>
      <option :for={{value, text} <- @options} value={value} selected={value == @selected}>
        {text}
      </option>
    </select>
    """
  end

  defp transactions_path(filters), do: ~p"/transactions?#{Filters.to_params(filters)}"

  defp transactions_path(filters, page) do
    ~p"/transactions?#{Map.put(Filters.to_params(filters), "page", page)}"
  end
end
