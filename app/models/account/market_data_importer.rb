class Account::MarketDataImporter
  attr_reader :account

  def initialize(account)
    @account = account
  end

  def import_security_prices
    return unless Security.provider

    return if price_windows.empty?

    securities = Security.online.where(id: price_windows.keys).index_by(&:id)

    price_windows.each do |security_id, window|
      security = securities[security_id]
      next unless security

      security.import_provider_prices(start_date: window.start_date, end_date: window.end_date)
      # Classification and a fund's holdings ride the same `fetch_security_info`
      # call, so asking for both never costs two requests. It is not free: a
      # security that already has metadata and a classification skipped the
      # fetch entirely, and under a provider that supplies constituents a
      # missing stamp, or one another provider left, reopens it until one
      # answer succeeds.
      security.import_provider_details(include_classification: true, include_constituents: true)
    end
  end

  def price_windows
    @price_windows ||= Security::Price::ImportWindows.new(account).to_h
  end
end
