defmodule Sure.PlaidCategories do
  @moduledoc "Finds which of the family's categories fits a category from Plaid."

  @path Path.expand("../../priv/plaid/categories.json", __DIR__)
  @external_resource @path
  @names_by_plaid_category @path |> File.read!() |> Jason.decode!()

  @doc "`categories` need an `id` and a `name`. Returns an id or nil."
  def matching_category_id(plaid_category, categories) do
    key = String.downcase(plaid_category || "")

    with %{"names" => names, "group_names" => group_names} <- @names_by_plaid_category[key] do
      Enum.find_value([[key], names, group_names], fn names ->
        names = Enum.map(names, &normalize/1)
        Enum.find_value(categories, &if(normalize(&1.name) in names, do: &1.id))
      end)
    end
  end

  defp normalize(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, " ")
    |> String.split()
    |> Enum.reject(&(&1 == "and"))
    |> Enum.map_join(&singular/1)
  end

  defp singular(word) do
    cond do
      String.ends_with?(word, "ies") -> String.replace_suffix(word, "ies", "y")
      String.ends_with?(word, "ss") -> word
      true -> String.replace_suffix(word, "s", "")
    end
  end
end
