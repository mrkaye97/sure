defmodule SureWeb.ImportLive do
  use SureWeb, :live_view

  alias Sure.{Accounts, CsvImport}

  @columns [date: "Date", amount: "Amount", name: "Name", category: "Category", notes: "Notes"]

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Import",
       accounts: Accounts.list_open_accounts(),
       imports: CsvImport.list_imports(),
       columns: @columns
     )
     |> reset()
     |> allow_upload(:csv,
       accept: ~w(.csv .txt),
       max_file_size: 10_000_000,
       auto_upload: true,
       progress: &handle_progress/3
     )}
  end

  defp reset(socket),
    do:
      assign(socket,
        file: nil,
        settings: nil,
        account_id: nil,
        preview: nil,
        message: nil,
        error: nil
      )

  defp handle_progress(:csv, entry, socket) do
    if entry.done? do
      text =
        consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

      case CsvImport.read(text) do
        {:ok, file} ->
          {:noreply,
           socket
           |> reset()
           |> assign(file: file, settings: CsvImport.guess_settings(file))
           |> preview()}

        {:error, message} ->
          {:noreply, socket |> reset() |> assign(error: message)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("choose_file", _params, socket), do: {:noreply, socket}

  def handle_event("change_settings", params, socket) do
    columns =
      Map.new(@columns, fn {field, _} ->
        {field, if(params["#{field}"] != "", do: params["#{field}"])}
      end)

    settings =
      Map.merge(columns, %{
        date_order: params["date_order"],
        money_in_is_positive: params["money_in_is_positive"] == "true"
      })

    {:noreply,
     socket
     |> assign(
       settings: settings,
       account_id: if(params["account_id"] != "", do: params["account_id"])
     )
     |> preview()}
  end

  def handle_event("cancel", _params, socket), do: {:noreply, reset(socket)}

  def handle_event("import", _params, socket) do
    %{preview: preview, account_id: account_id} = socket.assigns
    {:ok, _} = CsvImport.import(account_id, Enum.map(preview.matched, &elem(&1, 0)))

    {:noreply,
     socket
     |> reset()
     |> assign(
       imports: CsvImport.list_imports(),
       message: "Added #{preview.new_count} transactions."
     )}
  end

  def handle_event("undo", %{"id" => id}, socket) do
    {:ok, _} = CsvImport.undo(id)

    {:noreply,
     socket |> reset() |> assign(imports: CsvImport.list_imports(), message: "Import undone.")}
  end

  defp preview(socket) do
    %{file: file, settings: settings, account_id: account_id} = socket.assigns
    {transactions, errors} = CsvImport.parse(file, settings)

    matched =
      if account_id,
        do: CsvImport.match_existing(account_id, transactions),
        else: Enum.map(transactions, &{&1, nil})

    assign(socket,
      preview: %{
        matched: matched,
        errors: errors,
        new_count: Enum.count(matched, fn {_, existing_id} -> existing_id == nil end),
        unknown_categories: CsvImport.unknown_categories(transactions)
      }
    )
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:import}>
      <.page_header title="Import transactions" />
      <p :if={@message} role="status" class="mb-3 text-positive">{@message}</p>
      <.error_message message={@error} />

      <form :if={@file == nil} id="upload-form" phx-change="choose_file" class="mb-6">
        <label class="block">
          <span class="mb-1 block text-muted">A CSV file with at least a date and an amount column</span>
          <.live_file_input
            upload={@uploads.csv}
            class="text-muted file:button file:mr-3 file:text-text"
          />
        </label>
        <p :for={entry <- @uploads.csv.entries} class="text-negative">
          <span :for={error <- upload_errors(@uploads.csv, entry)}>
            {if error == :too_large, do: "The file is larger than 10 MB.", else: "Choose a CSV file."}
          </span>
        </p>
      </form>

      <div :if={@file}>
        <form id="import-settings" phx-change="change_settings" phx-submit="import">
          <div class="mb-4 grid grid-cols-2 gap-2 sm:grid-cols-4">
            <.setting label="Account">
              <select name="account_id" required class="field w-full">
                <option value="">Choose an account</option>
                <option
                  :for={account <- @accounts}
                  value={account.id}
                  selected={account.id == @account_id}
                >
                  {account.name}
                </option>
              </select>
            </.setting>
            <.setting :for={{field, label} <- @columns} label={"#{label} column"}>
              <select name={field} class="field w-full">
                <option value="">None</option>
                <option
                  :for={column <- @file.header}
                  value={column}
                  selected={column == @settings[field]}
                >
                  {column}
                </option>
              </select>
            </.setting>
            <.setting label="Dates are written as">
              <select name="date_order" class="field w-full">
                <option
                  :for={order <- CsvImport.date_orders()}
                  value={order}
                  selected={order == @settings.date_order}
                >
                  {order}
                </option>
              </select>
            </.setting>
            <.setting label="Positive amounts are">
              <select name="money_in_is_positive" class="field w-full">
                <option value="true" selected={@settings.money_in_is_positive}>money in</option>
                <option value="false" selected={not @settings.money_in_is_positive}>money out</option>
              </select>
            </.setting>
          </div>

          <p class="mb-2">
            {@preview.new_count} new transactions<span :if={
              length(@preview.matched) > @preview.new_count
            }>
              · {length(@preview.matched) - @preview.new_count} already in this account
            </span><span
              :if={@preview.errors != []}
              class="text-negative"
            > · {length(@preview.errors)} rows can't be read and will be skipped</span>
          </p>
          <p :if={@preview.unknown_categories != []} class="mb-2 text-muted">
            Creates these categories: {Enum.join(@preview.unknown_categories, ", ")}
          </p>
          <ul :if={@preview.errors != []} class="mb-2 text-negative">
            <li :for={{number, message} <- Enum.take(@preview.errors, 3)}>Row {number}: {message}</li>
          </ul>

          <div class="mb-3 flex items-center gap-3">
            <button class="button-primary" phx-disable-with="Importing…">Import</button>
            <button type="button" phx-click="cancel" class="button-link">Cancel</button>
          </div>
        </form>

        <table class="mt-7 mb-9 w-full">
          <caption class="pb-1 text-left text-base font-semibold">The first rows</caption>
          <tbody>
            <tr
              :for={{transaction, existing_id} <- Enum.take(@preview.matched, 10)}
              class={existing_id && "text-muted"}
            >
              <td class="py-1.5 pr-3 whitespace-nowrap text-muted">{short_date(transaction.date)}</td>
              <td class="py-1.5 pr-3 font-medium">
                {transaction.name}<span :if={existing_id} class="ml-1 text-xs">already in this account</span>
              </td>
              <td class="hidden py-1.5 pr-3 sm:table-cell">{transaction.category}</td>
              <td class="py-1.5 text-right font-medium">
                {transaction.amount |> Decimal.negate() |> signed_money()}
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.section :if={@imports != []} title="Earlier imports" class="max-w-2xl">
        <ul>
          <li :for={import <- @imports} class="flex gap-4 py-1.5">
            <span class="text-muted">{short_date(import.created_at)}</span>
            <span class="font-medium">{import.account_name}</span>
            <span class="ml-auto">{import.transaction_count} transactions</span>
            <button
              type="button"
              phx-click="undo"
              phx-value-id={import.id}
              data-confirm={"Delete the #{import.transaction_count} transactions from this import? Your changes to them are lost too."}
              class="button-link"
            >Undo</button>
          </li>
        </ul>
      </.section>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp setting(assigns) do
    ~H"""
    <label class="block">
      <span class="text-muted">{@label}</span>
      {render_slot(@inner_block)}
    </label>
    """
  end
end
