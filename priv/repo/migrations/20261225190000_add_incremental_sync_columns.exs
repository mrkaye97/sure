defmodule Sure.Repo.Migrations.AddIncrementalSyncColumns do
  use Ecto.Migration

  def change do
    alter table(:accounts), do: add(:history_valid_until, :date)
    alter table(:transactions), do: add(:rules_checked_at, :naive_datetime_usec)
    alter table(:securities), do: add(:prices_fetched_at, :naive_datetime_usec)
    alter table(:plaid_items), do: add(:investments_updated_at, :text)
  end
end
