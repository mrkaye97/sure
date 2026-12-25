defmodule Sure.Categories do
  @moduledoc "Categories have at most two levels. A subcategory has its parent's colour."

  alias Sure.Repo

  @doc "All categories, each parent followed by its subcategories."
  def list do
    Repo.rows!("""
    select c.id::text, c.name, c.color, c.parent_id::text,
           concat_ws(' / ', parent.name, c.name) as full_name,
           (select count(*) from transactions t where t.category_id = c.id) as transaction_count
    from categories c
    left join categories parent on parent.id = c.parent_id
    order by lower(coalesce(parent.name, c.name)), parent.id is not null, lower(c.name)
    """)
  end

  def create(params) do
    save(params, nil, fn name, color, parent_id ->
      Repo.query(
        """
        insert into categories (family_id, name, color, parent_id, created_at, updated_at)
        select id, $1, $2, $3::text::uuid, now(), now() from families
        """,
        [name, color, parent_id]
      )
    end)
  end

  def update(id, params) do
    save(params, id, fn name, color, parent_id ->
      Repo.query(
        """
        update categories
        set name = case when id = $1::text::uuid then $2 else name end,
            parent_id = case when id = $1::text::uuid then $4::text::uuid else parent_id end,
            color = $3,
            updated_at = now()
        where id = $1::text::uuid or parent_id = $1::text::uuid
        """,
        [id, name, color, parent_id]
      )
    end)
  end

  @doc """
  Deletes a category and moves its transactions, subcategories, budgets and rules
  to another one. Without another one, its transactions become uncategorized.
  """
  def delete(id, replacement_id) do
    Repo.transact(fn ->
      cond do
        replacement_id == id ->
          {:error, "Choose a different category."}

        replacement_id == nil and used_by_rule?(id) ->
          {:error, "A rule uses this category. Choose a category to move everything to."}

        true ->
          move_everything(id, replacement_id)
          Repo.query!("delete from categories where id = $1::text::uuid", [id])
          {:ok, nil}
      end
    end)
  end

  defp save(params, id, write) do
    name = String.trim(params["name"] || "")
    parent_id = if params["parent_id"] not in [nil, ""], do: params["parent_id"]
    categories = list()
    parent = parent_id && Enum.find(categories, &(&1.id == parent_id))
    color = if parent, do: parent.color, else: params["color"] || ""

    cond do
      name == "" ->
        {:error, "Enter a name."}

      not String.match?(color, ~r/\A#[0-9a-fA-F]{6}\z/) ->
        {:error, "Choose a colour."}

      parent != nil and (parent.parent_id != nil or parent.id == id) ->
        {:error, "Choose a parent that isn't a subcategory."}

      parent != nil and id != nil and Enum.any?(categories, &(&1.parent_id == id)) ->
        {:error, "A category with subcategories can't have a parent."}

      true ->
        case write.(name, color, parent_id) do
          {:ok, _} ->
            {:ok, nil}

          {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} ->
            {:error, "This name is already used."}
        end
    end
  end

  defp used_by_rule?(id) do
    Repo.rows!("select 1 as found from rule_actions where value = $1", [id]) != []
  end

  # A budget can already have an amount for the replacement. The two are added.
  defp move_everything(id, replacement_id) do
    if replacement_id do
      Repo.query!(
        """
        insert into budget_categories (budget_id, category_id, budgeted_spending, currency, created_at, updated_at)
        select budget_id, $2::text::uuid, budgeted_spending, currency, now(), now()
        from budget_categories where category_id = $1::text::uuid
        on conflict (budget_id, category_id) do update
        set budgeted_spending = budget_categories.budgeted_spending + excluded.budgeted_spending,
            updated_at = now()
        """,
        [id, replacement_id]
      )

      Repo.query!("update rule_actions set value = $2, updated_at = now() where value = $1", [
        id,
        replacement_id
      ])

      Repo.query!("update rule_conditions set value = $2, updated_at = now() where value = $1", [
        id,
        replacement_id
      ])
    end

    Repo.query!("delete from budget_categories where category_id = $1::text::uuid", [id])

    for table <- ["transactions", "recurring_transactions"] do
      Repo.query!(
        "update #{table} set category_id = $2::text::uuid, updated_at = now() where category_id = $1::text::uuid",
        [id, replacement_id]
      )
    end

    Repo.query!(
      """
      update categories c
      set parent_id = (
            select coalesce(r.parent_id, r.id) from categories r
            where r.id = $2::text::uuid and coalesce(r.parent_id, r.id) not in (c.id, $1::text::uuid)
          ),
          updated_at = now()
      where c.parent_id = $1::text::uuid
      """,
      [id, replacement_id]
    )
  end
end
