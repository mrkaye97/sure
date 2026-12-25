# frozen_string_literal: true

require "test_helper"

class SettingsHelperTest < ActionView::TestCase
  test "provider_summary for snaptrade is off when family has no snaptrade items" do
    @snaptrade_items = []

    assert_equal({ status: :off }, provider_summary("snaptrade"))
  end

  test "provider_summary for snaptrade is off when no item is authorized" do
    item = OpenStruct.new(credentials_configured?: false)
    @snaptrade_items = [ item ]

    assert_equal({ status: :off }, provider_summary("snaptrade"))
  end

  test "provider_summary for trading212 is off without connections" do
    @trading212_items = []

    assert_equal({ status: :off }, provider_summary("trading212"))
  end

  # An { status: :off } summary lists a connected provider under Available.
  # One key at a time, so a summary that reads another provider's items fails too.
  test "provider_summary is not off for any connected family panel provider" do
    item = OpenStruct.new(credentials_configured?: true)

    off = Settings::ProvidersController::FAMILY_PANEL_KEYS.select do |key|
      instance_variable_set(:"@#{key}_items", [ item ])
      status = provider_summary(key)[:status]
      instance_variable_set(:"@#{key}_items", nil)
      status == :off
    end

    assert_empty off
  end

  # The summary follows the adapter's panel declaration, so a provider the
  # generator adds needs no case of its own.
  test "provider_summary summarises a newly declared panel provider from its items" do
    @gocardless_items = [ OpenStruct.new ]

    stub_const(Settings::ProvidersController, :FAMILY_PANEL_KEYS, Settings::ProvidersController::FAMILY_PANEL_KEYS + [ "gocardless" ]) do
      assert_equal({ status: :ok, last_synced_at: nil }, provider_summary("gocardless"))
    end
    assert_equal({ status: :off }, provider_summary("gocardless"))
  end

  # Plaid EU has no panel of its own; its configuration form says whether it is set up.
  test "provider_summary for plaid_eu follows its configuration, whatever the key's case" do
    @provider_configurations = [ OpenStruct.new(provider_key: "plaid_eu", configured?: true) ]
    assert_equal({ status: :ok }, provider_summary(:PLAID_EU))

    @provider_configurations = [
      OpenStruct.new(provider_key: "plaid", configured?: true),
      OpenStruct.new(provider_key: "plaid_eu", configured?: false)
    ]
    assert_equal({ status: :off }, provider_summary(:PLAID_EU))
    assert_equal({ status: :ok }, provider_summary("plaid"))
  end
end
