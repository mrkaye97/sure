defmodule Sure.Repo.Migrations.RemoveUnusedTablesAndColumns do
  use Ecto.Migration

  @unused_tables ~w(
    active_storage_attachments active_storage_blobs active_storage_variant_records
    ar_internal_metadata debug_log_entries family_merchant_associations holding_lot_disposals
    holding_lots import_mappings import_rows notification_deliveries page_cache_entries
    rule_groups rule_runs schema_migrations security_audit_logs security_constituents sessions
    sync_schedules syncs
  )

  @unused_columns [
    accounts: ~w(institution_domain cost_basis_method logo_selection accountable_id),
    balances:
      ~w(start_balance end_balance end_cash_balance end_non_cash_balance start_cash_balance start_non_cash_balance cash_inflows cash_outflows cash_adjustments non_cash_inflows non_cash_outflows non_cash_adjustments net_market_flows flows_factor),
    budget_categories: ~w(rolled_over_amount),
    categories: ~w(classification_unused last_used_at lucide_icon),
    entries: ~w(idempotency_key reconciled_status reconciled_by_import_id),
    families:
      ~w(auto_generate_transaction_names auto_match_transfers_disabled auto_sync_on_login bayes_settings categories_locked country data_enrichment_enabled date_format early_access investment_contributions_as_spending last_sync_all_attempted_at latest_sync_activity_at latest_sync_completed_at moniker month_start_day recurring_transactions_disabled manual_reconciliation),
    holdings:
      ~w(cost_basis_locked security_locked cost_basis_carried cost_basis_locked_qty cost_basis_locked_unit_cost cost_basis_locked_at),
    imports:
      ~w(account_col_label amount_col_label amount_type_identifier_value amount_type_inflow_value amount_type_strategy category_col_label col_sep column_mappings currency_col_label date_col_label date_format entity_type_col_label exchange_operating_mic_col_label name_col_label normalized_csv_str notes_col_label number_format price_col_label qty_col_label raw_file_str rows_to_skip signage_convention ticker_col_label reread_token),
    plaid_accounts:
      ~w(raw_holdings_payload raw_liabilities_payload raw_payload raw_transactions_payload),
    plaid_items:
      ~w(institution_color institution_id institution_url plaid_region raw_institution_payload raw_payload),
    recurrence_rules: ~w(weekday_ordinal),
    recurring_transactions:
      ~w(amount_strategy autopay dedup_scope destination_account_id end_after_count end_mode end_on expected_amount_avg expected_amount_max expected_amount_min holiday_calendar notify_days_before overdue_grace_days payment_url renews_on replaced_by_id trial_ends_on upcoming_window_days weekend_adjust),
    retirement_plans: ~w(streams_seeded_on),
    rules: ~w(stop_processing rule_group_id apply_immediately),
    securities:
      ~w(asset_class asset_sub_class classification_locked classification_source country_code exchange_acronym exchange_mic failed_fetch_count industry last_health_check_at price_provider region sector constituents_fetched_at classification_fetched_at classification_fetched_from constituents_fetched_from first_provider_price_source constituents_replaced_at country_source),
    trades: ~w(lot_source_entry_id),
    transactions: ~w(provider_entry_reference),
    users:
      ~w(default_account_id default_account_order default_period first_name last_login_at last_name preferences rule_prompt_dismissed_at rule_prompts_disabled sessions_count show_sidebar theme unconfirmed_email)
  ]

  def up do
    move_account_details()
    execute("update balances set balance = end_balance, cash_balance = end_cash_balance")

    for {table, columns} <- @unused_columns do
      execute("alter table #{table} " <> Enum.map_join(columns, ", ", &"drop column #{&1}"))
    end

    keep_bills_unique()
    execute("drop table " <> Enum.join(@unused_tables, ", "))
  end

  # Dropping a column also drops the indexes that use it, and adding a bill relies
  # on these to refuse one that already exists.
  defp keep_bills_unique do
    execute("""
    create unique index idx_recurring_txns_acct_merchant
    on recurring_transactions (family_id, account_id, merchant_id, amount, currency)
    where merchant_id is not null
    """)

    execute("""
    create unique index idx_recurring_txns_acct_name
    on recurring_transactions (family_id, account_id, name, amount, currency)
    where name is not null and merchant_id is null
    """)
  end

  # Every account had one row in the table named after its type.
  defp move_account_details do
    execute("""
    alter table accounts
      add column apr numeric(10,2),
      add column minimum_payment numeric(10,2),
      add column statement_close_day integer check (statement_close_day between 1 and 31),
      add column due_day integer check (due_day between 1 and 31),
      add column intro_apr_expires_on date
    """)

    execute("""
    update accounts a
    set subtype = c.subtype, apr = c.apr, minimum_payment = c.minimum_payment,
        statement_close_day = c.statement_close_day, due_day = c.due_day,
        intro_apr_expires_on = c.intro_apr_expires_on
    from credit_cards c
    where a.accountable_type = 'CreditCard' and c.id = a.accountable_id
    """)

    for {type, table} <- [{"Depository", "depositories"}, {"Investment", "investments"}] do
      execute("""
      update accounts a set subtype = d.subtype
      from #{table} d
      where a.accountable_type = '#{type}' and d.id = a.accountable_id
      """)
    end

    execute(
      "delete from data_enrichments where enrichable_type in ('CreditCard', 'Depository', 'Investment')"
    )

    execute("drop table credit_cards, depositories, investments")
  end
end
