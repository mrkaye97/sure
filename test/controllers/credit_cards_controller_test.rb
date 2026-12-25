require "test_helper"

class CreditCardsControllerTest < ActionDispatch::IntegrationTest
  include AccountableResourceInterfaceTest

  setup do
    sign_in @user = users(:family_admin)
    @account = accounts(:credit_card)
  end

  test "creates with credit card details" do
    assert_difference -> { Account.count } => 1,
      -> { CreditCard.count } => 1,
      -> { Valuation.count } => 1,
      -> { Entry.count } => 1 do
      post credit_cards_path, params: {
        account: {
          name: "New Credit Card",
          balance: 1000,
          currency: "USD",
          institution_name: "Amex",
          institution_domain: "americanexpress.com",
          notes: "Primary card",
          accountable_type: "CreditCard",
          accountable_attributes: {
            available_credit: 5000,
            minimum_payment: 25.51,
            apr: 15.99,
            expiration_date: 2.years.from_now.to_date,
            annual_fee: 99
          }
        }
      }
    end

    created_account = Account.order(:created_at).last

    assert_equal "New Credit Card", created_account.name
    assert_equal 1000, created_account.balance
    assert_equal "USD", created_account.currency
    assert_equal "Amex", created_account[:institution_name]
    assert_equal "americanexpress.com", created_account[:institution_domain]
    assert_equal "Primary card", created_account[:notes]
    assert_equal 5000, created_account.accountable.available_credit
    assert_equal 25.51, created_account.accountable.minimum_payment
    assert_equal 15.99, created_account.accountable.apr
    assert_equal 2.years.from_now.to_date, created_account.accountable.expiration_date
    assert_equal 99, created_account.accountable.annual_fee

    assert_redirected_to created_account
    assert_equal "Credit card account created", flash[:notice]
    assert_enqueued_with(job: SyncJob)
  end

  test "updates with credit card details" do
    assert_no_difference [ "Account.count", "CreditCard.count" ] do
      patch credit_card_path(@account), params: {
        account: {
          name: "Updated Credit Card",
          balance: 2000,
          currency: "USD",
          institution_name: "Chase",
          institution_domain: "chase.com",
          notes: "Updated notes",
          accountable_type: "CreditCard",
          accountable_attributes: {
            id: @account.accountable_id,
            available_credit: 6000,
            minimum_payment: 50,
            apr: 14.99,
            expiration_date: 3.years.from_now.to_date,
            annual_fee: 0
          }
        }
      }
    end

    @account.reload

    assert_equal "Updated Credit Card", @account.name
    assert_equal 2000, @account.balance
    assert_equal "Chase", @account[:institution_name]
    assert_equal "chase.com", @account[:institution_domain]
    assert_equal "Updated notes", @account[:notes]
    assert_equal 6000, @account.accountable.available_credit
    assert_equal 50, @account.accountable.minimum_payment
    assert_equal 14.99, @account.accountable.apr
    assert_equal 3.years.from_now.to_date, @account.accountable.expiration_date
    assert_equal 0, @account.accountable.annual_fee

    assert_redirected_to @account
    assert_equal "Credit card account updated", flash[:notice]
    assert_enqueued_with(job: SyncJob)
  end

  test "updates the statement cycle" do
    patch credit_card_path(@account), params: {
      account: {
        accountable_attributes: {
          id: @account.accountable_id,
          statement_close_day: 25,
          due_day: 5
        }
      }
    }

    assert_redirected_to @account
    assert_equal 25, @account.reload.credit_card.statement_close_day
    assert_equal 5, @account.credit_card.due_day
  end

  test "clearing the statement cycle stores blanks as no cycle" do
    @account.credit_card.update!(statement_close_day: 25, due_day: 5)

    patch credit_card_path(@account), params: {
      account: {
        accountable_attributes: {
          id: @account.accountable_id,
          statement_close_day: "",
          due_day: ""
        }
      }
    }

    assert_redirected_to @account
    assert_nil @account.reload.credit_card.statement_close_day
    assert_nil @account.credit_card.due_day
  end

  test "the edit form offers the credit limit and saves it" do
    get edit_credit_card_path(@account)
    assert_select "input[name='account[accountable_attributes][credit_limit]']", count: 1

    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, credit_limit: 6000 } }
    }

    assert_redirected_to @account
    card = @account.reload.credit_card
    assert_equal 6000, card.credit_limit
    assert card.locked?(:credit_limit), "a limit set by hand is kept from provider syncs"
  end

  test "the edit form offers the due offset and saves it" do
    get edit_credit_card_path(@account)
    assert_select "input[name='account[accountable_attributes][due_days_after_close]']", count: 1

    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, due_days_after_close: 14 } }
    }

    assert_redirected_to @account
    assert_equal 14, @account.reload.credit_card.due_days_after_close
  end

  test "the edit form offers the minimum percentage and floor and saves them" do
    get edit_credit_card_path(@account)
    assert_select "input[name='account[accountable_attributes][minimum_payment_percent]']", count: 1
    assert_select "input[name='account[accountable_attributes][minimum_payment_floor]']", count: 1
    assert_select "p", text: I18n.t("credit_cards.form.minimum_payment_rule_description")

    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, minimum_payment_percent: 2, minimum_payment_floor: 20 } }
    }

    assert_redirected_to @account
    card = @account.reload.credit_card
    assert_equal 2, card.minimum_payment_percent
    assert_equal 20, card.minimum_payment_floor
  end

  test "the edit form offers the intro rate and saves it" do
    get edit_credit_card_path(@account)
    assert_select "input[name='account[accountable_attributes][intro_apr_expires_on]']", count: 1
    assert_select "input[name='account[accountable_attributes][after_intro_apr]']", count: 1

    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, apr: 0, intro_apr_expires_on: "2027-01-05", after_intro_apr: 22.9 } }
    }

    assert_redirected_to @account
    card = @account.reload.credit_card
    assert_equal 0, card.apr
    assert_equal Date.new(2027, 1, 5), card.intro_apr_expires_on
    assert_equal BigDecimal("22.9"), card.after_intro_apr
    assert card.locked?(:apr)
  end

  test "a card without an intro rate edits its APR" do
    get edit_credit_card_path(@account)

    assert_select "label[for='account_accountable_attributes_apr']", text: I18n.t("credit_cards.form.apr")
    assert_select "label[for='account_accountable_attributes_after_intro_apr']", text: I18n.t("credit_cards.form.after_intro_apr")
  end

  test "a refused first intro rate re-renders the form with the APR label" do
    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, apr: 0, intro_apr_expires_on: "2027-01-05", after_intro_apr: -1 } }
    }

    assert_response :unprocessable_entity
    assert_select "label[for='account_accountable_attributes_apr']", text: I18n.t("credit_cards.form.apr")
  end

  test "after the intro has ended, the edit form still edits the intro rate and the rate after it" do
    @account.credit_card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      sign_in @user
      get edit_credit_card_path(@account)

      assert_select "label[for='account_accountable_attributes_apr']", text: I18n.t("credit_cards.form.intro_apr")
      assert_select "input[name='account[accountable_attributes][apr]'][value='0.0']:not([disabled])", count: 1
      assert_select "label[for='account_accountable_attributes_after_intro_apr']", text: I18n.t("credit_cards.form.after_intro_apr")
      assert_select "input[name='account[accountable_attributes][after_intro_apr]'][value='22.9']:not([disabled])", count: 1
      assert_select "input[name='account[accountable_attributes][intro_apr_expires_on]'][value='2027-01-05']", count: 1
    end
  end

  test "an intro rate entered after the intro has ended is saved as given" do
    @account.credit_card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      sign_in @user
      patch credit_card_path(@account), params: {
        account: { accountable_attributes: { id: @account.accountable_id, apr: 1.9, intro_apr_expires_on: "2027-01-05", after_intro_apr: 22.9 } }
      }

      assert_redirected_to @account
      card = @account.reload.credit_card
      assert_equal BigDecimal("1.9"), card.apr
      assert_equal BigDecimal("22.9"), card.after_intro_apr
    end
  end

  test "clearing the intro's end date in the form makes the rate after the intro the APR" do
    @account.credit_card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      sign_in @user
      patch credit_card_path(@account), params: {
        account: { accountable_attributes: { id: @account.accountable_id, apr: 0, intro_apr_expires_on: "", after_intro_apr: 22.9 } }
      }

      assert_redirected_to @account
      card = @account.reload.credit_card
      assert_equal BigDecimal("22.9"), card.apr
      assert_nil card.after_intro_apr
      assert_nil card.intro_apr_expires_on
    end
  end

  test "a step-up rate beyond its column is refused, not a server error" do
    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, apr: 0, intro_apr_expires_on: "2027-01-05", after_intro_apr: 100_000_000 } }
    }

    assert_response :unprocessable_entity
    assert_nil @account.reload.credit_card.after_intro_apr
  end

  test "a minimum floor beyond its column is refused, not a server error" do
    patch credit_card_path(@account), params: {
      account: { accountable_attributes: { id: @account.accountable_id, minimum_payment_floor: 100_000_000 } }
    }

    assert_response :unprocessable_entity
    assert_nil @account.reload.credit_card.minimum_payment_floor
  end

  test "updates the interest basis from the edit form" do
    get edit_credit_card_path(@account)
    assert_select "select[name='account[accountable_attributes][day_count_convention]'] option[value='actual_360']"
    assert_select "select[name='account[accountable_attributes][day_count_convention]'][aria-describedby]"

    patch credit_card_path(@account), params: {
      account: {
        accountable_attributes: {
          id: @account.accountable_id,
          day_count_convention: "actual_360"
        }
      }
    }

    assert_redirected_to @account
    assert_equal "actual_360", @account.reload.credit_card.day_count_convention
  end

  test "an interest basis outside the list is rejected" do
    patch credit_card_path(@account), params: {
      account: {
        accountable_attributes: {
          id: @account.accountable_id,
          day_count_convention: "thirty_360"
        }
      }
    }

    assert_response :unprocessable_entity
    assert_equal "actual_365", @account.reload.credit_card.day_count_convention
  end

  test "a statement cycle day outside the month is rejected" do
    patch credit_card_path(@account), params: {
      account: {
        accountable_attributes: {
          id: @account.accountable_id,
          statement_close_day: 45,
          due_day: 5
        }
      }
    }

    assert_response :unprocessable_entity
    assert_nil @account.reload.credit_card.statement_close_day
  end

  test "a credit limit below zero or too large for the column is rejected" do
    @account.credit_card.update!(credit_limit: 6000)

    [ -50, 100_000_000 ].each do |credit_limit|
      patch credit_card_path(@account), params: {
        account: { accountable_attributes: { id: @account.accountable_id, credit_limit: credit_limit } }
      }

      assert_response :unprocessable_entity
      assert_equal 6000, @account.reload.credit_card.credit_limit
    end
  end
end
