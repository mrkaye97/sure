# Whether every transaction of a manual account has been checked off by hand.
# Accounts synced from a bank are never checked off, so they have no status.
class Account::ReconciliationIndicator
  def self.for_accounts(accounts)
    manual_account_ids = Account.manual.where(id: accounts.to_a.map(&:id)).pluck(:id)
    transactions = Entry.where(account_id: manual_account_ids, entryable_type: "Transaction", excluded: false)
    account_ids_with_transactions = transactions.distinct.pluck(:account_id)
    unreconciled_account_ids = transactions.where.not(reconciled_status: "reconciled").distinct.pluck(:account_id)

    account_ids_with_transactions.index_with do |account_id|
      unreconciled_account_ids.include?(account_id) ? :needs_attention : :matched
    end
  end
end
