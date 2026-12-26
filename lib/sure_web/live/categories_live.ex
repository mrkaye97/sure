defmodule SureWeb.CategoriesLive do
  use SureWeb, :live_view

  alias Sure.Categories

  @new_category %{id: "new", name: "", color: "#4da568", parent_id: nil}

  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Categories", deleting_id: nil) |> load()}
  end

  def handle_event("new", _params, socket) do
    {:noreply, assign(socket, editing: @new_category, deleting_id: nil, error: nil)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    category = Enum.find(socket.assigns.categories, &(&1.id == id))
    {:noreply, assign(socket, editing: category, deleting_id: nil, error: nil)}
  end

  def handle_event("ask_delete", %{"id" => id}, socket) do
    {:noreply, assign(socket, editing: nil, deleting_id: id, error: nil)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, deleting_id: nil, error: nil)}
  end

  def handle_event("save", params, socket) do
    result =
      case socket.assigns.editing do
        %{id: "new"} -> Categories.create(params)
        %{id: id} -> Categories.update(id, params)
      end

    {:noreply, show_result(socket, result)}
  end

  def handle_event("delete", %{"replacement_id" => replacement_id}, socket) do
    replacement_id = if replacement_id != "", do: replacement_id
    {:noreply, show_result(socket, Categories.delete(socket.assigns.deleting_id, replacement_id))}
  end

  defp show_result(socket, {:ok, _}), do: socket |> assign(deleting_id: nil) |> load()
  defp show_result(socket, {:error, message}), do: assign(socket, error: message)

  defp load(socket), do: assign(socket, categories: Categories.list(), editing: nil, error: nil)

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:categories}>
      <div class="max-w-2xl">
        <.page_header title="Categories">
          <:actions>
            <button type="button" phx-click="new" class="button">New category</button>
          </:actions>
        </.page_header>
        <.category_form
          :if={@editing && @editing.id == "new"}
          category={@editing}
          categories={@categories}
          error={@error}
        />
        <ul>
          <li :for={category <- @categories}>
            <.category_form
              :if={@editing && @editing.id == category.id}
              category={category}
              categories={@categories}
              error={@error}
            />
            <form
              :if={@deleting_id == category.id}
              id="delete-category"
              phx-submit="delete"
              class="flex flex-wrap items-center gap-2 py-2"
            >
              <span>Delete {category.name} and move everything in it to</span>
              <div class="w-52">
                <.category_select
                  name="replacement_id"
                  label="Move to"
                  categories={Enum.reject(@categories, &(&1.id == category.id))}
                />
              </div>
              <button class="button text-negative">Delete</button>
              <button type="button" phx-click="cancel" class="button-link">Cancel</button>
              <.error_message message={@error} />
            </form>
            <div
              :if={@deleting_id != category.id and (@editing == nil or @editing.id != category.id)}
              class={["flex items-center gap-4 py-1.5 font-medium", category.parent_id && "pl-10"]}
            >
              <.category name={category.name} color={category.color} />
              <.link
                navigate={~p"/transactions?#{%{category_id: category.id}}"}
                class="ml-auto font-normal text-muted hover:text-text"
              >{category.transaction_count}</.link>
              <button
                type="button"
                phx-click="edit"
                phx-value-id={category.id}
                class="button-link font-normal"
              >Edit</button>
              <button
                type="button"
                phx-click="ask_delete"
                phx-value-id={category.id}
                class="button-link font-normal"
              >Delete</button>
            </div>
          </li>
        </ul>
      </div>
    </Layouts.app>
    """
  end

  attr :category, :map, required: true
  attr :categories, :list, required: true
  attr :error, :string, required: true

  defp category_form(assigns) do
    ~H"""
    <form id="category-form" phx-submit="save" class="flex flex-wrap items-center gap-2 py-2">
      <input
        :if={@category.parent_id == nil}
        type="color"
        name="color"
        value={@category.color}
        aria-label="Colour"
        class="h-7.5 w-9"
      />
      <input
        name="name"
        value={@category.name}
        placeholder="Name"
        aria-label="Name"
        required
        autofocus
        class="field w-48"
      />
      <div class="w-48">
        <.category_select
          name="parent_id"
          label="Parent"
          empty_label="No parent"
          selected={@category.parent_id}
          categories={Enum.filter(@categories, &(&1.parent_id == nil and &1.id != @category.id))}
        />
      </div>
      <button class="button-primary">Save</button>
      <button type="button" phx-click="cancel" class="button-link">Cancel</button>
      <.error_message message={@error} />
    </form>
    """
  end
end
