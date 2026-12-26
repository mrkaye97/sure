defmodule SureWeb.CoreComponents do
  use Phoenix.Component

  import SureWeb.Format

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
      <thead class="sr-only sm:not-sr-only">
        <tr class="text-left text-muted">
          <th :if={@selected_ids} class="w-7"><span class="sr-only">Select</span></th>
          <th class="w-24 font-normal">Date</th>
          <th class="font-normal">Name</th>
          <th class="hidden w-44 font-normal sm:table-cell">Category</th>
          <th :if={@show_account} class="hidden w-48 font-normal md:table-cell">Account</th>
          <th class="w-28 text-right font-normal">Amount</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={entry <- @entries} class={["border-t border-line", entry.excluded && "text-muted"]}>
          <td :if={@selected_ids} class="w-7 py-1">
            <input
              type="checkbox"
              id={"select-#{entry.id}"}
              checked={entry.id in @selected_ids}
              phx-click="toggle_selected"
              phx-value-id={entry.id}
              aria-label={"Select #{entry.name}"}
            />
          </td>
          <td class="w-24 py-1 whitespace-nowrap text-muted">{short_date(entry.date)}</td>
          <td class="truncate py-1 pr-3" title={entry.name}>
            <button
              :if={entry.type == "Transaction"}
              type="button"
              phx-click="edit_transaction"
              phx-value-id={entry.id}
              class="cursor-pointer hover:underline"
            >{entry.name}</button>
            <span :if={entry.type != "Transaction"}>{entry.name}</span>
            <span :for={note <- entry_notes(entry)} class="ml-1 text-xs text-muted">{note}</span>
          </td>
          <td class="hidden truncate py-1 pr-3 sm:table-cell">
            <.category name={entry.category_name} color={entry.category_color} />
          </td>
          <td :if={@show_account} class="hidden truncate py-1 pr-3 md:table-cell">
            <.link navigate={"/accounts/#{entry.account_id}"} class="text-muted hover:text-text">{entry.account_name}</.link>
          </td>
          <td class={["w-28 py-1 text-right", money_in?(entry) && "text-positive"]}>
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
    <span :if={@name} class="inline-flex items-center gap-1.5">
      <span class="size-2 shrink-0 rounded-full" style={"background: #{@color}"}></span>{@name}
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
      class="mt-3 flex justify-between border-t border-line pt-2"
    >
      <span><.link :if={@page > 1} patch={@path_for.(@page - 1)}>← Newer</.link></span>
      <span class="text-muted">Page {@page}</span>
      <span><.link :if={@has_next_page} patch={@path_for.(@page + 1)}>Older →</.link></span>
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
