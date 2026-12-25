class BalanceSheet::AccountTotals
  def initialize(family, user: nil, sync_status_monitor:)
    @family = family
    @user = user
    @sync_status_monitor = sync_status_monitor
  end

  def asset_accounts
    @asset_accounts ||= account_rows.filter { |t| t.classification == "asset" }
  end

  def liability_accounts
    @liability_accounts ||= account_rows.filter { |t| t.classification == "liability" }
  end

  private
    attr_reader :family, :user, :sync_status_monitor

    AccountRow = Data.define(:account, :is_syncing, :exclude_from_reports) do
      def syncing? = is_syncing
      # Whether this account is excluded from financial reports, dashboards,
      # and exports.
      def exclude_from_reports? = exclude_from_reports

      # Allows Rails path helpers to generate URLs from the wrapper
      def to_param = account.to_param
      delegate_missing_to :account
    end

    def visible_accounts
      @visible_accounts ||= family.accounts.visible.with_attached_logo
              .includes(
                :accountable,
                :plaid_account,
                account_providers: :provider
              )
    end

    # Wraps each account in an AccountRow with its sync status.
    def account_rows
      @account_rows ||= accounts.map do |account|
        AccountRow.new(
          account: account,
          is_syncing: sync_status_monitor.account_syncing?(account),
          exclude_from_reports: account.exclude_from_reports?
        )
      end
    end

    # Returns the cache key for storing visible account IDs, invalidated on data updates.
    def cache_key
      family.build_cache_key(
        [ "balance_sheet_account_ids", user&.id ].compact.join("_"),
        invalidate_on_data_updates: true
      )
    end

    # Loads visible accounts, caching their IDs to speed up subsequent requests.
    # On cache miss, loads records once and writes IDs; on hit, filters by cached IDs.
    def accounts
      @accounts ||= begin
        ids = Rails.cache.read(cache_key)

        if ids
          visible_accounts.where(id: ids).to_a
        else
          records = visible_accounts.to_a
          Rails.cache.write(cache_key, records.map(&:id))
          records
        end
      end
    end
end
