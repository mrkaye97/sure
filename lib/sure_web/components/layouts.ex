defmodule SureWeb.Layouts do
  use SureWeb, :html

  embed_templates "layouts/*"

  attr :current_page, :atom, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="border-b border-line">
      <nav class="mx-auto flex max-w-6xl flex-wrap items-center gap-x-5 gap-y-1 px-4 py-2">
        <span class="font-semibold">Sure</span>
        <.nav_link to={~p"/"} current={@current_page == :dashboard}>Dashboard</.nav_link>
        <.nav_link to={~p"/transactions"} current={@current_page == :transactions}>Transactions</.nav_link>
        <.nav_link to={~p"/budgets"} current={@current_page == :budgets}>Budgets</.nav_link>
        <.nav_link to={~p"/bills"} current={@current_page == :bills}>Bills</.nav_link>
        <.nav_link to={~p"/retirement"} current={@current_page == :retirement}>Retirement</.nav_link>
        <.nav_link to={~p"/categories"} current={@current_page == :categories}>Categories</.nav_link>
        <.nav_link to={~p"/rules"} current={@current_page == :rules}>Rules</.nav_link>
        <.nav_link to={~p"/import"} current={@current_page == :import}>Import</.nav_link>
        <.nav_link to={~p"/banks"} current={@current_page == :banks}>Banks</.nav_link>
        <.link href={~p"/sign-out"} method="delete" class="ml-auto text-muted hover:text-text">Sign out</.link>
      </nav>
    </header>
    <main class="mx-auto max-w-6xl px-4 py-5">{render_slot(@inner_block)}</main>
    <p
      id="connection-lost"
      role="status"
      hidden
      phx-disconnected={JS.show()}
      phx-connected={JS.hide()}
      class="fixed right-4 bottom-4 rounded border border-line bg-surface px-3 py-1.5"
    >
      Connection lost. Reconnecting…
    </p>
    """
  end

  attr :to, :string, required: true
  attr :current, :boolean, required: true
  slot :inner_block, required: true

  defp nav_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@current && "page"}
      class="text-muted hover:text-text aria-[current=page]:text-text aria-[current=page]:font-medium"
    >{render_slot(@inner_block)}</.link>
    """
  end
end
