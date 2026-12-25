class DropTablesForRemovedFeatures < ActiveRecord::Migration[8.1]
  def up
    delete_removed_imports
    delete_accounts_of_removed_types_and_currencies
    delete_rows_in_other_currencies

    execute "DELETE FROM rule_actions WHERE action_type = 'set_transaction_tags'"
    execute "DELETE FROM rule_conditions WHERE condition_type = 'transaction_tag'"
    execute "DELETE FROM active_storage_attachments WHERE record_type IN ('Transaction', 'FamilyExport', 'ArchivedExport', 'Import')"

    remove_columns :imports, :import_session_id, :sequence, :checksum, :client_chunk_id, :expected_record_counts,
                   :readback_verification, :summary, :error_details, :tags_col_label
    remove_columns :import_rows, :actions, :active, :category_classification, :category_color, :category_icon,
                   :category_parent, :conditions, :effective_date, :merchant_color, :merchant_website,
                   :resource_type, :rule_group, :tags
    remove_columns :families, :stripe_customer_id, :enabled_currencies
    remove_columns :users, :goals, :onboarded_at, :set_onboarding_goals_at, :set_onboarding_preferences_at
    remove_column :balances, :holdings_valued_at_parity
    remove_column :holdings, :price_at_parity

    execute "DELETE FROM retirement_plan_streams WHERE source = 'seeded_loan'"
    remove_column :retirement_plan_streams, :account_id
    remove_check_constraint :retirement_plan_streams, name: "chk_retirement_plan_streams_source"
    add_check_constraint :retirement_plan_streams, "source IN ('seeded_living_costs', 'manual')",
                         name: "chk_retirement_plan_streams_source"

    drop_table :import_source_mappings
    drop_table :import_sessions
    drop_table :taggings
    drop_table :properties
    drop_table :tags
    drop_table :loans
    drop_table :vehicles
    drop_table :other_assets
    drop_table :other_liabilities
    drop_table :addresses
    drop_table :exchange_rates
    drop_table :exchange_rate_pairs
    drop_table :family_exports
    drop_table :archived_exports
    drop_table :subscriptions
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private
    # What the removed imports created stays; only the import records go.
    def delete_removed_imports
      removed_imports = "SELECT id FROM imports WHERE type NOT IN ('TransactionImport', 'TradeImport', 'AccountImport')"

      execute "UPDATE entries SET import_id = NULL WHERE import_id IN (#{removed_imports})"
      execute "UPDATE accounts SET import_id = NULL WHERE import_id IN (#{removed_imports})"
      execute "DELETE FROM import_rows WHERE import_id IN (#{removed_imports})"
      execute "DELETE FROM import_mappings WHERE import_id IN (#{removed_imports}) OR type = 'Import::TagMapping'"
      execute "DELETE FROM imports WHERE id IN (#{removed_imports})"
    end

    def delete_accounts_of_removed_types_and_currencies
      removed_accounts = <<~SQL
        SELECT id FROM accounts
        WHERE accountable_type NOT IN ('Depository', 'Investment', 'CreditCard') OR currency <> 'USD'
      SQL

      delete_entryables("account_id IN (#{removed_accounts})")
      execute "DELETE FROM syncs WHERE syncable_type = 'Account' AND syncable_id IN (#{removed_accounts})"
      execute "DELETE FROM accounts WHERE id IN (#{removed_accounts})"
      execute <<~SQL
        DELETE FROM plaid_accounts
        WHERE (plaid_type IN ('loan', 'other') OR currency <> 'USD')
          AND NOT EXISTS (SELECT 1 FROM accounts WHERE accounts.plaid_account_id = plaid_accounts.id)
      SQL

      # The other leg of a payment to a deleted loan is ordinary spending.
      execute "UPDATE transactions SET kind = 'standard' WHERE kind = 'loan_payment'"
    end

    def delete_rows_in_other_currencies
      delete_entryables("currency <> 'USD'")
      %w[entries balances holdings recurring_transactions budgets retirement_plan_streams security_prices].each do |table|
        execute "DELETE FROM #{table} WHERE currency <> 'USD'"
      end
      execute "UPDATE families SET currency = 'USD' WHERE currency <> 'USD'"
    end

    # Entries refer to their transaction, trade or valuation without a foreign
    # key, so deleting an entry leaves that row behind.
    def delete_entryables(entries_condition)
      { "Transaction" => "transactions", "Trade" => "trades", "Valuation" => "valuations" }.each do |type, table|
        execute <<~SQL
          DELETE FROM #{table}
          WHERE id IN (SELECT entryable_id FROM entries WHERE entryable_type = '#{type}' AND #{entries_condition})
        SQL
      end
    end
end
