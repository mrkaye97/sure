defmodule Sure.Repo.Migrations.DropUnusedIndexes do
  use Ecto.Migration

  # The first columns of another index, or a second copy of it.
  @covered_by_another_index ~w(
    index_balances_on_account_id_and_date
    index_budgets_on_family_id
    index_data_enrichments_on_enrichable
    index_entries_on_entryable_type
    index_recurring_allocations_on_recurring_occurrence_id
    index_retirement_plan_accounts_on_retirement_plan_id
  )

  # Only queries of the Rails app used these.
  @not_used_by_any_query ~w(
    index_entries_on_account_and_idempotency_key
    index_entries_on_account_id_and_reconciled_status
    index_entries_on_import_locked_true
    index_entries_on_investment_totals_lookup
    index_entries_on_user_modified_true
    idx_holdings_on_account_id_external_id_unique
    index_holdings_on_account_provider_id
    index_holdings_on_provider_security_id
    index_import_mappings_on_mappable
    index_trades_on_extra
    index_trades_on_investment_activity_label
    index_transactions_on_external_id
    index_transactions_on_extra
    index_transactions_on_investment_activity_label
    index_transactions_on_kind
  )

  # These tables have at most a few hundred rows, which Postgres reads faster without
  # an index.
  @on_small_tables ~w(
    index_accounts_on_accountable_id_and_accountable_type
    index_accounts_on_accountable_type
    index_accounts_on_currency
    index_accounts_on_family_id_and_accountable_type
    index_accounts_on_family_id_and_exclude_from_reports
    index_accounts_on_family_id_and_id
    index_accounts_on_family_id_status_accountable_type
    index_accounts_on_import_id
    index_accounts_on_owner_id
    index_accounts_on_plaid_account_id
    index_accounts_on_status
    index_budget_categories_on_category_id
    index_categories_on_family_id_and_last_used_at
    index_imports_on_family_id
    index_merchants_on_family_id
    index_merchants_on_type
    index_plaid_items_on_family_id
    index_plaid_items_on_owner_id
    index_recurring_occurrences_on_family_id_and_due_on
    index_recurring_occurrences_on_family_id_and_status_and_due_on
    index_recurring_transactions_on_account_id
    index_recurring_transactions_on_category_id
    index_recurring_transactions_on_destination_account_id
    index_recurring_transactions_on_family_id_and_status
    index_recurring_transactions_on_merchant_id
    index_recurring_transactions_on_next_expected_date
    index_retirement_plan_streams_on_retirement_plan_id
    index_rule_actions_on_rule_id
    index_rule_conditions_on_parent_id
    index_rule_conditions_on_rule_id
    index_rules_on_family_id_and_position
    index_rules_on_rule_group_id
    index_securities_on_country_code
    index_securities_on_exchange_operating_mic
    index_securities_on_kind
    index_securities_on_price_provider_and_offline_reason
    index_trades_on_lot_source_entry_id
    index_transfers_on_status
    index_users_on_default_account_id
    index_users_on_family_id
    index_users_on_preferences
  )

  def up do
    for index <- @covered_by_another_index ++ @not_used_by_any_query ++ @on_small_tables do
      execute("drop index #{index}")
    end
  end
end
