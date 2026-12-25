module Breadcrumbable
  extend ActiveSupport::Concern

  # Controllers whose page name is not their titleized controller name.
  PAGE_NAMES = {
    "appearances" => "Appearance",
    "budget_categories" => "Budget categories",
    "credit_cards" => "Credit cards",
    "depositories" => "Cash accounts",
    "family_exports" => "Exports",
    "family_merchants" => "Merchants",
    "hostings" => "Self-Hosting",
    "onboardings" => "Onboarding",
    "other_assets" => "Other assets",
    "other_liabilities" => "Other liabilities",
    "pending_duplicate_merges" => "Duplicate review",
    "plaid_items" => "Plaid",
    "profiles" => "Profile Info",
    "recurring_transactions" => "Recurring",
    "registrations" => "Sign up",
    "sessions" => "Sign in",
    "splits" => "Split",
    "subscriptions" => "Subscription",
    "transfer_matches" => "Transfer matches"
  }.freeze

  included do
    helper_method :breadcrumbs
  end

  private
    # Controllers can still override by assigning @breadcrumbs in their action.
    def breadcrumbs
      @breadcrumbs || default_breadcrumbs
    end

    def default_breadcrumbs
      [
        [ "Home", root_path ],
        [ PAGE_NAMES.fetch(controller_name) { controller_name.titleize }, nil ]
      ]
    end

    # Trail prefix for pages living under the Plan hub (budgets).
    # Preview users reach them through /plan, so their trail starts
    # Home > Plan; without the flag it's the plain Home prefix.
    def plan_breadcrumb_prefix
      prefix = [ [ "Home", root_path ] ]
      prefix << [ "Plan", plan_path ] if preview_features_enabled?
      prefix
    end
end
