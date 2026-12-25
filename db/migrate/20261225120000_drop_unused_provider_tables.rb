class DropUnusedProviderTables < ActiveRecord::Migration[8.1]
  TABLES = %i[
    akahu_accounts
    akahu_items
    binance_accounts
    binance_items
    brex_accounts
    brex_items
    coinbase_accounts
    coinbase_items
    coinspot_accounts
    coinspot_items
    coinstats_accounts
    coinstats_items
    enable_banking_accounts
    enable_banking_items
    financekit_account_lineages
    financekit_accounts
    financekit_balance_observations
    financekit_batches
    financekit_conflicts
    financekit_items
    financekit_transactions
    fio_accounts
    fio_items
    ibkr_accounts
    ibkr_items
    indexa_capital_accounts
    indexa_capital_items
    kraken_accounts
    kraken_items
    lunchflow_accounts
    lunchflow_items
    mercury_accounts
    mercury_items
    monobank_accounts
    monobank_items
    onchain_wallet_accounts
    onchain_wallet_items
    questrade_accounts
    questrade_items
    redbark_accounts
    redbark_items
    sharesight_accounts
    sharesight_items
    simplefin_accounts
    simplefin_items
    snaptrade_accounts
    snaptrade_items
    sophtron_accounts
    sophtron_items
    trade_republic_accounts
    trade_republic_items
    trading212_accounts
    trading212_items
    truelayer_accounts
    truelayer_items
    up_accounts
    up_items
    wise_accounts
    wise_items
  ].freeze

  def up
    remove_column :accounts, :simplefin_account_id

    # The tables have foreign keys to each other, so no single order of plain drops works.
    TABLES.each { |table| drop_table table, force: :cascade }
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
