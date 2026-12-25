require "application_system_test_case"

class SettingsTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)

    # Base settings available to all users
    @settings_links = [
      [ "Accounts", accounts_path ]
    ]

    @settings_links << [ "Bank sync", settings_providers_path ] if @user.admin?

    @settings_links += [
      [ "Preferences", settings_preferences_path ],
      [ "Profile Info", settings_profile_path ],
      [ "Categories", categories_path ],
      [ "Tags", tags_path ],
      [ "Rules", rules_path ],
      [ "Merchants", family_merchants_path ]
    ]
  end

  test "can access settings from sidebar" do
    open_settings_from_sidebar
    assert_selector "h1", text: "Accounts"
    assert_current_path accounts_path, ignore_query: true

    @settings_links.each do |name, path|
      click_link name, match: :first
      assert_selector "h1", text: name
      assert_current_path path
    end
  end

  test "can update self hosting settings" do
    sign_in users(:sure_support_staff)
    Rails.application.config.app_mode.stubs(:self_hosted?).returns(true)
    Provider::Registry.stubs(:get_provider).with(:yahoo_finance).returns(stub(health_status: :healthy))
    open_settings_from_sidebar
    assert_selector "li", text: "Self-Hosting"
    click_link "Self-Hosting", match: :first
    assert_current_path settings_hosting_path
    assert_selector "h1", text: "Self-Hosting"
    find("select#setting_onboarding_state").select("Closed")
    within("select#setting_onboarding_state") do
      assert_selector "option[selected]", text: "Closed"
    end
  end

  test "does not show payment link if self hosting" do
    Rails.application.config.app_mode.stubs(:self_hosted?).returns(true)
    open_settings_from_sidebar
    assert_no_selector "li", text: I18n.t("settings.settings_nav.payment_label")
  end

  # Escape is also the settings nav's hotkey back to the page before settings.
  test "Escape closes an open dialog instead of leaving settings" do
    visit tags_path
    click_on I18n.t("tags.index.new"), match: :first
    assert_selector "dialog[open]"

    page.send_keys(:escape)

    assert_no_selector "dialog[open]"
    assert_current_path tags_path
  end

  test "searching settings finds a setting by its own text and opens its page with the keyboard" do
    visit settings_profile_path

    fill_in I18n.t("settings.settings_search.placeholder"), with: I18n.t("settings.preferences.show.budget_title")

    budget_title = I18n.t("settings.preferences.show.budget_title")
    assert_selector "[role=option][aria-selected=true]", text: budget_title
    assert_selector "[role=option][aria-selected=true]", text: I18n.t("settings.settings_nav.preferences_label")
    assert_selector "[role=option][aria-selected=true][href*='#:~:text='][data-turbo=false]"

    page.send_keys(:enter)

    assert_current_path settings_preferences_path
    assert_selector "h2", text: budget_title
  end

  test "settings search finds the name of a toggle but not its description" do
    visit settings_profile_path
    search = find_field(I18n.t("settings.settings_search.placeholder"))

    search.fill_in with: I18n.t("settings.preferences.show.investment_contributions_as_spending")
    assert_selector "[data-settings-search-target=results] [role=option]", text: I18n.t("settings.preferences.show.investment_contributions_as_spending")

    search.fill_in with: I18n.t("settings.preferences.show.investment_contributions_as_spending_hint")
    assert_selector "[data-settings-search-target=empty]"
  end

  test "settings search lists pages first when their name matches and reports when nothing matches" do
    visit settings_profile_path
    search = find_field(I18n.t("settings.settings_search.placeholder"))

    search.fill_in with: "pref"
    assert_selector "[role=option][aria-selected=true]", text: I18n.t("settings.settings_nav.preferences_label")

    search.fill_in with: "zzzz"
    assert_selector "[data-settings-search-target=empty]", text: I18n.t("settings.settings_search.no_results")
    assert_no_selector "[data-settings-search-target=results] [role=option]"
  end

  test "slash focuses settings search and Escape clears it before leaving the field" do
    visit settings_profile_path

    # Selenium treats a lone "/" as a file path, so send the keydown directly.
    page.execute_script('document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "/", bubbles: true }))')
    assert_selector "input[type=search]:focus"

    page.send_keys("tags")
    assert_selector "[data-settings-search-target=item]:not(.hidden)", text: I18n.t("settings.settings_nav.tags_label")

    page.send_keys(:escape)
    assert_field I18n.t("settings.settings_search.placeholder"), with: ""
    assert_current_path settings_profile_path
    assert_selector "nav", text: I18n.t("settings.settings_nav.tags_label")
  end

  test "does not show admin settings to non-admin users" do
    # Visit accounts path directly as non-admin user to avoid user menu issues
    visit new_session_path
    within %(form[action='#{sessions_path}']) do
      fill_in "Email", with: users(:family_member).email
      fill_in "Password", with: user_password_test
      click_on "Log in"
    end

    # Go directly to accounts (settings) page
    visit accounts_path

    # Assert that admin-only settings are not present in the navigation
    assert_no_selector "li", text: "Bank sync"
  end

  private

    def open_settings_from_sidebar
      user_menu = find("div[data-testid=user-menu]", match: :first, visible: :visible)
      within user_menu do
        find("[data-DS--popover-target='button']", match: :first).click
        click_link "Settings", match: :first
      end
    end
end
