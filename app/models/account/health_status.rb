# Data-quality problems on one account, shown next to its sync state on the
# account page. Each check returns an Issue or nil; a new one is a private
# `*_issue` method added to `issues`. Details stay data (negative positions);
# UI::Account::HealthStatus formats them for the viewer's family.
#
# Computed for the account the viewer opened, so it is only ever shown to
# someone who can see that account.
class Account::HealthStatus
  Issue = Data.define(:severity, :message, :details, :hint, :link) do
    def initialize(severity:, message:, details: [], hint: nil, link: nil)
      super
    end
  end

  attr_reader :account

  def initialize(account)
    @account = account
  end

  def issues
    @issues ||= [ sync_issue, negative_positions_issue ].compact
  end

  private
    # The account's own latest sync: a later one that went through clears it.
    # One still pending past Sync::VISIBLE_FOR lost its job; Sync.clean only
    # marks it stale a day later.
    def sync_issue
      sync = account.latest_sync_record
      return unless sync
      return unless sync.failed? || sync.stale? || (sync.in_progress? && !sync.visible?)

      Issue.new(
        severity: sync.failed? ? :error : :warning,
        message: sync.failed? ? "The last sync failed" : "The last sync did not finish",
        hint: "The figures here may be out of date. Sync again to bring them up to date."
      )
    end

    def negative_positions_issue
      positions = account.negative_positions
      return if positions.empty?

      Issue.new(
        severity: :warning,
        message: "Some positions went below zero",
        details: positions,
        hint: "A purchase or transfer is probably missing. Add it, or correct the trades that took the position below zero.",
        link: { text: "Review holdings", href: Rails.application.routes.url_helpers.account_path(account, tab: "holdings") }
      )
    end
end
