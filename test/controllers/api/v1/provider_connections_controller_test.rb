# frozen_string_literal: true

require "test_helper"

class Api::V1::ProviderConnectionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @plaid_item = @family.plaid_items.create!(name: "Second bank", plaid_id: "second_item", access_token: "second-token")

    @user.api_keys.active.destroy_all

    @api_key = ApiKey.create!(
      user: @user,
      name: "Test Read Key",
      scopes: [ "read" ],
      display_key: "test_read_#{SecureRandom.hex(8)}",
      source: "web"
    )

    @read_write_key = ApiKey.create!(
      user: @user,
      name: "Test Read-Write Key",
      scopes: [ "read_write" ],
      display_key: "test_rw_#{SecureRandom.hex(8)}",
      source: "mobile"
    )

    redis = Redis.new
    redis.del("api_rate_limit:#{@api_key.id}")
    redis.del("api_rate_limit:#{@read_write_key.id}")
  end

  test "returns only owned or shared linked account IDs while keeping connection counts" do
    @api_key.update!(user: users(:family_member))
    owned = accounts(:other_asset)
    owned.update!(owner: users(:family_member))
    visible = [ owned, accounts(:credit_card) ]
    hidden = accounts(:investment)
    (visible + [ hidden ]).each_with_index do |account, index|
      provider_account = @plaid_item.plaid_accounts.create!(plaid_id: "visibility-#{index}", plaid_type: "depository", name: "Bank account", currency: "USD", current_balance: 0)
      AccountProvider.create!(account: account, provider: provider_account)
    end

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success
    connection = JSON.parse(response.body)["data"].find { |row| row["provider"] == "plaid" && row["id"] == @plaid_item.id }
    assert_equal visible.map(&:id).sort, connection.dig("accounts", "linked_account_ids")
    assert_equal 3, connection.dig("accounts", "linked_count")
    refute_includes connection.dig("accounts", "linked_account_ids"), hidden.id
  end

  test "includes accessible legacy links and excludes inaccessible legacy links" do
    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success
    connection = JSON.parse(response.body)["data"].find { |row| row["provider"] == "plaid" && row["id"] == plaid_items(:one).id }
    assert_equal [ accounts(:connected).id ], connection.dig("accounts", "linked_account_ids")
    assert_equal 1, connection.dig("accounts", "linked_count")

    @api_key.update!(user: users(:family_member))
    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success
    connection = JSON.parse(response.body)["data"].find { |row| row["provider"] == "plaid" && row["id"] == plaid_items(:one).id }
    assert_equal [], connection.dig("accounts", "linked_account_ids")
  end

  test "lists provider connection status for current family" do
    failed_sync = @plaid_item.syncs.create!(
      status: "failed",
      failed_at: Time.current,
      error: "secret token failed"
    )

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    json_response = JSON.parse(response.body)
    plaid_connection = json_response["data"].detect do |connection|
      connection["id"] == @plaid_item.id && connection["provider"] == "plaid"
    end

    assert_not_nil plaid_connection
    assert_equal "plaid", plaid_connection["provider"]
    assert_equal "PlaidItem", plaid_connection["provider_type"]
    assert_equal @plaid_item.name, plaid_connection["name"]
    assert_equal @plaid_item.status, plaid_connection["status"]
    assert_includes [ true, false ], plaid_connection["requires_update"]
    assert_includes [ true, false ], plaid_connection["credentials_configured"]
    assert_includes [ true, false ], plaid_connection["scheduled_for_deletion"]
    assert_includes [ true, false ], plaid_connection["pending_account_setup"]
    assert_equal @plaid_item.plaid_accounts.count, plaid_connection["accounts"]["total_count"]
    assert_equal failed_sync.id, plaid_connection["sync"]["latest"]["id"]
    assert_equal true, plaid_connection["sync"]["latest"]["error"]["present"]
    assert_equal "Sync failed", plaid_connection["sync"]["latest"]["error"]["message"]
  end

  test "reports failed sync errors as present without exposing raw messages" do
    failed_sync = @plaid_item.syncs.create!(
      status: "failed",
      failed_at: Time.current,
      error: nil
    )

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    plaid_connection = JSON.parse(response.body)["data"].detect do |connection|
      connection["id"] == @plaid_item.id && connection["provider"] == "plaid"
    end

    assert_equal failed_sync.id, plaid_connection["sync"]["latest"]["id"]
    assert_equal true, plaid_connection["sync"]["latest"]["error"]["present"]
    assert_equal "Sync failed", plaid_connection["sync"]["latest"]["error"]["message"]
  end

  test "reports stale sync errors as present" do
    stale_sync = @plaid_item.syncs.create!(
      status: "stale",
      syncing_at: 2.days.ago
    )

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    plaid_connection = JSON.parse(response.body)["data"].detect do |connection|
      connection["id"] == @plaid_item.id && connection["provider"] == "plaid"
    end

    assert_equal stale_sync.id, plaid_connection["sync"]["latest"]["id"]
    assert_equal true, plaid_connection["sync"]["latest"]["error"]["present"]
    assert_equal "Sync became stale before completion", plaid_connection["sync"]["latest"]["error"]["message"]
  end

  test "does not expose provider secrets or raw sync errors" do
    @plaid_item.syncs.create!(
      status: "failed",
      failed_at: Time.current,
      error: "raw provider token secret"
    )

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    refute_includes response.body, @plaid_item.access_token
    refute_includes response.body, "raw provider token secret"
  end

  test "fails closed when credential readiness is unknown" do
    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    plaid_connection = JSON.parse(response.body)["data"].detect do |connection|
      connection["provider"] == "plaid"
    end

    assert_not_nil plaid_connection
    assert_includes [ true, false ], plaid_connection["requires_update"]
    assert_equal false, plaid_connection["credentials_configured"]
    assert_includes [ true, false ], plaid_connection["scheduled_for_deletion"]
    assert_includes [ true, false ], plaid_connection["pending_account_setup"]
  end

  test "excludes another family's provider connections" do
    other_item = families(:empty).plaid_items.create!(name: "Other bank", plaid_id: "other_item", access_token: "token")

    get api_v1_provider_connections_url, headers: api_headers(@api_key)
    assert_response :success

    ids = JSON.parse(response.body)["data"].map { |connection| connection["id"] }
    assert_not_includes ids, other_item.id
  end

  test "read_write key can list provider connection status" do
    get api_v1_provider_connections_url, headers: api_headers(@read_write_key)
    assert_response :success
  end

  test "returns an empty list when no provider connections exist" do
    ProviderConnectionStatus.stub(:for_family, []) do
      get api_v1_provider_connections_url, headers: api_headers(@api_key)
    end

    assert_response :success
    assert_equal [], JSON.parse(response.body)["data"]
  end

  test "requires authentication" do
    get api_v1_provider_connections_url
    assert_response :unauthorized
  end

  test "rejects api keys without read scope" do
    write_only_key = ApiKey.new(
      user: @user,
      name: "Test Write Key",
      scopes: [ "write" ],
      display_key: "test_write_#{SecureRandom.hex(8)}",
      source: "monitoring"
    ).tap { |api_key| api_key.save!(validate: false) }

    get api_v1_provider_connections_url, headers: api_headers(write_only_key)
    assert_response :forbidden
  end

  test "does not leak internal provider status errors" do
    ProviderConnectionStatus.stub(:for_family, ->(_family, **_options) { raise StandardError, "secret provider failure" }) do
      get api_v1_provider_connections_url, headers: api_headers(@api_key)
    end

    assert_response :internal_server_error
    assert_equal "internal_server_error", JSON.parse(response.body)["error"]
    refute_includes response.body, "secret provider failure"
  end

  private

    def api_headers(api_key)
      { "X-Api-Key" => api_key.plain_key }
    end
end
