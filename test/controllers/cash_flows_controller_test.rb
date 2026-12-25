require "test_helper"

class CashFlowsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    @dates = { start_date: "2024-02-01", end_date: "2024-02-29" }
  end

  test "requires a browser session even when an API key is supplied" do
    get dashboard_cash_flow_path, params: @dates, headers: { "X-Api-Key" => api_key.display_key }
    assert_redirected_to new_session_path
  end

  test "requires the current user's preview opt-in" do
    sign_in @user
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    users(:family_member).update!(preferences: { "preview_features_enabled" => true })
    get dashboard_cash_flow_path, params: @dates
    assert_redirected_to root_path
  end

  test "retains ordinary onboarding and inactive-session checks" do
    sign_in @user
    @user.update!(onboarded_at: nil)
    get dashboard_cash_flow_path, params: @dates
    assert_redirected_to onboarding_path
    @user.update_column(:active, false)
    get dashboard_cash_flow_path, params: @dates
    assert_redirected_to new_session_path
  end

  test "groups the graph by account on request and rejects unknown groupings" do
    sign_in @user
    get dashboard_cash_flow_path(@dates.merge(group_by: "account"))
    assert_response :success
    assert_equal "net_by_account", response.parsed_body.dig("sankey", "basis")

    get dashboard_cash_flow_path(@dates)
    assert_equal "net_by_category", response.parsed_body.dig("sankey", "basis")

    get dashboard_cash_flow_path(@dates.merge(group_by: "merchant"))
    assert_response :unprocessable_entity
    assert_equal "invalid_group_by", response.parsed_body["error"]
  end

  test "rejects incomplete malformed and reversed date ranges" do
    sign_in @user
    [ {}, { start_date: "2024-01-01" }, { start_date: "2024-02-30", end_date: "2024-03-01" },
      { start_date: "2024-2-1", end_date: "2024-03-01" }, { start_date: "2024-03-01", end_date: "2024-02-01" },
      { start_date: [ "2024-01-01" ], end_date: "2024-03-01" } ].each do |dates|
      get dashboard_cash_flow_path, params: dates
      assert_response :unprocessable_entity
      assert_equal "invalid_period", response.parsed_body["error"]
    end
  end

  test "preserves explicit range bounds and empty graphs" do
    sign_in @user
    get dashboard_cash_flow_path, params: { start_date: "1900-01-01", end_date: "1900-01-02" }
    assert_response :success
    assert_empty response.parsed_body.dig("sankey", "nodes")
    get dashboard_cash_flow_path, params: { start_date: "2099-01-01", end_date: "2099-01-02" }
    assert_response :success
    assert_equal "2099-01-02", response.parsed_body.dig("period", "end_date")
  end

  private
    def api_key
      ApiKey.create!(user: @user, name: "Graph Read", scopes: [ "read" ],
        display_key: "test_ro_#{SecureRandom.hex(8)}", source: "mobile")
    end
end
