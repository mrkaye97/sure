require "test_helper"

class PagesRenderTest < ActionDispatch::IntegrationTest
  setup do
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ApplicationController.any_instance.stubs(:redis_connected?).returns(true)
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.to_h.merge("preview_features_enabled" => true))
    sign_in @user
  end

  test "main pages render" do
    month = Budget.date_to_param(Date.current)

    paths = [
      root_path,
      accounts_path,
      new_account_path,
      transactions_path,
      new_transaction_path,
      transactions_categorize_path,
      transaction_path(entries(:transaction)),
      trade_path(entries(:trade)),
      valuation_path(entries(:valuation)),
      transfer_path(transfers(:one)),
      holding_path(holdings(:one)),
      budget_path(month),
      budget_budget_categories_path(month),
      plan_path,
      portfolio_path,
      reports_path,
      retirement_plan_path,
      recurring_transactions_path,
      new_recurring_transaction_path,
      auto_matches_path,
      categories_path,
      tags_path,
      family_merchants_path,
      rules_path,
      new_rule_path(resource_type: "transaction"),
      imports_path,
      new_import_path,
      family_exports_path,
      settings_profile_path,
      settings_preferences_path,
      settings_appearance_path,
      settings_providers_path,
      settings_classifier_path,
      settings_hosting_path
    ]
    paths += @user.family.accounts.map { |account| account_path(account) }
    paths += @user.family.accounts.map { |account| edit_account_path(account) }

    failures = paths.filter_map do |path|
      get path
      "#{path}: #{response.status} #{response.location}" unless response.status == 200
    end

    assert_empty failures
  end

  test "sign in page renders" do
    get new_session_path
    assert_response :ok
  end
end
