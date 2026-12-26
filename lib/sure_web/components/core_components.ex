defmodule SureWeb.CoreComponents do
  use Phoenix.Component

  import SureWeb.CategoryIcon
  import SureWeb.Format

  alias Sure.Budgets

  attr :title, :string, required: true
  slot :inner_block, doc: "shown right after the title"
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="mb-4 flex items-center gap-3">
      <h1 class="text-2xl font-bold">{@title}</h1>
      {render_slot(@inner_block)}
      <div :if={@actions != []} class="ml-auto flex shrink-0 items-center gap-2">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  attr :previous, :string, required: true
  attr :next, :any, required: true, doc: "nil or false to leave the link out"

  def month_links(assigns) do
    ~H"""
    <nav aria-label="Month" class="flex gap-1">
      <.link patch={@previous} aria-label="Previous month" class="rounded-md bg-line px-2.5 py-1">←</.link>
      <.link :if={@next} patch={@next} aria-label="Next month" class="rounded-md bg-line px-2.5 py-1">→</.link>
    </nav>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :class, :any, default: nil, doc: "for the value"
  slot :inner_block, doc: "a note under the value"

  def figure(assigns) do
    ~H"""
    <div>
      <dt class="text-muted">{@label}</dt>
      <dd class={["text-2xl font-semibold", @class]}>{@value}</dd>
      <dd :if={@inner_block != []} class="text-muted">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :category, :map, required: true, doc: "a category of `Sure.Budgets.get/1`"

  def budget_bar(assigns) do
    %{left: left, spent: spent, available: available} = assigns.category
    is_over = Decimal.negative?(left)

    assigns =
      assign(assigns,
        is_over: is_over,
        colored:
          if(is_over,
            do: percent_of(available, spent),
            else: Budgets.percent_used(assigns.category)
          )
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

  attr :title, :string, required: true
  attr :class, :string, default: nil
  slot :actions
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={@class}>
      <header class="mb-2 flex items-baseline justify-between gap-4">
        <h2 class="text-base font-semibold">{@title}</h2>
        {render_slot(@actions)}
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :selected, :string, required: true
  attr :path_for, :any, required: true, doc: "a function from a period key to a path"

  def period_links(assigns) do
    ~H"""
    <nav aria-label="Period" class="flex gap-1">
      <.link
        :for={{key, label} <- SureWeb.Period.labels()}
        patch={@path_for.(key)}
        aria-current={key == @selected && "true"}
        class="rounded-md px-2 py-1 text-muted hover:text-text aria-[current=true]:bg-line aria-[current=true]:font-medium aria-[current=true]:text-text"
      >{label}</.link>
    </nav>
    """
  end

  attr :entries, :list, required: true
  attr :show_account, :boolean, default: false
  attr :selected_ids, :any, default: nil, doc: "a MapSet, to show a checkbox on every row"

  def entries_table(assigns) do
    ~H"""
    <p :if={@entries == []} class="py-6 text-center text-muted">No transactions found.</p>
    <table :if={@entries != []} class="w-full table-fixed">
      <thead class="max-sm:hidden">
        <tr class="text-left text-muted">
          <th :if={@selected_ids} class="w-7"><span class="sr-only">Select</span></th>
          <th class="w-26 pb-1 font-normal">Date</th>
          <th class="pb-1 font-normal">Name</th>
          <th class="hidden w-52 pb-1 font-normal sm:table-cell">Category</th>
          <th :if={@show_account} class="hidden w-48 pb-1 font-normal md:table-cell">Account</th>
          <th class="w-28 pb-1 text-right font-normal">Amount</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={entry <- @entries} class={["h-10.5", entry.excluded && "text-muted"]}>
          <td :if={@selected_ids} class="w-7 py-1.5">
            <input
              type="checkbox"
              id={"select-#{entry.id}"}
              checked={entry.id in @selected_ids}
              phx-click="toggle_selected"
              phx-value-id={entry.id}
              aria-label={"Select #{entry.name}"}
            />
          </td>
          <td class="hidden w-26 py-1.5 whitespace-nowrap text-muted sm:table-cell">
            {short_date(entry.date)}
          </td>
          <td class="truncate py-1.5 pr-3" title={entry.name}>
            <button
              :if={entry.type == "Transaction"}
              type="button"
              phx-click="edit_transaction"
              phx-value-id={entry.id}
              class="cursor-pointer font-medium hover:underline"
            >{entry.name}</button>
            <span :if={entry.type != "Transaction"}>{entry.name}</span>
            <span :for={note <- entry_notes(entry)} class="ml-1 text-xs text-muted">{note}</span>
            <p class="truncate text-xs text-muted sm:hidden">
              {[short_date(entry.date), entry.category_name] |> Enum.filter(& &1) |> Enum.join(" · ")}
            </p>
          </td>
          <td class="hidden truncate py-1.5 pr-3 sm:table-cell">
            <.category name={entry.category_name} color={entry.category_color} />
          </td>
          <td :if={@show_account} class="hidden truncate py-1.5 pr-3 md:table-cell">
            <.link navigate={"/accounts/#{entry.account_id}"} class="text-muted hover:text-text">{entry.account_name}</.link>
          </td>
          <td class={["w-28 py-1.5 text-right font-medium", money_in?(entry) && "text-positive"]}>
            {entry_amount(entry)}
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :name, :string, required: true
  attr :color, :string, required: true

  def category(assigns) do
    ~H"""
    <span :if={@name} class="inline-flex items-center gap-2.5">
      <.category_icon name={@name} color={@color} />{@name}
    </span>
    """
  end

  attr :message, :string, required: true

  def error_message(assigns) do
    ~H"""
    <p :if={@message} role="alert" class="text-negative">{@message}</p>
    """
  end

  attr :name, :string, required: true
  attr :categories, :list, required: true
  attr :selected, :string, default: nil
  attr :empty_label, :string, default: "Uncategorized"
  attr :label, :string, default: "Category"
  attr :rest, :global, include: ~w(disabled required form)

  def category_select(assigns) do
    ~H"""
    <select name={@name} aria-label={@label} class="field w-full" {@rest}>
      <option value="">{@empty_label}</option>
      <option
        :for={category <- @categories}
        value={category.id}
        selected={category.id == @selected}
      >
        {category.full_name}
      </option>
    </select>
    """
  end

  attr :page, :integer, required: true
  attr :has_next_page, :boolean, required: true
  attr :path_for, :any, required: true, doc: "a function from a page number to a path"

  def page_links(assigns) do
    ~H"""
    <nav
      :if={@page > 1 or @has_next_page}
      aria-label="Pages"
      class="mt-4 flex justify-between"
    >
      <span><.link :if={@page > 1} patch={@path_for.(@page - 1)} class="accent-link">← Newer</.link></span>
      <span class="text-muted">Page {@page}</span>
      <span><.link :if={@has_next_page} patch={@path_for.(@page + 1)} class="accent-link">Older →</.link></span>
    </nav>
    """
  end

  defp entry_notes(%{type: "Trade"}), do: ["trade"]
  defp entry_notes(%{type: "Valuation"}), do: ["balance set"]

  defp entry_notes(entry) do
    kind =
      case entry.kind do
        "funds_movement" -> "transfer"
        "cc_payment" -> "card payment"
        "investment_contribution" -> "contribution"
        "one_time" -> "one-time"
        "standard" -> nil
      end

    Enum.reject(
      [kind, entry.pending && "pending", entry.excluded && "excluded"],
      &(&1 in [nil, false])
    )
  end

  # A valuation's amount is a balance. Every other amount is positive when
  # money leaves the account.
  defp entry_amount(%{type: "Valuation"} = entry), do: money(entry.amount)
  defp entry_amount(entry), do: entry.amount |> Decimal.negate() |> signed_money()

  defp money_in?(%{type: "Valuation"}), do: false
  defp money_in?(entry), do: Decimal.negative?(entry.amount)
end
