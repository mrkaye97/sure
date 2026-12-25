require "test_helper"

class AccountsNewLocalizationTest < ActiveSupport::TestCase
  TRANSLATIONS = {
    "previous" => "Zurück",
    "next" => "Weiter"
  }.freeze
end

class AccountsNewLocalizationRenderTest < ActionDispatch::IntegrationTest
  setup do
    ensure_tailwind_build
    sign_in @user = users(:family_admin)
  end

  test "English account creation preserves the keyboard controls" do
    @user.update!(locale: "en")

    get new_account_url

    assert_response :success
    assert_select "button[data-action='list-keyboard-navigation#focusPrevious']", text: "Previous", count: 1
    assert_select "button[data-action='list-keyboard-navigation#focusNext']", text: "Next", count: 1
  end
end
