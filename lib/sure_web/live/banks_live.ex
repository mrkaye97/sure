defmodule SureWeb.BanksLive do
  use SureWeb, :live_view

  alias Sure.{Banks, Sync}

  @check_every_ms 2000

  def mount(_params, session, socket) do
    socket =
      socket
      |> assign(page_title: "Banks", user_id: session["user_id"], error: nil)
      |> assign(sync_enabled: Sync.enabled?())
      |> load()

    {:ok, socket}
  end

  def handle_event("sync", _params, socket) do
    {:ok, _} = Sync.start()
    {:noreply, load(socket)}
  end

  def handle_event("add", _params, socket) do
    {:noreply, open_plaid(socket, Banks.link_token_to_add(socket.assigns.user_id), nil)}
  end

  def handle_event("reconnect", %{"id" => id}, socket) do
    token = Banks.link_token_to_reconnect(socket.assigns.user_id, id)
    {:noreply, open_plaid(socket, token, id)}
  end

  def handle_event("plaid_finished", %{"bank_id" => nil} = params, socket) do
    case Banks.add(params["public_token"], params["name"]) do
      :ok -> handle_event("sync", %{}, socket)
      {:error, reason} -> {:noreply, assign(socket, error: "Couldn't add the bank: #{reason}")}
    end
  end

  def handle_event("plaid_finished", %{"bank_id" => bank_id}, socket) do
    Banks.mark_as_reconnected(bank_id)
    handle_event("sync", %{}, socket)
  end

  def handle_info(:check_status, socket), do: {:noreply, load(socket)}

  defp open_plaid(socket, {:ok, token}, bank_id) do
    socket |> assign(error: nil) |> push_event("open-plaid", %{token: token, bank_id: bank_id})
  end

  defp open_plaid(socket, {:error, reason}, _bank_id),
    do: assign(socket, error: "Couldn't reach Plaid: #{reason}")

  defp load(socket) do
    status = Sync.status()

    if status.running and connected?(socket),
      do: Process.send_after(self(), :check_status, @check_every_ms)

    assign(socket, banks: Banks.list(), status: status)
  end

  defp failed?(bank, status) do
    not status.running and status.last_started_at != nil and
      NaiveDateTime.before?(bank.updated_at, status.last_started_at)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:banks}>
      <div id="banks" phx-hook=".PlaidLink" class="max-w-2xl">
        <header class="mb-3 flex items-baseline gap-4">
          <h1 class="mr-auto font-semibold">Banks</h1>
          <span :if={@status.running} role="status" class="text-muted">Syncing…</span>
          <button
            :if={@sync_enabled and not @status.running}
            type="button"
            phx-click="sync"
            class="button-link"
          >
            Sync now
          </button>
          <button :if={@sync_enabled} type="button" phx-click="add" class="button-link">Add bank</button>
        </header>
        <p :if={not @sync_enabled} class="mb-3 text-muted">
          Syncing is turned off in this copy of the app.
        </p>
        <.error_message message={@error} />
        <ul>
          <li :for={bank <- @banks} class="flex items-baseline gap-4 border-t border-line py-2">
            <div class="mr-auto">
              <div class="font-medium">{bank.name}</div>
              <div class="text-muted">{Enum.join(bank.accounts, ", ")}</div>
            </div>
            <span :if={bank.status == "requires_update"} class="text-negative">Sign in again</span>
            <span :if={bank.status == "good" and failed?(bank, @status)} class="text-negative">
              Last sync failed
            </span>
            <button
              :if={@sync_enabled and bank.status == "requires_update"}
              type="button"
              phx-click="reconnect"
              phx-value-id={bank.id}
              class="button-link"
            >Reconnect</button>
            <time
              id={"synced-#{bank.id}"}
              datetime={"#{NaiveDateTime.to_iso8601(bank.updated_at)}Z"}
              phx-hook=".LocalTime"
              phx-update="ignore"
              class="whitespace-nowrap text-muted"
            ></time>
          </li>
        </ul>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
        export default {
          mounted() { this.show() },
          updated() { this.show() },
          show() {
            const options = {month: "short", day: "numeric", hour: "numeric", minute: "2-digit"}
            this.el.textContent = new Date(this.el.dateTime).toLocaleString("en-US", options)
          }
        }
      </script>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".PlaidLink">
        const loadPlaid = () => window.Plaid ? Promise.resolve() : new Promise((resolve, reject) => {
          const script = document.createElement("script")
          script.src = "https://cdn.plaid.com/link/v2/stable/link-initialize.js"
          script.onload = resolve
          script.onerror = reject
          document.head.append(script)
        })
        export default {
          mounted() {
            this.handleEvent("open-plaid", async ({token, bank_id}) => {
              await loadPlaid()
              window.Plaid.create({
                token,
                onSuccess: (public_token, metadata) =>
                  this.pushEvent("plaid_finished", {bank_id, public_token, name: metadata.institution?.name})
              }).open()
            })
          }
        }
      </script>
    </Layouts.app>
    """
  end
end
