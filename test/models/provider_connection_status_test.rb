# frozen_string_literal: true

require "test_helper"

class ProviderConnectionStatusTest < ActiveSupport::TestCase
  test "legacy Plaid links are counted and returned without per-account queries" do
    provider = ProviderConnectionStatus::PROVIDERS.find { |entry| entry[:key] == "plaid" }
    item = plaid_items(:one)
    ActiveRecord::Associations::Preloader.new(records: [ item ], associations: { plaid_accounts: [ :account_provider, :account ] }).call
    account_id = accounts(:connected).id
    status = nil

    assert_no_queries do
      status = ProviderConnectionStatus.new(provider, item, { syncing: false }, Set[account_id]).to_h
    end

    assert_equal [ accounts(:connected).id ], status.dig(:accounts, :linked_account_ids)
    assert_equal 1, status.dig(:accounts, :linked_count)
    assert_equal 0, status.dig(:accounts, :unlinked_count)
  end

  test "provider registry covers syncable family provider item associations" do
    expected_registry = Family.reflect_on_all_associations(:has_many).filter_map do |association|
      next unless association.name.to_s.end_with?("_items")
      next unless association.klass.included_modules.include?(Syncable)

      { association: association.name, type: association.klass.name }
    end

    registered_registry = ProviderConnectionStatus::PROVIDERS.map do |provider|
      { association: provider[:association], type: provider[:type] }
    end

    assert_equal expected_registry.sort_by { |entry| entry[:association].to_s },
                 registered_registry.sort_by { |entry| entry[:association].to_s }
  end
end
