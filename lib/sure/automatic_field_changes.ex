defmodule Sure.AutomaticFieldChanges do
  @moduledoc "Changes that rules and banks make to transactions."

  alias Sure.Repo

  @doc """
  Sets one field on many transactions, skipping those where a person edited it.
  Records what each source set, because the classifier doesn't learn from its own
  recent results. Returns how many transactions changed.
  """
  def set_field(table, field, sql_type, source, values_by_transaction_id) do
    {ids, values} = Enum.unzip(values_by_transaction_id)
    id_column = if table == "entries", do: "entryable_id", else: "id"
    record_type = if table == "entries", do: "Entry", else: "Transaction"

    %{num_rows: count} =
      Repo.query!(
        """
        with changed as (
          update #{table} target
          set #{field} = new.value::#{sql_type}, updated_at = now()
          from unnest($1::text[]::uuid[], $2::text[]) as new (transaction_id, value)
          where target.#{id_column} = new.transaction_id
            and target.#{field} is distinct from new.value::#{sql_type}
            and not coalesce(target.locked_attributes, '{}') ? '#{field}'
          returning target.id, target.#{field} as value
        )
        insert into data_enrichments (enrichable_type, enrichable_id, attribute_name, source, value, metadata, created_at, updated_at)
        select '#{record_type}', id, '#{field}', '#{source}', to_jsonb(value), '{}', now(), now()
        from changed
        on conflict (enrichable_id, enrichable_type, source, attribute_name) do update
        set value = excluded.value, metadata = excluded.metadata, updated_at = now()
        """,
        [ids, values]
      )

    count
  end
end
