defmodule Sure.AutomaticFieldChanges do
  @moduledoc "Changes that rules and banks make to transactions."

  alias Sure.Repo

  @set_by_columns %{
    "name" => "name_set_by",
    "category_id" => "category_set_by",
    "merchant_name" => "merchant_name_set_by"
  }

  @doc """
  Sets one field on many transactions, skipping those where a person edited it.
  Records the source, because the classifier doesn't learn from its own recent
  results. Returns how many transactions changed.
  """
  def set_field(field, sql_type, source, values_by_transaction_id) do
    {ids, values} = Enum.unzip(values_by_transaction_id)

    set_by_sql =
      if column = @set_by_columns[field], do: "#{column} = '#{source}',", else: ""

    %{num_rows: count} =
      Repo.query!(
        """
        update transactions t
        set #{field} = new.value::#{sql_type}, #{set_by_sql} updated_at = now()
        from unnest($1::text[]::uuid[], $2::text[]) as new (transaction_id, value)
        where t.id = new.transaction_id
          and t.#{field} is distinct from new.value::#{sql_type}
          and '#{field}' <> all(t.edited_fields)
        """,
        [ids, values]
      )

    count
  end
end
