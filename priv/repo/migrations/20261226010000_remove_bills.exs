defmodule Sure.Repo.Migrations.RemoveBills do
  use Ecto.Migration

  def up do
    execute("""
    drop table recurrence_rules, recurring_allocations, recurring_match_rejections,
      recurring_occurrences, recurring_price_changes, recurring_transactions
    """)
  end
end
