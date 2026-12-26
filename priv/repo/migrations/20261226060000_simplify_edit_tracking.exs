defmodule Sure.Repo.Migrations.SimplifyEditTracking do
  use Ecto.Migration

  def up do
    execute("alter type enrichment_source rename to field_source")

    execute("""
    alter table transactions
      add column edited_fields text[] not null default '{}',
      add column name_set_by field_source,
      add column category_set_by field_source,
      add column merchant_set_by field_source
    """)

    execute("""
    update transactions t
    set edited_fields = array(
      select field from jsonb_object_keys(t.locked_attributes) as field
      where field in ('name', 'date', 'amount', 'notes', 'excluded', 'kind', 'category_id',
                      'investment_activity_label')
      order by field
    )
    """)

    # Entered by hand before single fields were recorded. A bank must still not
    # overwrite them.
    execute("""
    update transactions
    set edited_fields = '{amount,date,name}'
    where user_modified and edited_fields = '{}' and external_id is null and import_id is null
    """)

    set_by("name_set_by", "name")
    set_by("category_set_by", "category_id")
    set_by("merchant_set_by", "merchant_id")

    execute("drop table data_enrichments")
    execute("drop type enriched_record_type")

    execute("""
    alter table transactions
      drop column user_modified,
      drop column import_locked,
      drop column locked_attributes
    """)
  end

  defp set_by(column, field) do
    execute("""
    update transactions t
    set #{column} = (
      select source from data_enrichments
      where enrichable_id = t.id and attribute_name = '#{field}'
        and value = to_jsonb(t.#{field}::text)
      order by updated_at desc
      limit 1
    )
    """)
  end
end
