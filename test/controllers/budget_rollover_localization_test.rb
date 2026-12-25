require "test_helper"

class BudgetRolloverLocalizationTest < ActionDispatch::IntegrationTest
  setup do
    ensure_tailwind_build
    sign_in @user = users(:family_admin)
    @budget = budgets(:one)
    @category = @budget.family.categories.create!(name: "Synthetic rollover category", color: "#4da568")
    @budget_category = @budget.budget_categories.create!(
      category: @category, budgeted_spending: 100, currency: "USD", rollover_enabled: true
    )
  end

  test "English category form preserves rollover copy" do
    @user.update!(locale: "en")
    get budget_budget_categories_path(@budget)

    assert_response :success
    assert_select "label", text: "Rollover"
    assert_select "div[title=?]", "Keep this category's unspent money from one month to the next"
  end
end
