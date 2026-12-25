class DropGoalApiAndSharingTables < ActiveRecord::Migration[8.1]
  def up
    # Personal budgets are gone and only the family's own budgets stay.
    execute "DELETE FROM budgets WHERE user_id IS NOT NULL"
    remove_column :budgets, :user_id
    add_index :budgets, [ :family_id, :start_date, :end_date ], unique: true

    remove_columns :families, :default_account_sharing, :personal_budgets, :household_budget_enabled
    remove_columns :properties, :avm_provider, :avm_external_id, :avm_last_synced_on
    remove_column :sessions, :active_impersonator_session_id
    remove_index :transactions, name: :ix_transactions_extra_goal_pledge_id

    drop_table :goal_pledges
    drop_table :goal_accounts
    drop_table :goals
    drop_enum :goal_pledge_kind
    drop_enum :goal_pledge_status

    drop_table :oauth_access_grants
    drop_table :oauth_access_tokens
    drop_table :oauth_applications
    drop_table :mobile_devices
    drop_table :api_keys

    drop_table :account_shares
    drop_table :budget_shares
    drop_table :invitations
    drop_table :invite_codes
    drop_table :impersonation_session_logs
    drop_table :impersonation_sessions

    drop_table :provider_request_counts
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
