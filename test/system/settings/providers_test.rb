require "application_system_test_case"

class Settings::ProvidersTest < ApplicationSystemTestCase
  setup do
    @user = users(:family_admin)
    # Registry-driven provider forms (Plaid) edit instance-wide credentials and
    # are only shown to a super admin; promote the fixture admin so the family
    # panels below keep using dylan_family.
    @user.update!(role: :super_admin)
    @family = families(:dylan_family)
    login_as @user
  end

  test "search input filters provider cards by name" do
    visit settings_providers_path

    find('[data-providers-filter-target="input"]').set("Plaid EU")

    assert_selector "a[data-providers-filter-target='card']", text: /Plaid EU/i
  end

  test "search shows the empty filter message when no provider matches" do
    visit settings_providers_path

    find('[data-providers-filter-target="input"]').set("zzz_no_match_zzz")

    assert_selector '[data-providers-filter-target="empty"]', text: I18n.t("settings.providers.empty_filter")
    assert_no_selector "a[data-providers-filter-target='card']", visible: true
  end

  test "available providers render as a card grid" do
    visit settings_providers_path

    within available_provider_cards_container do
      assert_text "Plaid EU"
      assert_selector "a[data-turbo-frame='drawer']", minimum: 1
    end
  end

  test "configured plaid_eu surfaces in Your connections instead of Available" do
    Setting["plaid_eu_client_id"] = "test_eu_client"
    Setting["plaid_eu_secret"] = "test_eu_secret"

    visit settings_providers_path

    assert_selector "details summary h3", text: "Plaid EU"
    assert_no_selector "a[data-providers-filter-target='card']", text: /Plaid EU/i
  end

  test "clear filters button resets search input and chip state" do
    visit settings_providers_path

    find('[data-providers-filter-target="input"]').set("zzz_no_match_zzz")
    assert_selector '[data-providers-filter-target="empty"]', visible: true

    click_on I18n.t("settings.providers.clear_filter")

    assert_no_selector '[data-providers-filter-target="empty"]', visible: true
    assert_equal "", find('[data-providers-filter-target="input"]').value
    assert_selector "a[data-providers-filter-target='card']", text: /Plaid EU/i
  end

  private

    # Card grid rendered after the `#available` group heading (following sibling div.grid)
    def available_provider_cards_container
      find("#available").find(:xpath, "following-sibling::div[contains(concat(' ', normalize-space(@class), ' '), ' grid ')]")
    end
end
