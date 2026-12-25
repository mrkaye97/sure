class DropSignInStatementAndInsightTables < ActiveRecord::Migration[8.1]
  def up
    remove_columns :entries, :reconciled_at, :reconciled_by_statement_id
    remove_column :imports, :account_statement_id
    remove_columns :users, :otp_secret, :otp_required, :otp_backup_codes, :otp_last_used_at, :webauthn_id

    drop_table :push_deliveries
    drop_table :push_subscriptions
    drop_table :web_push_subscriptions
    drop_table :insights
    drop_table :account_statements
    drop_table :webauthn_credentials
    drop_table :oidc_identities
    drop_table :sso_audit_logs
    drop_table :sso_identity_blocks
    drop_table :sso_providers
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
