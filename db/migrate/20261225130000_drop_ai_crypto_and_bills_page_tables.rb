class DropAiCryptoAndBillsPageTables < ActiveRecord::Migration[8.1]
  TABLES = %i[
    ai_comparisons
    ai_generation_run_items
    ai_generation_runs
    chats
    cryptos
    eval_datasets
    eval_results
    eval_runs
    eval_samples
    family_documents
    llm_usages
    messages
    recurring_transaction_suggestions
    security_classification_proposals
    tool_calls
    weekly_cleanup_runs
  ].freeze

  COLUMNS = {
    account_statements: %i[uploader_id],
    families: %i[
      ai_prompt_overrides
      assistant_type
      bills_feed_token
      categorization_confidence_threshold
      categorization_shadow_rate
      vector_store_endpoint
      vector_store_id
    ],
    imports: %i[
      ai_summary
      document_type
      extracted_data
      extraction_checks
      read_as
      read_model
      read_with
      source_import_id
      source_pdf_import_id
    ],
    rule_runs: %i[job_transactions_modified pending_jobs_count transactions_awaiting_ai],
    users: %i[ai_enabled last_viewed_chat_id show_ai_sidebar ui_layout]
  }.freeze

  def up
    COLUMNS.each { |table, columns| remove_columns table, *columns }
    TABLES.each { |table| drop_table table, force: :cascade }

    remove_check_constraint :securities, name: "chk_securities_classification_source"
    add_check_constraint :securities, "classification_source IN ('provider', 'manual', 'default')", name: "chk_securities_classification_source"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
