require "test_helper"

class Settings::ProvidersControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    # Exercise controller jobs independently of the daily login sync.
    families(:dylan_family).update!(auto_sync_on_login: false)
    ensure_tailwind_build
    # Provider credentials are instance-wide, so saving them takes a super
    # admin. Promote the fixture admin rather than switching users so the
    # family-scoped assertions below keep using dylan_family.
    users(:family_admin).update!(role: :super_admin)
    sign_in users(:family_admin)

    # Ensure provider adapters are loaded for all tests
    Provider::Factory.ensure_adapters_loaded
  end

  test "GET /settings/bank_sync redirects permanently to /settings/providers" do
    get "/settings/bank_sync"
    assert_redirected_to "/settings/providers"
    assert_equal 301, response.status
  end

  test "can access when self hosting is disabled (managed mode)" do
    Rails.configuration.stubs(:app_mode).returns("managed".inquiry)
    get settings_providers_url
    assert_response :success

    patch settings_providers_url, params: { setting: { plaid_client_id: "test123" } }
    assert_redirected_to settings_providers_url
  end

  test "a family admin cannot change instance-wide provider credentials in managed mode" do
    Rails.configuration.stubs(:app_mode).returns("managed".inquiry)
    sign_in users(:empty)

    patch settings_providers_url, params: { setting: { plaid_client_id: "attacker", plaid_secret: "attacker-secret" } }

    assert_redirected_to settings_providers_url
    assert_equal I18n.t("settings.providers.not_authorized"), flash[:alert]
    assert_nil Setting["plaid_client_id"]
    assert_nil Setting["plaid_secret"]
  end

  test "a family admin cannot change provider credentials on a self-hosted instance with several families" do
    with_self_hosting do
      sign_in users(:empty)

      patch settings_providers_url, params: { setting: { plaid_client_id: "attacker" } }

      assert_redirected_to settings_providers_url
      assert_nil Setting["plaid_client_id"]
    end
  end

  test "the admin of the only family on a self-hosted instance can change provider credentials" do
    with_self_hosting do
      Family.stubs(:count).returns(1)
      sign_in users(:empty)

      patch settings_providers_url, params: { setting: { plaid_client_id: "own-client-id" } }

      assert_redirected_to settings_providers_url
      assert_equal "own-client-id", Setting["plaid_client_id"]
    end
  ensure
    Setting["plaid_client_id"] = nil
  end

  test "instance-wide provider forms are only offered to those who may save them" do
    instance_wide_forms = Provider::ConfigurationRegistry.all.map do |config|
      connect_form_settings_providers_path(provider_key: config.provider_key)
    end

    get settings_providers_url
    assert instance_wide_forms.any? { |path| response.body.include?(path) }

    sign_in users(:empty)

    get settings_providers_url
    assert_response :success
    assert instance_wide_forms.none? { |path| response.body.include?(path) }

    get connect_form_settings_providers_path(provider_key: "plaid")
    assert_redirected_to settings_providers_path
    assert_equal I18n.t("settings.providers.not_authorized"), flash[:alert]
  end

  test "should get show when self hosting is enabled" do
    with_self_hosting do
      get settings_providers_url
      assert_response :success
    end
  end

  # Saves and errors from a row or the drawer re-render the panel by replacing
  # "<turbo_id>-providers-panel". SnapTrade never streams to it.
  test "every streamed panel renders the root its streams replace" do
    Settings::ProvidersController::FAMILY_PANELS.reject { |panel| panel[:key] == "snaptrade" }.each do |panel|
      get connect_form_settings_providers_url(provider_key: panel[:key])

      assert_response :success
      assert_select "##{panel[:turbo_id]}-providers-panel", 1, "#{panel[:key]} panel root"
    end
  end

  # The provider card reads its tagline with `default: nil`, so a missing key
  # renders a bare name rather than failing. Up shipped that way.
  test "every family panel provider has an English tagline" do
    missing = Settings::ProvidersController::FAMILY_PANEL_KEYS.reject do |key|
      I18n.exists?("settings.providers.taglines.#{key}", :en)
    end

    assert_empty missing
  end

  test "correctly identifies declared vs dynamic fields" do
    with_self_hosting do
      # plaid_client_id is a dynamic field (not defined in Setting)
      refute Setting.singleton_class.method_defined?(:plaid_client_id=),
        "plaid_client_id= should NOT be defined on Setting's singleton class"

      assert Setting.singleton_class.method_defined?(:plaid_secret=)
      assert Setting.singleton_class.method_defined?(:plaid_eu_secret=)
    end
  end

  test "updates dynamic provider fields using batch update" do
    # plaid_client_id is a dynamic field, stored as an individual entry
    with_self_hosting do
      # Clear any existing plaid settings
      Setting["plaid_client_id"] = nil

      patch settings_providers_url, params: {
        setting: { plaid_client_id: "test_client_id" }
      }

      assert_redirected_to settings_providers_url
      assert_equal "test_client_id", Setting["plaid_client_id"]
    end
  end

  test "batches declared and dynamic fields from same provider atomically" do
    # Test that multiple fields from Plaid are updated as individual entries
    with_self_hosting do
      # Clear existing fields
      Setting["plaid_client_id"] = nil
      Setting["plaid_secret"] = nil
      Setting["plaid_environment"] = nil

      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "new_client_id",
          plaid_secret: "new_secret",
          plaid_environment: "production"
        }
      }

      assert_redirected_to settings_providers_url

      # All three should be present as individual entries
      assert_equal "new_client_id", Setting["plaid_client_id"]
      assert_equal "new_secret", Setting["plaid_secret"]
      assert_equal "production", Setting["plaid_environment"]
    end
  end

  test "batches provider fields from multiple providers atomically" do
    # Test that fields from different providers are stored as individual entries
    with_self_hosting do
      # Clear existing fields
      Setting["plaid_client_id"] = nil
      Setting["plaid_secret"] = nil
      Setting["plaid_eu_client_id"] = nil
      Setting["plaid_eu_secret"] = nil

      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "plaid_client",
          plaid_secret: "plaid_secret",
          plaid_eu_client_id: "plaid_eu_client",
          plaid_eu_secret: "plaid_eu_secret"
        }
      }

      assert_redirected_to settings_providers_url

      # All fields should be present
      assert_equal "plaid_client", Setting["plaid_client_id"]
      assert_equal "plaid_secret", Setting["plaid_secret"]
      assert_equal "plaid_eu_client", Setting["plaid_eu_client_id"]
      assert_equal "plaid_eu_secret", Setting["plaid_eu_secret"]
    end
  end

  test "preserves existing dynamic fields when updating new ones" do
    # Test that updating some fields doesn't overwrite other existing fields
    with_self_hosting do
      # Set initial fields
      Setting["existing_field_1"] = "value1"
      Setting["plaid_client_id"] = "old_client_id"

      # Update one field and add a new one
      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "new_client_id",
          plaid_secret: "new_secret"
        }
      }

      assert_redirected_to settings_providers_url

      # Existing unrelated field should still be there
      assert_equal "value1", Setting["existing_field_1"]

      # Updated field should have new value
      assert_equal "new_client_id", Setting["plaid_client_id"]

      # New field should be added
      assert_equal "new_secret", Setting["plaid_secret"]
    end
  end

  test "skips placeholder values for secret fields" do
    with_self_hosting do
      # Set an initial secret value
      Setting["plaid_secret"] = "real_secret"

      # Try to update with placeholder
      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "new_client_id",
          plaid_secret: "********"  # Placeholder value
        }
      }

      assert_redirected_to settings_providers_url

      # Client ID should be updated
      assert_equal "new_client_id", Setting["plaid_client_id"]

      # Secret should remain unchanged
      assert_equal "real_secret", Setting["plaid_secret"]
    end
  end

  test "existing provider forms save and mask declared Plaid secrets" do
    %w[plaid plaid_eu].each do |provider|
      key = "#{provider}_secret"
      secret = "synthetic-#{provider}-secret"
      patch settings_providers_url, params: { setting: {
        "#{provider}_client_id" => "synthetic-client", key => secret
      } }

      assert_redirected_to settings_providers_url
      ciphertext = Setting.find_by!(var: key).value
      refute_includes ciphertext, secret
      assert_equal secret, Setting[key]
      assert_not Setting.exists?(var: "dynamic:#{key}")

      get connect_form_settings_providers_path(provider_key: provider)
      assert_response :success
      assert_select "input[name=?][type=password][value=?]", "setting[#{key}]", "********"
      refute_includes response.body, secret
      refute_includes response.body, ciphertext

      patch settings_providers_url, params: { setting: { key => "********" } }
      assert_redirected_to settings_providers_url
      assert_equal ciphertext, Setting.find_by!(var: key).value

      patch settings_providers_url, params: { setting: { key => "" } }
      assert_redirected_to settings_providers_url
      assert_nil Setting[key]
    end
  end

  test "converts blank values to nil and removes from dynamic_fields" do
    with_self_hosting do
      # Set initial values
      Setting["plaid_client_id"] = "old_value"
      assert_equal "old_value", Setting["plaid_client_id"]
      assert Setting.key?("plaid_client_id")

      patch settings_providers_url, params: {
        setting: { plaid_client_id: "  " }  # Blank string with spaces
      }

      assert_redirected_to settings_providers_url
      assert_nil Setting["plaid_client_id"]
      # Entry should be removed, not just set to nil
      refute Setting.key?("plaid_client_id"),
        "nil values should delete the entry"
    end
  end

  test "handles sequential updates to different dynamic fields safely" do
    # This test simulates what would happen if two requests tried to update
    # different dynamic fields sequentially. With individual entries,
    # all changes should be preserved without conflicts.
    with_self_hosting do
      Setting["existing_field"] = "existing_value"

      # Simulate first request updating plaid fields
      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "client_id_1",
          plaid_secret: "secret_1"
        }
      }

      # Existing field should still be there
      assert_equal "existing_value", Setting["existing_field"]

      # New fields should be added
      assert_equal "client_id_1", Setting["plaid_client_id"]
      assert_equal "secret_1", Setting["plaid_secret"]

      # Simulate second request updating different plaid fields
      patch settings_providers_url, params: {
        setting: {
          plaid_environment: "production"
        }
      }

      # All previously set fields should still be there
      assert_equal "existing_value", Setting["existing_field"]
      assert_equal "client_id_1", Setting["plaid_client_id"]
      assert_equal "secret_1", Setting["plaid_secret"]
      assert_equal "production", Setting["plaid_environment"]
    end
  end

  test "only processes valid configuration fields" do
    with_self_hosting do
      # Try to update a field that doesn't exist in any provider configuration
      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "valid_field",
          fake_field_that_does_not_exist: "should_be_ignored"
        }
      }

      assert_redirected_to settings_providers_url

      # Valid field should be updated
      assert_equal "valid_field", Setting["plaid_client_id"]

      # Invalid field should not be stored
      assert_nil Setting["fake_field_that_does_not_exist"]
    end
  end

  test "calls reload_configuration on updated providers" do
    with_self_hosting do
      # Mock the adapter class to verify reload_configuration is called
      Provider::PlaidAdapter.expects(:reload_configuration).once

      patch settings_providers_url, params: {
        setting: { plaid_client_id: "new_client_id" }
      }

      assert_redirected_to settings_providers_url
    end
  end

  test "reloads configuration for multiple providers when updated" do
    with_self_hosting do
      # Both Plaid providers (US and EU) should have their configuration reloaded
      Provider::PlaidAdapter.expects(:reload_configuration).once
      Provider::PlaidEuAdapter.expects(:reload_configuration).once

      patch settings_providers_url, params: {
        setting: {
          plaid_client_id: "plaid_client",
          plaid_eu_client_id: "plaid_eu_client"
        }
      }

      assert_redirected_to settings_providers_url
    end
  end

  test "logs errors when update fails" do
    with_self_hosting do
      # Test that errors during update are properly logged and handled gracefully
      # We'll force an error by making the []= method raise
      Setting.expects(:[]=).with("plaid_client_id", "test").raises(StandardError.new("Database error")).once

      # Mock logger to verify error is logged (pin both the exception class
      # name and the message so a regression that drops one still fails).
      Rails.logger.expects(:error).with(regexp_matches(/Failed to update provider settings: StandardError - Database error/)).once

      patch settings_providers_url, params: {
        setting: { plaid_client_id: "test" }
      }

      # Controller should handle the error gracefully with generic message (no internal details)
      assert_response :unprocessable_entity
      assert_equal "Failed to update provider settings. Please try again.", flash[:alert]
    end
  end

  test "shows no changes message when no fields are updated" do
    with_self_hosting do
      # Only send a secret field with placeholder value (which gets skipped)
      Setting["plaid_secret"] = "existing_secret"

      patch settings_providers_url, params: {
        setting: { plaid_secret: "********" }
      }

      assert_redirected_to settings_providers_url
      assert_equal "No changes were made", flash[:notice]
    end
  end

  test "POST sync_all respects recent sync throttle" do
    families(:dylan_family).update_column(:last_sync_all_attempted_at, Time.current)

    assert_no_enqueued_jobs only: SyncAllProvidersJob do
      post sync_all_settings_providers_path
    end

    assert_redirected_to settings_providers_path
    assert_equal I18n.t("settings.providers.sync_all_recently"), flash[:notice]
  end

  test "every account provider but Plaid has a family panel with its own partial" do
    panels = Settings::ProvidersController::FAMILY_PANELS
    declared = Provider::Factory.connection_declarations.map { |declaration| declaration[:key] }

    assert_equal declared - %w[plaid], panels.map { |panel| panel[:key] }
    assert_equal panels.map { |panel| panel[:title] }.uniq.size, panels.size
    panels.each do |panel|
      assert Rails.root.join("app/views/settings/providers/_#{panel[:partial]}.html.erb").exist?, "#{panel[:key]} has no panel partial"
    end
  end

  test "every family panel syncs its provider's own connection model" do
    types = Settings::ProvidersController::PANEL_SYNCABLE_TYPES

    assert_equal Settings::ProvidersController::FAMILY_PANEL_KEYS.sort, types.keys.sort
    types.each do |key, type|
      model = type.constantize
      assert model.method_defined?(:sync_later), "#{key} syncs a model that cannot sync"
      assert_equal "#{key}_items", model.table_name, "#{key} syncs another provider's model"
    end
  end

  # The sync health of a panel's connection row reads its items through
  # family_panel_items, so a newly declared panel gets a sync status of its own.
  test "family_panel_items hands each declared panel its own loaded items" do
    controller = Settings::ProvidersController.new
    keys = Settings::ProvidersController::FAMILY_PANEL_KEYS + [ "gocardless" ]
    keys.each { |key| controller.instance_variable_set(:"@#{key}_items", [ key ]) }

    items = stub_const(Settings::ProvidersController, :FAMILY_PANEL_KEYS, keys) do
      controller.send(:family_panel_items)
    end

    assert_equal keys.sort, items.keys.sort
    items.each { |key, value| assert_equal [ key ], value, "#{key} reads another provider's items" }

    without_brex = stub_const(Settings::ProvidersController, :FAMILY_PANEL_KEYS, keys - [ "brex" ]) do
      controller.send(:family_panel_items)
    end
    assert_not_includes without_brex.keys, "brex"
  end

  # The page and each panel load a provider's items with the queries its adapter declares.
  test "Bank sync and each panel load items through the declared list queries" do
    items_for = ->(connection, list) { connection[:lists].fetch(list).call(families(:dylan_family).public_send(connection[:association])) }
    connections = Provider::Factory.connection_declarations.select do |connection|
      Settings::ProvidersController::FAMILY_PANEL_KEYS.include?(connection[:key])
    end
    assert_equal Settings::ProvidersController::FAMILY_PANEL_KEYS.sort, connections.map { |connection| connection[:key] }

    get settings_providers_url
    connections.each do |connection|
      loaded = @controller.view_assigns["#{connection[:key]}_items"]
      expected = items_for.call(connection, :settings_page)
      assert_equal expected.to_sql, loaded.to_sql, connection[:key]
      assert_equal expected.includes_values, loaded.includes_values, connection[:key]
    end

    connections.each do |connection|
      get connect_form_settings_providers_path(provider_key: connection[:key])
      loaded = @controller.view_assigns["#{connection[:key]}_items"]
      expected = items_for.call(connection, :settings_panel)
      assert_equal expected.to_sql, loaded.to_sql, connection[:key]
      assert_equal expected.includes_values, loaded.includes_values, connection[:key]
    end
  end

  test "POST sync for a provider without a family panel schedules nothing" do
    Sync.where(syncable_type: "PlaidItem").delete_all

    assert_no_enqueued_jobs only: SyncJob do
      post sync_provider_settings_providers_path(provider_key: "plaid")
    end

    assert_redirected_to settings_providers_path
    assert_nil flash[:notice]
  end

  test "GET show warns on configured provider forms when self-hosted encryption keys are not explicitly configured" do
    Setting["plaid_client_id"] = "test-client-id"
    Setting["plaid_secret"] = "test-secret"
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(false)

    with_self_hosting do
      get settings_providers_url

      assert_response :success
      assert_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.title")
      assert_select 'a[href=?][target="_blank"][rel="noopener noreferrer"]',
                    "https://github.com/we-promise/sure/blob/main/docs/hosting/docker.md#encrypting-sensitive-data",
                    minimum: 1
      assert_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.message")
      assert_includes response.body, I18n.t("settings.providers.drawer_trust_statement_encryption_unconfigured")
    end
  ensure
    Setting["plaid_client_id"] = nil
    Setting["plaid_secret"] = nil
  end

  test "GET show hides provider form encryption warning in managed mode" do
    Setting["plaid_client_id"] = "test-client-id"
    Setting["plaid_secret"] = "test-secret"
    Rails.configuration.stubs(:app_mode).returns("managed".inquiry)
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(false)

    get settings_providers_url

    assert_response :success
    refute_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.title")
    assert_select 'a[href=?][target="_blank"][rel="noopener noreferrer"]',
                  "https://github.com/we-promise/sure/blob/main/docs/hosting/docker.md#encrypting-sensitive-data",
                  count: 0
    refute_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.message")
    refute_includes response.body, I18n.t("settings.providers.drawer_trust_statement_encryption_unconfigured")
  ensure
    Setting["plaid_client_id"] = nil
    Setting["plaid_secret"] = nil
  end

  test "GET show warns when encryption keys are auto-derived from a known compromised secret" do
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(true)
    ActiveRecordEncryptionConfig.stubs(:explicitly_configured?).returns(false)
    ActiveRecordEncryptionConfig.stubs(:using_known_compromised_secret_key_base?).returns(true)

    get settings_providers_url

    assert_response :success
    assert_includes response.body, I18n.t("settings.securities.show.compromised_secret_warning.title")
  end

  # Explicit keys are not derived from SECRET_KEY_BASE, so the banner's
  # "encryption keys are not actually secret" does not apply to them.
  test "GET show hides compromised secret warning when encryption keys are set explicitly" do
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(true)
    ActiveRecordEncryptionConfig.stubs(:explicitly_configured?).returns(true)
    ActiveRecordEncryptionConfig.stubs(:using_known_compromised_secret_key_base?).returns(true)

    get settings_providers_url

    assert_response :success
    refute_includes response.body, I18n.t("settings.securities.show.compromised_secret_warning.title")
  end

  test "GET show hides compromised secret warning when encryption keys are not explicitly configured" do
    # The "not configured at all" warning takes priority; don't show both.
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(false)
    ActiveRecordEncryptionConfig.stubs(:using_known_compromised_secret_key_base?).returns(true)

    get settings_providers_url

    assert_response :success
    refute_includes response.body, I18n.t("settings.securities.show.compromised_secret_warning.title")
  end

  test "GET show hides compromised secret warning in managed mode" do
    Rails.configuration.stubs(:app_mode).returns("managed".inquiry)
    ActiveRecordEncryptionConfig.stubs(:ready?).returns(true)
    ActiveRecordEncryptionConfig.stubs(:using_known_compromised_secret_key_base?).returns(true)

    get settings_providers_url

    assert_response :success
    refute_includes response.body, I18n.t("settings.securities.show.compromised_secret_warning.title")
  end

  test "GET show hides provider form encryption warning when only runtime-generated keys are available" do
    # Regression test for issue #3142: self-hosted installs relying on the
    # SECRET_KEY_BASE auto-generation fallback (explicitly_configured? false,
    # runtime_configured? true) must NOT see the "encryption keys missing" warning.
    Setting["plaid_client_id"] = "test-client-id"
    Setting["plaid_secret"] = "test-secret"
    Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    ActiveRecordEncryptionConfig.stubs(:explicitly_configured?).returns(false)
    ActiveRecordEncryptionConfig.stubs(:runtime_configured?).returns(true)

    get settings_providers_url

    assert_response :success
    refute_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.title")
    refute_includes response.body, I18n.t("settings.providers.provider_setup_encryption_warning.message")
  ensure
    Setting["plaid_client_id"] = nil
    Setting["plaid_secret"] = nil
  end

  test "non-admin users cannot update providers" do
    with_self_hosting do
      sign_in users(:family_member)

      patch settings_providers_url, params: {
        setting: { plaid_client_id: "test" }
      }

      assert_redirected_to root_path
      assert_equal "Not authorized", flash[:alert]

      # Value should not have changed
      assert_nil Setting["plaid_client_id"]
    end
  end

  test "uses singleton_class method_defined to detect declared fields" do
    with_self_hosting do
      # This test verifies the difference between respond_to? and singleton_class.method_defined?

      # twelve_data_api_key is a declared field
      assert Setting.singleton_class.method_defined?(:twelve_data_api_key=),
        "twelve_data_api_key= should be defined on Setting's singleton class"
      assert Setting.respond_to?(:twelve_data_api_key=),
        "respond_to? should return true for declared field"

      # plaid_client_id is a dynamic field
      refute Setting.singleton_class.method_defined?(:plaid_client_id=),
        "plaid_client_id= should NOT be defined on Setting's singleton class"
      refute Setting.respond_to?(:plaid_client_id=),
        "respond_to? should return false for dynamic field"

      # Both methods currently return the same result, but singleton_class.method_defined?
      # is more explicit and reliable for checking if a method is actually defined
    end
  end
end
