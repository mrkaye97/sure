# Be sure to restart your server when you modify this file.
#
# See the Securing Rails Applications Guide for more information:
# https://guides.rubyonrails.org/security.html#content-security-policy-header
#
# Deliberately excluded directives:
# - report-uri: no violation-collection endpoint exists yet; add one before
#   relying on this for detection rather than just enforcement.
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.font_src    :self, :https, :data
    # blob: is required for the profile-picture upload preview
    # (app/javascript/controllers/profile_image_preview_controller.js uses
    # URL.createObjectURL(file) to show the selected file before it's saved).
    policy.img_src :self, :https, :data, :blob

    # Plaid Link (app/javascript/controllers/plaid_controller.js) loads its
    # widget script from cdn.plaid.com at runtime via a dynamically inserted
    # <script> tag — that bypasses the nonce entirely (nonces only apply to
    # markup the server itself rendered), so the origin must be allowlisted
    # directly. The widget then opens an iframe from the same cdn.plaid.com
    # host and talks to the Plaid API host of the active environment. That
    # environment is not known at boot: Settings > Providers can override
    # PLAID_ENV (config_value(:environment) in
    # app/models/provider/plaid_adapter.rb wins over the env var), and Plaid
    # EU reads PLAID_EU_ENV instead, so a US and an EU family on the same
    # install can use different environments. Allowlist every Plaid API host
    # rather than tracking one env var, or bank-linking breaks silently
    # whenever the effective environment differs from it. Always included
    # (not gated on Plaid being actively configured) since Plaid is a core,
    # always-available connection method.
    plaid_api_hosts = %w[sandbox development production].map { |env| "https://#{env}.plaid.com" }
    plaid_cdn_host = "https://cdn.plaid.com"
    policy.frame_src :self, plaid_cdn_host

    policy.script_src  :self, plaid_cdn_host
    policy.connect_src :self, *plaid_api_hosts
    # unsafe-inline is scoped to styles only, never scripts. Category/tag
    # colors are the only user-influenced values rendered into style="..."
    # attributes, and Category#color / Tag#color are validated server-side
    # against /\A#[0-9A-Fa-f]{6}\z/ (see app/models/category.rb,
    # app/models/tag.rb), so this can't be used to inject arbitrary CSS —
    # nonces don't cover inline style *attributes* (only <style> elements),
    # and this app relies on inline styles too heavily (D3 charts, dynamic
    # widget sizing) to refactor them all away in this change.
    policy.style_src :self, :unsafe_inline
    policy.object_src :none
    # Blocks a classic CSP bypass: an attacker-injected <base href="...">
    # tag would otherwise silently redirect every relative script/asset URL
    # (including importmap-resolved module specifiers) to an attacker origin.
    policy.base_uri :self
    # CSP's modern replacement for X-Frame-Options; kept even though Rails
    # already sends X-Frame-Options: SAMEORIGIN by default, since
    # frame-ancestors is what's actually enforced by current browsers and
    # supports non-SAMEORIGIN cases X-Frame-Options can't express.
    policy.frame_ancestors :self
  end

  # Every <script> element must carry this nonce to execute — an attacker
  # who injects a script tag via an XSS payload has no way to predict or
  # read it (browsers also hide nonce attributes from generic DOM access),
  # so injected markup without the nonce is simply not executed.
  #
  # Requests negotiated as HTML (which includes Turbo Stream, Accept */* and
  # a missing Accept header) keep the nonce in the session, so it stays the
  # same across Turbo visits for as long as the session lasts. A session that
  # arrived with its cookie starts from its session id; a request without
  # the session cookie has no session id, so it gets a random nonce, which
  # the session then keeps. The nonce is never empty. Every other response
  # (JSON, or an Accept header Rails cannot parse) still carries the policy,
  # so it gets a one-off nonce and leaves the session alone.
  #
  # Deliberately NOT applied to style-src: nonces only cover <style>
  # elements, not inline style="..." attributes, so it would give no
  # benefit there and just make it look like inline styles need
  # per-element upkeep they don't.
  config.content_security_policy_nonce_generator = ->(request) do
    html = begin
      request.format.html?
    rescue ActionDispatch::Http::MimeNegotiation::InvalidType
      false
    end

    if html
      request.session[:csp_nonce] ||= request.session.id.to_s.presence || SecureRandom.hex(16)
    else
      SecureRandom.hex(16)
    end
  end
  config.content_security_policy_nonce_directives = %w[script-src]

  # CSP_REPORT_ONLY=true sends the same policy as
  # Content-Security-Policy-Report-Only: the browser reports violations in
  # its console but blocks nothing. An escape hatch for self-hosted setups
  # that inject their own scripts.
  config.content_security_policy_report_only = ActiveModel::Type::Boolean.new.cast(ENV.fetch("CSP_REPORT_ONLY", "false"))
end
