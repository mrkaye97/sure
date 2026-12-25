class MarketDataImporter
  # By default, our graphs show 1M as the view, so by fetching 31 days,
  # we ensure we can always show an accurate default graph
  SNAPSHOT_DAYS = 31

  InvalidModeError = Class.new(StandardError)

  def initialize(mode: :full, clear_cache: false)
    @mode = set_mode!(mode)
    @clear_cache = clear_cache
  end

  def import_all
    import_security_prices
  end

  # Syncs historical security prices (and details)
  def import_security_prices
    unless Security.providers.any?
      Rails.logger.warn("No provider configured for MarketDataImporter.import_security_prices, skipping sync")
      return
    end

    # A security may be shared by accounts with different holding periods. Merge
    # their required ranges before calling the provider once per security.
    windows = required_security_price_windows
    # Held now or within the snapshot range: only these are worth a
    # classification ask below.
    current_ids = Set.new

    Security.online.where(id: windows.keys).find_each do |security|
      window = windows.fetch(security.id)
      next if snapshot? && window.end_date < default_start_date

      current_ids << security.id

      security.import_provider_prices(
        start_date: snapshot? ? [ window.start_date, default_start_date ].max : window.start_date,
        end_date: window.end_date,
        clear_cache: clear_cache
      )
    end

    # Details are metadata rather than prices, and import_provider_details skips
    # the provider once a security has them, so every online security keeps them.
    #
    # Classification and a fund's holdings are asked only for securities whose
    # prices the loop above imported: held now, or traded within the snapshot
    # range. This loop also reaches rows nobody holds (created by a search and
    # never traded, or sold long ago), and each ask costs a provider request. A security that is later bought is asked by the
    # account importer.
    Security.online.find_each do |security|
      # See Account::MarketDataImporter: one request carries both answers.
      held = current_ids.include?(security.id)
      security.import_provider_details(clear_cache: clear_cache, include_classification: held, include_constituents: held)
    end
  end

  private
    attr_reader :mode, :clear_cache

    def required_security_price_windows
      windows = {}
      # Account status does not close a position; retained holdings still count.
      accounts_with_securities = Account.where(id: Holding.select(:account_id))
        .or(Account.where(id: Entry.where(entryable_type: "Trade").select(:account_id)))

      accounts_with_securities.find_each do |account|
        Security::Price::ImportWindows.new(account, today: end_date).to_h.each do |security_id, window|
          windows[security_id] = window.merge(windows[security_id])
        end
      end

      windows
    end

    def snapshot?
      mode.to_sym == :snapshot
    end

    def default_start_date
      SNAPSHOT_DAYS.days.ago.to_date
    end

    # Since we're querying market data from a US-based API, end date should always be today (EST)
    def end_date
      Date.current.in_time_zone("America/New_York").to_date
    end

    def set_mode!(mode)
      valid_modes = [ :full, :snapshot ]

      unless valid_modes.include?(mode.to_sym)
        raise InvalidModeError, "Invalid mode for MarketDataImporter, can only be :full or :snapshot, but was #{mode}"
      end

      mode.to_sym
    end

    # The windows import_security_prices requests; MarketDataResetJob deletes
    # only those before re-importing.
    public :required_security_price_windows
end
