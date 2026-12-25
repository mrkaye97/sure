defmodule SureWeb.RulesLive do
  use SureWeb, :live_view

  alias Sure.{Accounts, Categories, RuleConditions, Rules}

  @type_labels %{
    "transaction_name" => "Name",
    "transaction_amount" => "Amount",
    "transaction_type" => "Type",
    "transaction_account" => "Account",
    "transaction_notes" => "Notes"
  }

  @operator_labels %{
    "like" => "contains",
    "not_like" => "doesn't contain",
    "starts_with" => "starts with",
    "ends_with" => "ends with",
    "=" => "is",
    "!=" => "is not",
    "matches_regex" => "matches the regular expression",
    "is_null" => "is empty",
    "is_not_null" => "is not empty",
    ">" => "is more than",
    ">=" => "is at least",
    "<" => "is less than",
    "<=" => "is at most"
  }

  @new_condition %{type: "transaction_name", operator: "like", value: ""}

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Rules",
       categories: Categories.list(),
       accounts: Accounts.list_open_accounts(),
       type_labels: @type_labels,
       operator_labels: @operator_labels,
       message: nil,
       editing: nil,
       error: nil
     )
     |> load()}
  end

  def handle_params(%{"name" => name} = params, _uri, socket) do
    actions =
      if params["category_id"] in [nil, ""],
        do: %{},
        else: %{"set_transaction_category" => params["category_id"]}

    {:noreply, start_editing(socket, new_rule(socket, name, actions))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  def handle_event("new", _params, socket) do
    {:noreply, start_editing(socket, new_rule(socket, "", %{}))}
  end

  def handle_event("edit", %{"id" => id}, socket),
    do: {:noreply, start_editing(socket, Rules.get(id))}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, editing: nil, error: nil)}

  def handle_event("change", params, socket) do
    {:noreply,
     socket
     |> assign(editing: rule_from_params(params, socket.assigns.editing))
     |> count_matches()}
  end

  def handle_event("add_condition", _params, socket) do
    {:noreply, update_groups(socket, &(&1 ++ [[@new_condition]]))}
  end

  def handle_event("add_alternative", %{"group" => group}, socket) do
    {:noreply,
     update_groups(
       socket,
       &List.update_at(&1, String.to_integer(group), fn g -> g ++ [@new_condition] end)
     )}
  end

  def handle_event("remove_condition", %{"group" => group, "index" => index}, socket) do
    {:noreply,
     socket
     |> update_groups(fn groups ->
       groups
       |> List.update_at(String.to_integer(group), &List.delete_at(&1, String.to_integer(index)))
       |> Enum.reject(&(&1 == []))
     end)
     |> count_matches()}
  end

  def handle_event("save", params, socket) do
    rule = rule_from_params(params, socket.assigns.editing)

    case Rules.save(rule) do
      {:ok, _} ->
        {:noreply, socket |> assign(editing: nil, error: nil, message: "Rule saved.") |> load()}

      {:error, message} ->
        {:noreply, assign(socket, editing: rule, error: message)}
    end
  end

  def handle_event("toggle_active", %{"id" => id}, socket) do
    rule = Enum.find(socket.assigns.rules, &(&1.id == id))
    Rules.set_active(id, not rule.active)
    {:noreply, load(socket)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    {:ok, _} = Rules.delete(id)
    {:noreply, socket |> assign(editing: nil) |> load()}
  end

  def handle_event("run", _params, socket) do
    changes = Rules.run()
    {:noreply, assign(socket, message: "Made #{changes |> Map.values() |> Enum.sum()} changes.")}
  end

  defp load(socket), do: assign(socket, rules: Rules.list())

  defp new_rule(socket, name, actions) do
    %{
      id: nil,
      name: name,
      position: length(socket.assigns.rules) + 1,
      effective_date: nil,
      groups: [[%{@new_condition | value: name}]],
      actions: actions
    }
  end

  defp start_editing(socket, rule) do
    socket |> assign(editing: rule, error: nil, message: nil) |> count_matches()
  end

  defp update_groups(socket, change) do
    update(socket, :editing, &%{&1 | groups: change.(&1.groups)})
  end

  defp count_matches(socket) do
    complete? = fn condition ->
      condition.value not in [nil, ""] and condition.operator != "matches_regex" and
        (condition.type != "transaction_amount" or match?({_, ""}, Decimal.parse(condition.value)))
    end

    rule = socket.assigns.editing

    count =
      if rule.groups != [] and rule.groups |> List.flatten() |> Enum.all?(complete?),
        do: rule |> Rules.matching_transaction_ids() |> MapSet.size()

    assign(socket, match_count: count)
  end

  defp rule_from_params(params, editing) do
    groups =
      for {_, group} <- in_order(params["groups"]) do
        for {_, condition} <- in_order(group) do
          operators = RuleConditions.operators(condition["type"])

          %{
            type: condition["type"],
            operator:
              if(condition["operator"] in operators,
                do: condition["operator"],
                else: hd(operators)
              ),
            value: String.trim(condition["value"] || "")
          }
        end
      end

    actions =
      for type <- [
            "set_transaction_category",
            "set_transaction_name",
            "set_investment_activity_label"
          ],
          value = String.trim(params[type] || ""),
          value != "",
          into: %{},
          do: {type, value}

    actions =
      if params["exclude_transaction"] == "true",
        do: Map.put(actions, "exclude_transaction", nil),
        else: actions

    name = String.trim(params["name"] || "")

    position =
      case Integer.parse(params["position"] || "") do
        {position, _} -> max(position, 1)
        :error -> editing.position
      end

    %{
      editing
      | name: if(name != "", do: name),
        position: position,
        groups: groups,
        actions: actions
    }
  end

  defp in_order(nil), do: []
  defp in_order(indexed), do: Enum.sort_by(indexed, fn {index, _} -> String.to_integer(index) end)

  defp built_in?(rule) do
    Enum.any?(["fill_similar_merchants", "bayes_categorize"], &Map.has_key?(rule.actions, &1))
  end

  defp describe_conditions(%{groups: []}, _assigns), do: "All transactions"

  defp describe_conditions(rule, assigns) do
    Enum.map_join(rule.groups, " and ", fn group ->
      text = Enum.map_join(group, " or ", &describe_condition(&1, assigns))
      if length(group) > 1 and length(rule.groups) > 1, do: "(#{text})", else: text
    end)
  end

  defp describe_condition(condition, assigns) do
    value =
      case condition.type do
        "transaction_account" -> name_of(assigns.accounts, condition.value, & &1.name)
        "transaction_amount" -> condition.value |> Decimal.new() |> money()
        "transaction_type" -> condition.value
        _ -> if condition.value, do: "“#{condition.value}”"
      end

    "#{String.downcase(@type_labels[condition.type])} #{@operator_labels[condition.operator]} #{value}"
  end

  defp describe_action({"set_transaction_category", id}, assigns),
    do: name_of(assigns.categories, id, & &1.full_name)

  defp describe_action({"set_transaction_name", name}, _), do: "rename to “#{name}”"
  defp describe_action({"exclude_transaction", _}, _), do: "exclude"
  defp describe_action({"set_investment_activity_label", label}, _), do: "label as #{label}"

  defp describe_action({"fill_similar_merchants", _}, _),
    do: "copy the merchant of nearly identical names"

  defp describe_action({"bayes_categorize", _}, _),
    do: "guess the category from earlier transactions"

  defp name_of(list, id, name) do
    case Enum.find(list, &(&1.id == id)) do
      nil -> "(deleted)"
      found -> name.(found)
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app current_page={:rules}>
      <header class="mb-3 flex items-baseline gap-4">
        <h1 class="font-semibold">Rules</h1>
        <p :if={@message} role="status" class="text-positive">{@message}</p>
        <button
          type="button"
          phx-click="run"
          phx-disable-with="Running…"
          class="button-link ml-auto"
        >Run now</button>
        <button type="button" phx-click="new" class="button-link">New rule</button>
      </header>
      <p class="mb-3 text-muted">
        Rules run in this order. The first rule that matches a transaction decides. Your own edits are never changed.
      </p>
      <.rule_form :if={@editing && @editing.id == nil} {assigns} />
      <ol>
        <li :for={rule <- @rules} class="border-t border-line">
          <.rule_form :if={@editing && @editing.id == rule.id} {assigns} />
          <div
            :if={@editing == nil or @editing.id != rule.id}
            class={["flex items-baseline gap-3 py-1", not rule.active && "text-faint"]}
          >
            <span class="w-6 shrink-0 text-right text-muted">{rule.position}</span>
            <p class="min-w-0">
              <span>{describe_conditions(rule, assigns)}</span>
              <span class="text-muted"> → {Enum.map_join(
                rule.actions,
                ", ",
                &describe_action(&1, assigns)
              )}</span>
            </p>
            <span class="ml-auto flex shrink-0 gap-3">
              <button
                type="button"
                phx-click="toggle_active"
                phx-value-id={rule.id}
                class="button-link"
              >
                {if rule.active, do: "Turn off", else: "Turn on"}
              </button>
              <button
                :if={not built_in?(rule)}
                type="button"
                phx-click="edit"
                phx-value-id={rule.id}
                class="button-link"
              >Edit</button>
            </span>
          </div>
        </li>
      </ol>
    </Layouts.app>
    """
  end

  defp rule_form(assigns) do
    ~H"""
    <form
      id="rule-form"
      phx-change="change"
      phx-submit="save"
      class="my-2 space-y-3 rounded border border-line p-3"
    >
      <fieldset class="space-y-1.5">
        <legend class="mb-1 text-muted">When all of these are true</legend>
        <div :for={{group, group_index} <- Enum.with_index(@editing.groups)} class="space-y-1.5">
          <div
            :for={{condition, index} <- Enum.with_index(group)}
            class="flex flex-wrap items-center gap-1.5"
          >
            <span class="w-6 text-muted">{if index > 0, do: "or"}</span>
            <% field = "groups[#{group_index}][#{index}]" %>
            <select name={field <> "[type]"} aria-label="Field" class="field">
              <option
                :for={type <- RuleConditions.types()}
                value={type}
                selected={type == condition.type}
              >
                {@type_labels[type]}
              </option>
            </select>
            <select name={field <> "[operator]"} aria-label="Comparison" class="field">
              <option
                :for={operator <- RuleConditions.operators(condition.type)}
                value={operator}
                selected={operator == condition.operator}
              >
                {@operator_labels[operator]}
              </option>
            </select>
            <.condition_value condition={condition} name={field <> "[value]"} accounts={@accounts} />
            <button
              type="button"
              phx-click="add_alternative"
              phx-value-group={group_index}
              class="button-link"
            >or…</button>
            <button
              type="button"
              phx-click="remove_condition"
              phx-value-group={group_index}
              phx-value-index={index}
              aria-label="Remove condition"
              class="button-link"
            >×</button>
          </div>
        </div>
        <button type="button" phx-click="add_condition" class="button-link pl-7.5">Add condition</button>
      </fieldset>
      <fieldset class="flex flex-wrap items-end gap-3">
        <legend class="mb-1 text-muted">Make these changes</legend>
        <label class="w-52">
          <span class="text-muted">Category</span>
          <.category_select
            name="set_transaction_category"
            empty_label="Don't change"
            categories={@categories}
            selected={@editing.actions["set_transaction_category"]}
          />
        </label>
        <label>
          <span class="block text-muted">Rename to</span>
          <input
            name="set_transaction_name"
            value={@editing.actions["set_transaction_name"]}
            placeholder="Don't change"
            class="field w-52"
          />
        </label>
        <label>
          <span class="block text-muted">Investment activity</span>
          <select name="set_investment_activity_label" class="field">
            <option value="">Don't change</option>
            <option
              :for={label <- Rules.activity_labels()}
              value={label}
              selected={label == @editing.actions["set_investment_activity_label"]}
            >
              {label}
            </option>
          </select>
        </label>
        <label class="flex items-center gap-1.5 py-1">
          <input
            type="checkbox"
            name="exclude_transaction"
            value="true"
            checked={Map.has_key?(@editing.actions, "exclude_transaction")}
          /> Exclude from reports
        </label>
      </fieldset>
      <div class="flex flex-wrap items-center gap-3">
        <label class="flex items-center gap-1.5">
          <span class="text-muted">Place in the list</span>
          <input type="number" min="1" name="position" value={@editing.position} class="field w-16" />
        </label>
        <input
          name="name"
          value={@editing.name}
          placeholder="Label (optional)"
          aria-label="Label"
          class="field w-44"
        />
        <span :if={@match_count} class="text-muted">Matches {@match_count} transactions</span>
        <.error_message message={@error} />
        <span class="ml-auto flex items-center gap-3">
          <button
            :if={@editing.id}
            type="button"
            phx-click="delete"
            phx-value-id={@editing.id}
            data-confirm="Delete this rule?"
            class="button-link text-negative"
          >Delete</button>
          <button type="button" phx-click="cancel" class="button-link">Cancel</button>
          <button class="button-primary">Save</button>
        </span>
      </div>
    </form>
    """
  end

  attr :condition, :map, required: true
  attr :name, :string, required: true
  attr :accounts, :list, required: true

  defp condition_value(%{condition: %{operator: operator}} = assigns)
       when operator in ["is_null", "is_not_null"] do
    ~H""
  end

  defp condition_value(%{condition: %{type: "transaction_type"}} = assigns) do
    ~H"""
    <select name={@name} aria-label="Value" class="field">
      <option
        :for={type <- ~w(expense income transfer)}
        value={type}
        selected={type == @condition.value}
      >
        {type}
      </option>
    </select>
    """
  end

  defp condition_value(%{condition: %{type: "transaction_account"}} = assigns) do
    ~H"""
    <select name={@name} aria-label="Value" class="field">
      <option :for={account <- @accounts} value={account.id} selected={account.id == @condition.value}>
        {account.name}
      </option>
    </select>
    """
  end

  defp condition_value(assigns) do
    ~H"""
    <input
      name={@name}
      value={@condition.value}
      aria-label="Value"
      phx-debounce="300"
      class="field w-56"
    />
    """
  end
end
