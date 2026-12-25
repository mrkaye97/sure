# The account's data-quality problems (Account::HealthStatus), shown under its
# header, where the page shows the sync state.
class UI::Account::HealthStatus < ApplicationComponent
  def initialize(account:)
    @account = account
  end

  def issues
    @issues ||= Account::HealthStatus.new(@account).issues
  end

  def render?
    issues.any?
  end

  # Only the negative-positions issue lists details: one Account::NegativePosition each.
  def detail_text(position)
    "#{position.security.name.presence || position.security.ticker} (#{position.security.ticker}): below zero from #{helpers.format_date(position.first_date)}, lowest #{helpers.format_quantity(position.lowest_qty, exact: true)}"
  end
end
