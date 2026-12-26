defmodule SureWeb.CategoryIcon do
  use Phoenix.Component

  @paths %{
    "Education" => "M2 9l10-5 10 5-10 5zM6 11.5v5c3 2.5 9 2.5 12 0v-5",
    "Entertainment" => "M4 5h16v14H4zM10 9l5 3-5 3z",
    "Fees" => "M6 3h12v18l-3-2-3 2-3-2-3 2zM9 8h6M9 12h6",
    "Food & Drink" => "M7 3v18M4 3v5a3 3 0 0 0 6 0V3M17 21V3c-2.5 1.5-3.5 4.5-3.5 8.5H17",
    "Gifts & Donations" =>
      "M4 9h16v4H4zM6 13v8h12v-8M12 9v12M12 9C9 9 7 7 8 5s4 0 4 4c0-4 3-6 4-4s-1 4-4 4",
    "Groceries" => "M3 4h2l2.4 11h10.2L20 7.5H6M9 19.5h.01M17 19.5h.01",
    "Healthcare" => "M12 20S4 15 4 9.2A4.2 4.2 0 0 1 12 7a4.2 4.2 0 0 1 8 2.2C20 15 12 20 12 20z",
    "Home Improvement" => "M4 5h13v5H4zM17 7h3v6h-9v3M9.5 16h3v5h-3z",
    "Income" => "M12 4v12M7 11l5 5 5-5M4 20h16",
    "Insurance" => "M12 3l8 3v6c0 5-4 8-8 9-4-1-8-4-8-9V6z",
    "Mortgage / Rent" => "M4 11l8-7 8 7v9h-5v-6H9v6H4z",
    "Personal Care" => "M12 8a4 4 0 1 0 0-.01M5 21c0-5 3-8 7-8s7 3 7 8",
    "Reimbursement" => "M9 5L4 10l5 5M4 10h10a6 6 0 0 1 0 12h-3",
    "Savings & Investments" => "M4 4v16h16M7 15l4-4 3 3 5-6",
    "Investment Contributions" => "M4 4v16h16M7 15l4-4 3 3 5-6",
    "Services" => "M4 8h16v12H4zM9 8V5h6v3M4 13h16",
    "Shopping" => "M5 8h14l1 12H4zM9 8V7a3 3 0 0 1 6 0v1",
    "Software & Tech" => "M4 5h16v11H4zM9 20h6M12 16v4",
    "Sports & Fitness" => "M7 7v10M17 7v10M4 9v6M20 9v6M7 12h10",
    "Subscriptions" =>
      "M4 11V9a3 3 0 0 1 3-3h12M16 3l3 3-3 3M20 13v2a3 3 0 0 1-3 3H5M8 21l-3-3 3-3",
    "Taxes" => "M6 3h9l4 4v14H6zM9 17l6-7M9.5 10.5h.01M14.5 16.5h.01",
    "Transportation" => "M5 5h14v12H5zM5 11h14M8 17v2.5M16 17v2.5M8.5 14h.01M15.5 14h.01",
    "Travel" => "M3 13l18-8-6 16-3-7zM12 14l9-9",
    "Utilities" => "M13 3L5 14h6l-1 7 8-11h-6z"
  }
  @path_for_other_names "M4 4h8l8 8-8 8-8-8zM8 8h.01"
  @path_for_no_category "M9 9a3 3 0 1 1 4 2.8c-.7.4-1 .9-1 1.7M12 17h.01"

  attr :name, :string, default: nil, doc: "the top-level category's name, or nil without one"
  attr :color, :string, default: nil

  def category_icon(assigns) do
    path =
      if assigns.name,
        do: Map.get(@paths, assigns.name, @path_for_other_names),
        else: @path_for_no_category

    assigns = assign(assigns, path: path, color: assigns.color || "var(--color-muted)")

    ~H"""
    <span
      class="inline-flex size-7.5 shrink-0 items-center justify-center rounded-lg"
      style={"background: color-mix(in srgb, #{@color} 25%, var(--color-line)); color: color-mix(in srgb, #{@color} 45%, var(--color-text))"}
    >
      <svg
        viewBox="0 0 24 24"
        class="size-4 fill-none stroke-current stroke-[1.8]"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        <path d={@path} />
      </svg>
    </span>
    """
  end
end
