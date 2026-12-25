class Provider
  module Metadata
    # Account providers declare theirs on their adapter (declares_connection metadata:).
    # Plaid EU has no connection of its own: it shares Plaid's.
    UNDECLARED = {
      plaid_eu:       { region: "EU",      kinds: %w[Bank],            maturity: :stable, logo_text: "PL", logo_color: "#4f46e5", domain: "plaid.com", tier: "Paid", name: "Plaid EU" }
    }.freeze

    REGISTRY = Provider::Factory.metadata_declarations
      .to_h { |metadata| [ metadata[:key].to_sym, metadata.except(:key) ] }
      .merge(UNDECLARED)
      .freeze

    def self.for(provider_key)
      REGISTRY[provider_key.to_sym] || { logo_text: provider_key.to_s.first(2).upcase, logo_color: nil }
    end

    # Brandfetch icon URL for the provider's own brand, or nil when the provider
    # has no domain or Brandfetch isn't configured. Unknown brands 404 instead of
    # returning Brandfetch's lettermark, so ProviderLogo keeps its own fallback.
    def self.logo_url(provider_key)
      domain = self.for(provider_key)[:domain]
      Setting.brand_fetch_icon_url(domain, fallback: "404")
    end
  end
end
