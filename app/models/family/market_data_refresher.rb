# Downloads again the security prices a family's accounts use, overwriting the
# stored values. They are shared by every family on the instance, so they are
# refreshed in place rather than deleted. Each security is fetched once, over
# the widest window any account needs.
class Family::MarketDataRefresher
  def initialize(family)
    @family = family
  end

  def refresh
    return unless Security.provider

    windows = importers.each_with_object({}) do |importer, merged|
      importer.price_windows.each do |security_id, window|
        merged[security_id] = window.merge(merged[security_id])
      end
    end
    return if windows.empty?

    Security.online.where(id: windows.keys).find_each do |security|
      window = windows[security.id]
      _, provider_error = security.import_provider_prices(start_date: window.start_date, end_date: window.end_date, clear_cache: true)
      report_provider_error(provider_error, provider: security.price_data_provider, security_id: security.id) if provider_error.present?
      security.import_provider_details
    rescue => e
      report_failure(e, provider: security.price_data_provider, security_id: security.id)
    end
  end

  private
    attr_reader :family

    def importers
      @importers ||= family.accounts.map { |account| Account::MarketDataImporter.new(account) }
    end

    def report_failure(error, provider:, **metadata)
      report_provider_error("#{error.class}: #{error.message}", provider: provider, **metadata)
    end

    def report_provider_error(error_message, provider:, **metadata)
      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: "error",
        message: "Could not refresh market data: #{error_message}",
        source: self.class.name,
        family: family,
        provider: provider,
        metadata: metadata
      )
    end
end
