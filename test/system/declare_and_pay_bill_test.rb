require "application_system_test_case"

class DeclareAndPayBillTest < ApplicationSystemTestCase
  teardown do
    travel_back
  end

  setup do
    sign_in @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    @family = @user.family
    @account = accounts(:depository)
  end

  test "declare rent, allocate a real payment, watch it stay partial, settle it" do
    # due lands ten days out. Late in a month that crosses into the next one,
    # which files the row under a different section with a different subline,
    # so the clock is pinned where the test's premise holds.
    travel_to Date.current.beginning_of_month + 9.days

    due = Date.current + 10
    payment = @account.entries.create!(
      date: Date.current - 1, amount: 537.50, currency: "USD", name: "WATSON PROPERTY LLC",
      entryable: Transaction.new
    )

    visit recurring_transactions_url
    click_on I18n.t("recurring_transactions.new.title")
    fill_in I18n.t("recurring_transactions.form.name_label"), with: "Watson Property"
    fill_in I18n.t("recurring_transactions.form.amount_label"), with: "2150"
    # A Date, not a typed string: Capybara sets it as ISO, where typed digits
    # land in whatever day/month order the browser's locale uses.
    fill_in I18n.t("recurring_transactions.form.first_due_on_label"), with: due
    # Account is optional (DS::Select is a custom combobox; the family
    # fallback covers candidates), so the bill is declared without one.
    click_button I18n.t("recurring_transactions.form.submit")

    assert_text "Watson Property"

    bill = @family.recurring_transactions.find_by!(name: "Watson Property")
    occurrence = bill.recurring_occurrences.find_by!(due_on: due)
    visit recurring_occurrence_url(occurrence)
    assert_text I18n.t("recurring_occurrences.show.remaining", amount: "$2,150.00")

    # This bill was declared a moment ago, so the matcher knows it only by the
    # name that was typed. "WATSON PROPERTY LLC" is not yet one of its names,
    # so there is honestly nothing to suggest -- and the wider list is open
    # rather than collapsed, because otherwise that would be a dead end.
    assert_text I18n.t("recurring_occurrences.show.no_ranked_candidates")
    assert_text payment.name

    # Attach the real $537.50 payment. Every candidate row IS its own button,
    # so there is one tap target per transaction rather than a small one beside
    # the text.
    within(find("form", text: payment.name, match: :first)) do
      find("button").click
    end

    # $537.50 against $2,150 leaves the bill partly paid rather than settled.
    assert_text I18n.t("recurring_allocations.create.success")
    visit recurring_occurrence_url(occurrence)
    assert_text I18n.t("recurring_occurrences.show.remaining", amount: "$1,612.50")

    click_on I18n.t("recurring_occurrences.show.mark_paid")
    # Synchronize on durable page state, not the toast: toasts auto-dismiss on
    # their own clock and have burned CI runs before (TradesTest). The drawer's
    # remaining-amount line vanishing proves the settle round-tripped.
    assert_no_text I18n.t("recurring_occurrences.show.remaining", amount: "$1,612.50")

    assert occurrence.reload.paid?
    assert_equal 2, occurrence.allocations.count
    assert_equal 2150, occurrence.allocations.sum(:allocated_amount)
  end

  test "declare a bill by searching every transaction and picking one" do
    charge = @account.entries.create!(
      date: Date.current - 3, amount: 537.50, currency: "USD", name: "WATSON PROPERTY LLC",
      entryable: Transaction.new
    )

    visit recurring_transactions_url
    click_on I18n.t("recurring_transactions.new.title")

    # A dead-end search first: nothing matches, and the way back works.
    click_on I18n.t("recurring_transactions.new.search_all_cta")
    fill_in I18n.t("recurring_transactions.pick_entry.search_placeholder"), with: "zzz-nothing"
    find("input[name='q']").send_keys(:enter)
    assert_text I18n.t("recurring_transactions.pick_entry.no_results", query: "zzz-nothing")

    click_on I18n.t("recurring_transactions.pick_entry.back")
    assert_field I18n.t("recurring_transactions.form.name_label"), with: ""

    # Now the real search: find the charge, pick it, land in a prefilled form.
    click_on I18n.t("recurring_transactions.new.search_all_cta")
    fill_in I18n.t("recurring_transactions.pick_entry.search_placeholder"), with: "WATSON"
    find("input[name='q']").send_keys(:enter)

    click_on "WATSON PROPERTY LLC"

    assert_field I18n.t("recurring_transactions.form.name_label"), with: "WATSON PROPERTY LLC"
    assert_field I18n.t("recurring_transactions.form.amount_label"), with: "537.50"
    click_button I18n.t("recurring_transactions.form.submit")

    assert_text "WATSON PROPERTY LLC"
    bill = @family.recurring_transactions.find_by!(name: "WATSON PROPERTY LLC")
    assert_equal charge.account_id, bill.account_id, "the picked entry's account rides the prefill"
  end
end
