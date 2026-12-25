require "test_helper"

class CreditCardTest < ActiveSupport::TestCase
  test "debt from available credit is the limit minus the reported amount" do
    assert_equal BigDecimal("16.17"),
      CreditCard.debt_from_available_credit(credit_limit: BigDecimal("5000"), available_credit: BigDecimal("4983.83"), clamp_overpayment: false)
  end

  test "an overpayment stays a credit balance unless clamped" do
    assert_equal BigDecimal("-20"),
      CreditCard.debt_from_available_credit(credit_limit: BigDecimal("5000"), available_credit: BigDecimal("5020"), clamp_overpayment: false)
    assert_equal 0,
      CreditCard.debt_from_available_credit(credit_limit: BigDecimal("5000"), available_credit: BigDecimal("5020"), clamp_overpayment: true)
  end

  test "the debt is unknown without a positive limit" do
    assert_nil CreditCard.debt_from_available_credit(credit_limit: nil, available_credit: BigDecimal("10"), clamp_overpayment: true)
    assert_nil CreditCard.debt_from_available_credit(credit_limit: BigDecimal("0"), available_credit: BigDecimal("10"), clamp_overpayment: true)
  end

  test "utilization is the share of the credit limit the balance uses, to one decimal" do
    account = accounts(:credit_card)
    account.update!(balance: 533.10)
    account.credit_card.update!(credit_limit: 6000)

    # 8.885%: rounding gives 8.9, truncation would give 8.8.
    assert_equal BigDecimal("8.9"), account.credit_card.utilization_percent
    assert_equal Money.new(6000, "USD"), account.credit_card.credit_limit_money
  end

  test "utilization is exact at the limit's boundaries" do
    account = accounts(:credit_card)
    account.credit_card.update!(credit_limit: 6000)

    account.update!(balance: 4800)
    assert_equal BigDecimal("80"), account.reload.credit_card.utilization_percent

    account.update!(balance: 6600)
    assert_equal BigDecimal("110"), account.reload.credit_card.utilization_percent
  end

  test "an overpaid card uses none of its limit" do
    account = accounts(:credit_card)
    account.update!(balance: -100)
    account.credit_card.update!(credit_limit: 6000)

    assert_equal BigDecimal("0"), account.credit_card.utilization_percent
  end

  test "without a positive credit limit there is no utilization" do
    card = accounts(:credit_card).credit_card
    assert card.available_credit.positive?, "the fixture's available credit must not stand in for the limit"

    card.update!(credit_limit: nil)
    assert_nil card.utilization_percent
    assert_nil card.credit_limit_money

    card.update!(credit_limit: 0)
    assert_nil card.utilization_percent

    card.credit_limit = -50
    assert_nil card.utilization_percent
  end

  test "a credit limit cannot be negative" do
    card = accounts(:credit_card).credit_card

    card.credit_limit = -0.01
    assert_not card.valid?
    assert card.errors[:credit_limit].present?

    card.credit_limit = 0
    assert card.valid?

    card.credit_limit = nil
    assert card.valid?
  end

  test "a credit limit must fit its column" do
    card = accounts(:credit_card).credit_card

    card.credit_limit = BigDecimal("99999999.99")
    assert card.valid?

    card.credit_limit = 100_000_000
    assert_not card.valid?
    assert card.errors[:credit_limit].present?
  end

  test "available credit, APR and annual fee must fit their columns" do
    card = accounts(:credit_card).credit_card

    %i[available_credit apr annual_fee].each do |attribute|
      card[attribute] = BigDecimal("99999999.99")
      assert card.valid?, "#{attribute} just below the ceiling"

      card[attribute] = 100_000_000
      assert_not card.valid?, "#{attribute} at the ceiling"
      assert card.errors[attribute].present?, attribute

      card[attribute] = BigDecimal("-99999999.99")
      assert card.valid?, "#{attribute} just above the floor"

      card[attribute] = -100_000_000
      assert_not card.valid?, "#{attribute} at the floor"
      assert card.errors[attribute].present?, attribute

      card[attribute] = nil
    end
  end

  test "statement cycle days are bounded to a real day of the month" do
    card = CreditCard.new

    card.statement_close_day = 0
    assert_not card.valid?
    assert card.errors[:statement_close_day].present?

    card.statement_close_day = 32
    assert_not card.valid?
    assert card.errors[:statement_close_day].present?

    card.statement_close_day = 31
    card.due_day = 31
    assert card.valid?
  end

  test "a card with no account has no statement cycle" do
    assert_not CreditCard.new(statement_close_day: 25, due_day: 5).statement_cycle_configured?
  end

  test "a close day alone is not a cycle without an account" do
    card = CreditCard.new(statement_close_day: 25)
    card.account = accounts(:credit_card)

    assert card.statement_cycle_configured?
  end

  test "a card with no close day has no cycle dates" do
    card = CreditCard.new(due_day: 5)
    card.account = accounts(:credit_card)

    assert_not card.statement_cycle_configured?
    assert_nil card.last_statement_close_date
    assert_nil card.previous_statement_close_date
    assert_nil card.next_statement_close_date
    assert_nil card.next_payment_due_date
    assert_nil card.days_until_due
    assert_nil card.last_statement_balance_money
    assert_nil card.accrued_since_last_close_money
  end

  test "a close day without a due day still closes but never falls due" do
    card = CreditCard.new(statement_close_day: 25)
    card.account = accounts(:credit_card)

    assert_equal Date.new(2026, 10, 25), card.next_statement_close_date(as_of: Date.new(2026, 10, 16))
    assert_nil card.next_payment_due_date(as_of: Date.new(2026, 10, 16))
    assert_nil card.days_until_due(as_of: Date.new(2026, 10, 16))
  end

  test "the last close is the close already past, and today counts as closed" do
    card = statement_card(close_day: 25, due_day: 5)

    assert_equal Date.new(2026, 9, 25), card.last_statement_close_date(as_of: Date.new(2026, 10, 16))
    assert_equal Date.new(2026, 10, 25), card.last_statement_close_date(as_of: Date.new(2026, 10, 25))
    assert_equal Date.new(2026, 9, 25), card.last_statement_close_date(as_of: Date.new(2026, 10, 24))
  end

  test "the previous close is one cycle back and the next one is one cycle on" do
    card = statement_card(close_day: 25, due_day: 5)

    assert_equal Date.new(2026, 8, 25), card.previous_statement_close_date(as_of: Date.new(2026, 10, 16))
    assert_equal Date.new(2026, 10, 25), card.next_statement_close_date(as_of: Date.new(2026, 10, 16))
    assert_equal Date.new(2026, 11, 25), card.next_statement_close_date(as_of: Date.new(2026, 10, 25))
  end

  test "a close day past the month end clamps to the last day of that month" do
    card = statement_card(close_day: 31, due_day: 20)

    assert_equal Date.new(2026, 10, 31), card.last_statement_close_date(as_of: Date.new(2026, 11, 3))
    assert_equal Date.new(2026, 11, 30), card.next_statement_close_date(as_of: Date.new(2026, 11, 3))
    assert_equal Date.new(2028, 2, 29), card.last_statement_close_date(as_of: Date.new(2028, 3, 1))
    assert_equal Date.new(2027, 2, 28), card.last_statement_close_date(as_of: Date.new(2027, 3, 1))
  end

  test "a due day after the close day falls in the following month" do
    card = statement_card(close_day: 25, due_day: 5)

    assert_equal Date.new(2026, 11, 5), card.next_payment_due_date(as_of: Date.new(2026, 10, 16))
    assert_equal 20, card.days_until_due(as_of: Date.new(2026, 10, 16))
  end

  # The close and the due day both landing in the same calendar month is the
  # case a "next close" anchor gets wrong: the statement that closed on the
  # 16th of this month is due on the 26th of this month.
  test "a card closing early in the month is due later in the same month" do
    card = statement_card(close_day: 10, due_day: 26)

    assert_equal Date.new(2026, 10, 10), card.last_statement_close_date(as_of: Date.new(2026, 10, 16))
    assert_equal Date.new(2026, 10, 26), card.next_payment_due_date(as_of: Date.new(2026, 10, 16))
    assert_equal 10, card.days_until_due(as_of: Date.new(2026, 10, 16))
  end

  test "a card is still due today on the due date itself" do
    card = statement_card(close_day: 10, due_day: 26)

    assert_equal Date.new(2026, 10, 26), card.next_payment_due_date(as_of: Date.new(2026, 10, 26))
    assert_equal 0, card.days_until_due(as_of: Date.new(2026, 10, 26))
  end

  test "a passed due date gives way to the following statement" do
    card = statement_card(close_day: 10, due_day: 26)

    assert_equal Date.new(2026, 11, 26), card.next_payment_due_date(as_of: Date.new(2026, 10, 27))
    assert_equal 30, card.days_until_due(as_of: Date.new(2026, 10, 27))
  end

  test "the amount the next payment is made on is the statement already closed" do
    card = statement_card(close_day: 10, due_day: 26)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    charge(account, Date.new(2026, 9, 20), 300)
    charge(account, Date.new(2026, 10, 12), 40)
    charge(account, Date.new(2026, 10, 14), 60)

    # The 300 statement is due on the 26th of this month, which is the payment
    # the cardholder is being asked about. The 40 and 60 land on the statement
    # that closes on the 10th of November and are still building.
    assert_equal 300, card.last_statement_balance_money(as_of: as_of).amount
    assert_equal 100, card.accrued_since_last_close_money(as_of: as_of).amount
  end

  test "a due day later in the same month is due this month" do
    card = statement_card(close_day: 5, due_day: 25)

    assert_equal Date.new(2026, 10, 25), card.next_payment_due_date(as_of: Date.new(2026, 10, 16))
    assert_equal 9, card.days_until_due(as_of: Date.new(2026, 10, 16))
  end

  test "a due day landing on the close day is left alone" do
    card = statement_card(close_day: 15, due_day: 15)

    # Same day is a real arrangement, so the payment is not pushed a month out
    # for being equal to the close; it simply falls due the day it closes.
    assert_equal Date.new(2026, 10, 15), card.payment_due_date_for(Date.new(2026, 10, 15))
    # Read the day after, that one has passed and the next statement is due.
    assert_equal Date.new(2026, 11, 15), card.next_payment_due_date(as_of: Date.new(2026, 10, 16))
  end

  test "a due day earlier than the close day wraps even when clamping collapses both onto one day" do
    card = statement_card(close_day: 31, due_day: 28)

    # February collapses the 31st and the 28th onto the same day. The cardholder
    # configured the due day BEFORE the close day, so the statement that closed
    # on 28 February is due on 28 March -- not due the day it closes, and not
    # skipped over for 28 April once March arrives.
    travel_to Date.new(2026, 3, 1) do
      assert_equal Date.new(2026, 2, 28), card.last_statement_close_date
      assert_equal Date.new(2026, 3, 28), card.payment_due_date_for(Date.new(2026, 2, 28))
      assert_equal Date.new(2026, 3, 28), card.next_payment_due_date
    end
  end

  test "an unpaid passed due date stays overdue rather than giving way" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)

    # The statement that closed on 10 October came to $300 and nothing has paid
    # it: the 26th passing does not make the debt go away.
    travel_to Date.new(2026, 10, 27) do
      assert_equal Date.new(2026, 10, 26), card.next_payment_due_date
      assert_equal(-1, card.days_until_due)
    end
  end

  test "a settled statement gives way to the following one once its due date passes" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)
    # Paid after the statement closed but before it fell due.
    charge(card.account, Date.new(2026, 10, 20), -300)

    travel_to Date.new(2026, 10, 27) do
      assert_equal Date.new(2026, 11, 26), card.next_payment_due_date
      assert_equal 30, card.days_until_due
    end
  end

  test "a partly paid statement keeps its due date until it is paid in full" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)
    charge(card.account, Date.new(2026, 10, 20), -100)

    travel_to Date.new(2026, 10, 27) do
      assert_equal Date.new(2026, 10, 26), card.next_payment_due_date
      assert_equal(-1, card.days_until_due)
    end
  end

  test "the last statement balance is everything owed through the close" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    # The statement that closed on 25 September bills the debt carried in plus
    # this cycle's activity: $1,999 from before the window, $100 charged in it,
    # less the $40 paid in it -- not merely the $60 the window sums to.
    charge_in_window = charge(account, Date.new(2026, 9, 10), 100)
    charge_before_window = charge(account, Date.new(2026, 8, 20), 999)
    charge_on_previous_close = charge(account, Date.new(2026, 8, 25), 1_000)
    payment_in_window = charge(account, Date.new(2026, 9, 20), -40)

    # Charges after the close belong to the statement still building, not this one.
    charge_after_close = charge(account, Date.new(2026, 9, 26), 500)

    assert_equal 2_059, card.last_statement_balance_money(as_of: as_of).amount
    assert_equal "USD", card.last_statement_balance_money(as_of: as_of).currency.iso_code

    assert charge_in_window.persisted?
    assert charge_before_window.persisted?
    assert charge_on_previous_close.persisted?
    assert payment_in_window.persisted?
    assert charge_after_close.persisted?
  end

  test "the balance since the last close counts only what has been charged since" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    charge(account, Date.new(2026, 9, 10), 100)
    charge(account, Date.new(2026, 9, 26), 500)
    charge(account, Date.new(2026, 10, 3), 20)

    assert_equal 520, card.accrued_since_last_close_money(as_of: as_of).amount
    assert_equal 100, card.last_statement_balance_money(as_of: as_of).amount
  end

  test "a charge on the close day lands on the statement that closes that day" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    charge(account, Date.new(2026, 9, 25), 70)

    assert_equal 70, card.last_statement_balance_money(as_of: as_of).amount
    assert_equal 0, card.accrued_since_last_close_money(as_of: as_of).amount
  end

  test "a card with no entries in the window has a zero statement, not an unknown one" do
    card = statement_card(close_day: 25, due_day: 5)

    assert_equal 0, card.last_statement_balance_money(as_of: Date.new(2026, 10, 16)).amount
    assert_equal 0, card.accrued_since_last_close_money(as_of: Date.new(2026, 10, 16)).amount
  end

  test "pending entries and split parents stay out of the statement, as they do of the balance" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    charge(account, Date.new(2026, 9, 10), 100)

    pending = charge(account, Date.new(2026, 9, 11), 500)
    Transaction.find(pending.entryable_id).update!(extra: { "plaid" => { "pending" => true } })

    # A split parent is replaced by its children, so the 300 stays in the
    # statement once and the parent row itself never counts.
    parent = charge(account, Date.new(2026, 9, 12), 300)
    [ 200, 100 ].each do |portion|
      account.entries.create!(
        name: "Split portion",
        date: Date.new(2026, 9, 12),
        amount: portion,
        currency: "USD",
        parent_entry: parent,
        entryable: Transaction.new
      )
    end

    materialize_balances(account)
    assert_equal 400, card.last_statement_balance_money(as_of: as_of).amount
  end

  test "a balance update after an unknown closed balance does not invent an adjustment from mixed currencies" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    account.entries.create!(
      name: "Foreign charge before close", date: Date.new(2026, 9, 11), amount: 100,
      currency: "EUR", entryable: Transaction.new
    )
    charge(account, Date.new(2026, 10, 1), 50)
    balance_update(account, Date.new(2026, 10, 10), 200)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))

    assert_nil summary.balance
    assert_equal 50, summary.charges.amount
    assert_equal 0, summary.adjustments.amount
    assert_equal 50, summary.accrued.amount
  end

  test "a card with entries in another currency reports no statement rather than a wrong one" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account

    charge(account, Date.new(2026, 9, 10), 100)
    foreign = account.entries.create!(
      name: "Foreign charge",
      date: Date.new(2026, 9, 11),
      amount: 500,
      currency: "EUR",
      entryable: Transaction.new
    )

    assert_nil card.last_statement_balance_money(as_of: Date.new(2026, 10, 16))
    assert_equal 0, card.accrued_since_last_close_money(as_of: Date.new(2026, 10, 16)).amount

    foreign.destroy!
    materialize_balances(account)
    assert_equal 100, card.last_statement_balance_money(as_of: Date.new(2026, 10, 16)).amount
  end

  test "an entry with no currency reports no statement rather than a partial one" do
    card = statement_card(close_day: 25, due_day: 5)
    account = card.account

    charge(account, Date.new(2026, 9, 10), 100)
    before_close = charge(account, Date.new(2026, 9, 11), 500)
    after_close = charge(account, Date.new(2026, 9, 26), 250)
    before_close.update_column(:currency, nil)
    after_close.update_column(:currency, nil)

    # An entry with no currency is one we cannot add up. where.not(currency:)
    # would not match it, so without the refusal it would drop out of the sum
    # and the Overview would quote a partial total as the whole statement.
    assert_nil card.last_statement_balance_money(as_of: Date.new(2026, 10, 16))
    assert_nil card.accrued_since_last_close_money(as_of: Date.new(2026, 10, 16))
  end

  test "the minimum payment shortfall reads against the last statement" do
    travel_to Date.new(2026, 10, 16) do
      card = statement_card(close_day: 25, due_day: 5, minimum_payment: 100)

      charge(card.account, Date.new(2026, 9, 10), 250)
      assert card.minimum_payment_shortfall?

      card.update!(minimum_payment: 500)
      assert_not card.minimum_payment_shortfall?
    end
  end

  test "a card with no minimum payment recorded is not in shortfall" do
    card = statement_card(close_day: 25, due_day: 5, minimum_payment: nil)

    charge(card.account, Date.new(2026, 9, 10), 250)

    assert_not card.minimum_payment_shortfall?
  end

  test "a balance update before the close replaces the running total instead of adding to it" do
    card = statement_card(close_day: 16, due_day: 6)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    balance_update(account, Date.new(2025, 1, 1), 200)
    charge(account, Date.new(2026, 9, 1), 600)
    balance_update(account, Date.new(2026, 10, 1), 800)

    # The 800 already includes the 600 charged, so counting both would show
    # 1,400 against a debt of 800.
    assert_equal 800, card.last_statement_balance_money(as_of: as_of).amount
    assert_equal 0, card.accrued_since_last_close_money(as_of: as_of).amount
  end

  test "a balance update inside the open cycle is its own adjustment, not a second copy of the charges" do
    card = statement_card(close_day: 16, due_day: 6)
    account = card.account
    as_of = Date.new(2026, 10, 30)

    charge(account, Date.new(2026, 10, 1), 800)
    charge(account, Date.new(2026, 10, 20), 100)
    balance_update(account, Date.new(2026, 10, 25), 1_000)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))

    assert_equal 800, summary.balance.amount
    assert_equal 800, summary.remaining.amount
    assert_equal 100, summary.charges.amount
    assert_equal 0, summary.credits.amount
    assert_equal 100, summary.adjustments.amount
    assert_equal 200, summary.accrued.amount
    assert_equal 1_000, summary.remaining.amount + summary.accrued.amount
  end

  test "a balance update and a payment inside the open cycle still add up to the debt" do
    card = statement_card(close_day: 16, due_day: 6)
    account = card.account
    as_of = Date.new(2026, 10, 30)

    charge(account, Date.new(2026, 10, 1), 800)
    charge(account, Date.new(2026, 10, 20), 300)
    balance_update(account, Date.new(2026, 10, 25), 1_000)
    charge(account, Date.new(2026, 10, 28), -200)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))

    # The update drops the open cycle by 100 against what was charged. The
    # payment settles the closed bill first, so none of it reduces the open cycle.
    assert_equal 800, summary.balance.amount
    assert_equal 600, summary.remaining.amount
    assert_equal 300, summary.charges.amount
    assert_equal(-200, summary.credits.amount)
    assert_equal(-100, summary.adjustments.amount)
    assert_equal 200, summary.accrued.amount
    assert_equal 800, summary.remaining.amount + summary.accrued.amount
  end

  test "an opening anchor and reconciliations before the close do not inflate the closed statement" do
    card = statement_card(close_day: 16, due_day: 6)
    account = card.account
    as_of = Date.new(2026, 10, 16)

    balance_update(account, Date.new(2024, 4, 16), 100)
    charge(account, Date.new(2026, 9, 1), 2_789.51)
    balance_update(account, Date.new(2026, 10, 12), 2_892.54)

    assert_equal BigDecimal("2892.54"), card.last_statement_balance_money(as_of: as_of).amount
    assert_equal 0, card.accrued_since_last_close_money(as_of: as_of).amount
  end

  test "the statement summary reports the remaining amount and partial status" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)
    charge(card.account, Date.new(2026, 10, 12), -100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal 300, summary.balance.amount
    assert_equal 200, summary.remaining.amount
    assert_equal 0, summary.charges.amount
    assert_equal(-100, summary.credits.amount)
    # The payment settles part of the closed bill, not the open cycle.
    assert_equal 0, summary.accrued.amount
    assert_equal Date.new(2026, 10, 26), summary.due_date
    assert_equal Date.new(2026, 10, 26), summary.last_due_date
    assert_equal :partial, summary.status
  end

  test "a statement is partly paid only while some but not all of it remains" do
    as_of = Date.new(2026, 10, 30)
    { nil => false, -300 => true, -800 => false }.each do |payment, partly_paid|
      card = statement_card(close_day: 16, due_day: 6)
      charge(card.account, Date.new(2026, 10, 1), 800)
      charge(card.account, Date.new(2026, 10, 25), payment) if payment

      assert_equal partly_paid, card.statement_summary(as_of: as_of, viewer: users(:family_admin)).partly_paid?, "payment #{payment.inspect}"
    end

    # A statement in a currency the card cannot add up has no balance at all.
    unknown = CreditCard::StatementSummary.new(**CreditCard::StatementSummary.members.index_with(nil))
    assert_not unknown.partly_paid?
  end

  test "post-close payments settle the closed bill first and only the surplus reduces new charges" do
    card = statement_card(close_day: 16, due_day: 6)
    charge(card.account, Date.new(2026, 10, 1), 800)
    charge(card.account, Date.new(2026, 10, 20), 300)
    charge(card.account, Date.new(2026, 10, 25), -1000)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 30), viewer: users(:family_admin))

    assert_equal 800, summary.balance.amount
    assert_equal 0, summary.remaining.amount
    assert_equal :paid, summary.status
    assert_equal 100, summary.accrued.amount
    assert_equal 100, card.accrued_since_last_close_money(as_of: Date.new(2026, 10, 30)).amount
  end

  test "the payments applied line is only the surplus that reduced the open cycle" do
    card = statement_card(close_day: 16, due_day: 6)
    charge(card.account, Date.new(2026, 10, 1), 800)
    charge(card.account, Date.new(2026, 10, 20), 300)
    charge(card.account, Date.new(2026, 10, 25), -1000)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 30), viewer: users(:family_admin))

    assert_equal 200, summary.payments_applied.amount
    assert_equal 100, summary.accrued.amount
  end

  test "the statement summary marks a settled statement as paid and moves to the next due date" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)
    charge(card.account, Date.new(2026, 10, 20), -300)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_equal 0, summary.remaining.amount
    assert_equal :paid, summary.status
    assert_equal Date.new(2026, 11, 26), summary.due_date
    assert_equal Date.new(2026, 10, 26), summary.last_due_date
  end

  test "the statement summary keeps an unpaid passed bill overdue" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_equal 300, summary.remaining.amount
    assert_equal :overdue, summary.status
    assert_equal Date.new(2026, 10, 26), summary.due_date
  end

  test "a closed statement that is a credit stays a credit rather than being shown as zero" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), -100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal(-100, summary.balance.amount)
    assert_equal(-100, summary.remaining.amount)
    assert_equal 0, summary.accrued.amount
    assert_equal :no_balance, summary.status
  end

  test "the statement summary reports no balance when the statement is zero" do
    card = statement_card(close_day: 10, due_day: 26)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal 0, summary.balance.amount
    assert_equal 0, summary.remaining.amount
    assert_equal :no_balance, summary.status
  end

  test "the statement summary surfaces an overdue open payment instead of the stale hint" do
    travel_to Date.new(2026, 10, 16) do
      card = accounts(:credit_card).credit_card
      card.update!(statement_close_day: 10, due_day: 26)
      series = scheduled_payment_series(card, source: accounts(:depository), stale: 45.days.ago.to_date)

      assert_operator series.next_expected_date, :<, Date.current

      summary = card.statement_summary(as_of: Date.current, viewer: users(:family_admin))
      open_due = series.recurring_occurrences.open_status.minimum(:due_on)

      assert_equal series.id, summary.scheduled_payment.payment.id
      assert_equal open_due, summary.scheduled_payment.due_date
      assert_operator summary.scheduled_payment.due_date, :>, series.next_expected_date
      assert_operator summary.scheduled_payment.due_date, :<, Date.current
    end
  end

  test "the statement summary hides a scheduled payment the viewer cannot reach" do
    card = accounts(:credit_card).credit_card
    card.update!(statement_close_day: 10, due_day: 26)
    scheduled_payment_series(card, source: accounts(:investment), stale: 45.days.ago.to_date)

    member_summary = card.statement_summary(as_of: Date.current, viewer: users(:family_member))
    admin_summary = card.statement_summary(as_of: Date.current, viewer: users(:family_admin))

    assert_nil member_summary.scheduled_payment
    assert admin_summary.scheduled_payment.present?
  end

  test "the statement summary shows the interest the open cycle has accrued so far" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    # 1,200 unpaid over 11-16 Oct: 1,200 x 6 x 0.12 / 365 = 2.367
    assert_equal BigDecimal("2.37"), summary.estimated_interest.amount
    assert_equal BigDecimal(12) / 365, summary.daily_rate
  end

  test "the statement summary rounds interest to the account currency precision" do
    card = statement_card(close_day: 10, due_day: 26, currency: "KWD")
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 0.40)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    # 0.40 x 6 x 0.12 / 365 = 0.00079, which rounds to 0.001 at three places
    assert_equal BigDecimal("0.001"), summary.estimated_interest.amount
    assert_equal "KWD", summary.estimated_interest.currency.iso_code
  end

  test "the statement summary reports no interest on a zero remaining balance" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal 0, summary.estimated_interest.amount
  end

  test "the daily rate divides the APR by the card's interest basis days" do
    card = statement_card(close_day: 10, due_day: 26)

    # A fractional APR, so rounding it to a whole percent (19 / 365 = 0.05205%) fails.
    assert_equal "actual_365", card.day_count_convention
    assert_equal "0.05203%", ActiveSupport::NumberHelper.number_to_percentage(card.daily_rate, precision: 5)

    card.update!(day_count_convention: "actual_360")
    assert_equal "0.05275%", ActiveSupport::NumberHelper.number_to_percentage(card.daily_rate, precision: 5)
  end

  test "cycle interest charges the daily rate the Overview shows" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 8, 20), 1000)
    card.stubs(:effective_apr).returns(BigDecimal("36.5"))
    assert_equal BigDecimal("0.1"), card.daily_rate

    # 1,000 over 11 Sep-10 Oct: 1,000 x 30 x 0.1% = 30.00; the 18% APR / 365 would give 14.79
    interest = card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first

    assert_equal BigDecimal("30"), interest.amount
  end

  test "cycle interest rounds once when the daily rate repeats" do
    card = interest_card(close_day: 10, due_day: 26)
    card.update!(apr: BigDecimal("19.02"), day_count_convention: "actual_360")
    charge(card.account, Date.new(2026, 8, 20), 100)

    # 100 x 30 days x 19.02% / 360 = 1.585 exactly, so 1.59. Truncating the
    # daily rate (0.05283...%) first leaves 1.58499..., which rounds to 1.58.
    interest = card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first

    assert_equal BigDecimal("1.59"), interest.amount
  end

  test "the statement summary has no interest estimate without an APR" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: nil)
    charge(card.account, Date.new(2026, 9, 20), 1200)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_nil summary.estimated_interest
    assert_nil summary.daily_rate
  end

  test "cycle interest charges each day's balance, a payment from the day after it posts" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 8, 20), 1000)
    charge(card.account, Date.new(2026, 9, 20), -500)

    # 1,000 over 11-20 Sep (the payment day included), 500 over 21 Sep-10 Oct:
    # (1,000 x 10 + 500 x 20) x 0.18 / 365 = 9.863
    interest = card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first

    assert_equal BigDecimal("9.86"), interest.amount
    assert_equal "USD", interest.currency.iso_code
  end

  test "cycle interest follows the number of days in each cycle" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2025, 12, 15), 1000)

    assert_equal BigDecimal("13.81"), card.cycle_interest(last_close: Date.new(2026, 1, 31), as_of: Date.new(2026, 2, 28)).first.amount
    assert_equal BigDecimal("14.79"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
    assert_equal BigDecimal("15.29"), card.cycle_interest(last_close: Date.new(2026, 9, 30), as_of: Date.new(2026, 10, 31)).first.amount
  end

  test "cycle interest stops at the cycle's close" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2025, 12, 15), 1000)

    assert_equal BigDecimal("14.79"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 10, 20)).first.amount
  end

  test "a purchase accrues from the day it posts" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 500)
    charge(card.account, Date.new(2026, 9, 15), 1000)

    # 500 x 30 + 1,000 x 16 (15-30 Sep) = 31,000 balance-days; 15 days would give 14.79
    assert_equal BigDecimal("15.29"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "a day in credit charges nothing instead of offsetting other days" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 28), -1500)

    # 1,000 x 28 days, then two days 500 in credit that count as zero:
    # 28,000 x 0.18 / 365 = 13.81; netting the credit would give 13.32.
    # The balance records end with the last entry, so these two days carry it.
    assert_equal BigDecimal("13.81"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount

    # A later charge gives those days records of their own, still in credit
    charge(card.account, Date.new(2026, 9, 30), 100)
    assert_equal BigDecimal("13.81"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "new purchases accrue nothing when the last statement was paid in full on its due date" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 5), 200)
    charge(card.account, Date.new(2026, 9, 25), -1000)

    assert_equal 0, card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "a statement paid in full a day late leaves the whole cycle accruing" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 5), 200)
    charge(card.account, Date.new(2026, 9, 26), -1000)

    # 1,000 x 4 + 1,200 x 22 (5-26 Sep) + 200 x 4 = 31,200 balance-days
    assert_equal BigDecimal("15.39"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "a due day on the close day leaves the cycle accruing, as the statement falls due the day it closes" do
    card = interest_card(close_day: 28, due_day: 28)
    charge(card.account, Date.new(2026, 9, 15), 500)
    charge(card.account, Date.new(2026, 10, 1), -500)

    # Due 28 September, so the 1 October payment is late: 500 x 3 (29 Sep-1 Oct) x 0.18 / 365
    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))
    assert_equal Date.new(2026, 9, 28), summary.last_due_date
    assert_equal BigDecimal("0.74"), summary.estimated_interest.amount
    assert_not summary.residual_interest
  end

  test "a cycle after a carried statement still accrues when the next statement is paid in full" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -400)
    charge(card.account, Date.new(2026, 10, 20), -600)

    # August's $1,000 was not paid by 25 September, so the October cycle has no
    # grace even though September's $600 was paid in full on 20 October:
    # 600 x 20 (1-20 Oct) x 0.18 / 365 = 5.92
    assert_equal BigDecimal("5.92"), card.cycle_interest(last_close: Date.new(2026, 9, 30), as_of: Date.new(2026, 10, 31)).first.amount
  end

  test "a cycle accrues nothing when the last two statements were paid in full" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -1000)
    charge(card.account, Date.new(2026, 9, 22), 600)
    charge(card.account, Date.new(2026, 10, 20), -600)

    assert_equal 0, card.cycle_interest(last_close: Date.new(2026, 9, 30), as_of: Date.new(2026, 10, 31)).first.amount
  end

  test "a cycle accrues nothing when the earlier statement cannot be read" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 7, 15), 1000)
    charge(card.account, Date.new(2026, 8, 20), -1000)
    charge(card.account, Date.new(2026, 8, 22), 600)
    charge(card.account, Date.new(2026, 9, 20), -600)
    card.account.balances.where(date: ..Date.new(2026, 7, 31)).delete_all

    # No balance record covers July's close, so that statement is unreadable;
    # August was paid in full by its due date, so the cycle keeps its grace.
    assert_equal 0, card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "the statement summary flags interest that accrues only for an earlier carried statement" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -400)
    charge(card.account, Date.new(2026, 10, 20), -600)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 30), viewer: users(:family_admin))
    assert_equal BigDecimal("5.92"), summary.estimated_interest.amount
    assert summary.residual_interest

    # Read before September's statement is paid, August's carried balance
    # still charges the cycle however September is paid
    summary = card.statement_summary(as_of: Date.new(2026, 10, 10), viewer: users(:family_admin))
    assert summary.estimated_interest.positive?
    assert summary.residual_interest
  end

  test "the statement summary does not flag a cycle in grace" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -1000)
    charge(card.account, Date.new(2026, 9, 22), 600)
    charge(card.account, Date.new(2026, 10, 20), -600)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 30), viewer: users(:family_admin))
    assert_equal 0, summary.estimated_interest.amount
    assert_not summary.residual_interest

    # Before September is paid the cycle accrues, but paying it in full removes that
    summary = card.statement_summary(as_of: Date.new(2026, 10, 10), viewer: users(:family_admin))
    assert summary.estimated_interest.positive?
    assert_not summary.residual_interest
  end

  test "an unpaid statement's deadline stays the next one after a later close when the due offset is longer than the cycle" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)

    # The 10 Sep statement is due 25 Oct; the 10 Oct statement is due 24 Nov
    as_of = Date.new(2026, 10, 12)
    assert_equal Date.new(2026, 10, 25), card.next_payment_due_date(as_of: as_of)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), summary.due_date
    assert_equal Date.new(2026, 11, 24), summary.last_due_date
    assert_not summary.residual_interest, "September's bill is still within its grace period"
    assert_equal Money.new(100, "USD"), summary.earlier_bill_remaining
  end

  test "the earlier bill's own amount is what is due by its deadline, not the last statement's" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 9, 20), 50)
    charge(card.account, Date.new(2026, 10, 5), -30)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 12), viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), summary.due_date
    assert_equal Money.new(120, "USD"), summary.remaining
    assert_equal Money.new(70, "USD"), summary.earlier_bill_remaining
  end

  test "a paid earlier statement gives way to the last statement's deadline when the due offset is longer than the cycle" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 10, 5), -100)
    charge(card.account, Date.new(2026, 10, 6), 40)

    as_of = Date.new(2026, 10, 12)
    assert_equal Date.new(2026, 11, 24), card.next_payment_due_date(as_of: as_of)
    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 11, 24), summary.due_date
    assert_nil summary.earlier_bill_remaining
  end

  test "an earlier statement unpaid past its deadline stays the next deadline and charges residual interest" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)

    as_of = Date.new(2026, 10, 26)
    assert_equal Date.new(2026, 10, 25), card.next_payment_due_date(as_of: as_of)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), summary.due_date
    assert summary.residual_interest
  end

  test "an earlier statement unpaid past its deadline makes the bill overdue before the last statement's deadline" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)

    # Due 25 Oct: still payable that day, overdue from the next
    on_due_date = card.statement_summary(as_of: Date.new(2026, 10, 25), viewer: users(:family_admin))
    assert_equal :unpaid, on_due_date.status

    day_after = card.statement_summary(as_of: Date.new(2026, 10, 26), viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), day_after.due_date
    assert_equal Date.new(2026, 11, 24), day_after.last_due_date
    assert_equal :overdue, day_after.status
  end

  test "an earlier statement unpaid past its deadline stays overdue after the following close" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)

    # The 10 Sep bill is due 25 Oct. The 10 Nov close opens a cycle whose
    # previous bill (10 Oct, due 24 Nov) is not yet due, but September's is
    # still unpaid on either side of it. By the 10 Dec close October's bill,
    # which holds September's 100, is overdue too and is the one held.
    {
      Date.new(2026, 11, 9) => Date.new(2026, 10, 25),
      Date.new(2026, 11, 10) => Date.new(2026, 10, 25),
      Date.new(2026, 12, 10) => Date.new(2026, 11, 24)
    }.each do |as_of, deadline|
      assert_equal deadline, card.next_payment_due_date(as_of: as_of), "deadline on #{as_of}"

      summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
      assert_equal deadline, summary.due_date, "due date on #{as_of}"
      assert_equal :overdue, summary.status, "status on #{as_of}"
      assert_equal Money.new(100, "USD"), summary.earlier_bill_remaining, "earlier bill on #{as_of}"
    end
  end

  # A charge in another currency up to the 10 Sep close is one the balance
  # records leave out (Balance::SyncCache drops an entry it cannot convert),
  # so with no printed balance what September's bill came to is unknown.
  # Up to its 25 Oct due date that deadline stands, with the amount unknown,
  # rather than the records' partial 100 being quoted as owed.
  test "an earlier bill whose balance cannot be added up keeps its deadline with the amount unknown" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2026, 9, 10))

    as_of = Date.new(2026, 10, 25)
    assert_equal Date.new(2026, 10, 25), card.next_payment_due_date(as_of: as_of)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), summary.due_date
    assert summary.earlier_bill
    assert_nil summary.earlier_bill_remaining, "the records' 100 leaves out the foreign charge"
    assert summary.earlier_bill_unknown?
    assert_nil summary.status, "what is owed on the bill that sets the deadline is unknown"
  end

  # The other side of the due date: as with an unknown last statement (see
  # statement_due_date), nothing says a bill is left unpaid, so the passed
  # deadline gives way to October's rather than staying overdue.
  test "an earlier bill whose balance cannot be added up gives way once its deadline has passed" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2026, 9, 10))

    as_of = Date.new(2026, 10, 26)
    assert_equal Date.new(2026, 11, 24), card.next_payment_due_date(as_of: as_of)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 11, 24), summary.due_date
    assert_not summary.earlier_bill
    assert_not summary.earlier_bill_unknown?
    assert_not summary.residual_interest, "a statement that cannot be read is not counted as carried"
  end

  # A linked card's records start with its first entry, so before that no
  # balance record says what was owed. Unlike an unconvertible entry, that
  # is no sign a bill was run up, so September sets no deadline at all.
  test "an earlier close with no balance record yet sets no deadline" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    card.account.update!(plaid_account: plaid_accounts(:one))
    charge(card.account, Date.new(2026, 9, 20), 100)

    as_of = Date.new(2026, 10, 12)
    assert_equal Date.new(2026, 11, 24), card.next_payment_due_date(as_of: as_of)
    assert_not card.statement_summary(as_of: as_of, viewer: users(:family_admin)).earlier_bill
  end

  # The other side of the close: a foreign charge after the 10 Sep close
  # leaves September's bill readable from the records.
  test "an earlier bill read from the records before a foreign charge keeps its known amount" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2026, 9, 11))

    summary = card.statement_summary(as_of: Date.new(2026, 10, 26), viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 25), summary.due_date
    assert_equal Money.new(100, "USD"), summary.earlier_bill_remaining
    assert_equal :overdue, summary.status
  end

  # A foreign charge long before leaves every later close's balance unknown.
  # Each unknown bill holds its own deadline until that passes, so the
  # deadline moves on with each cycle rather than staying one cycle overdue.
  test "a foreign charge long ago lets each unknown earlier bill give way once its deadline passes" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2025, 3, 15))

    {
      Date.new(2026, 10, 12) => [ Date.new(2026, 10, 25), true ],
      Date.new(2026, 10, 26) => [ Date.new(2026, 11, 24), false ],
      Date.new(2026, 11, 10) => [ Date.new(2026, 11, 24), true ],
      Date.new(2026, 11, 25) => [ Date.new(2026, 12, 25), false ],
      Date.new(2026, 12, 10) => [ Date.new(2026, 12, 25), true ]
    }.each do |as_of, (deadline, unknown_earlier)|
      assert_equal deadline, card.next_payment_due_date(as_of: as_of), "deadline on #{as_of}"
      assert_equal unknown_earlier, card.statement_summary(as_of: as_of, viewer: users(:family_admin)).earlier_bill_unknown?, "earlier bill on #{as_of}"
    end
  end

  # With the foreign charge after the 10 Sep close, the records read
  # September as paid, so after the 10 Nov close it gives way. October's
  # bill holds the foreign charge, so its deadline is held, amount unknown.
  test "a statement before the open ones read as paid from the records gives way" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2026, 9, 11))
    charge(card.account, Date.new(2026, 9, 20), -100)

    as_of = Date.new(2026, 11, 10)
    assert_equal Date.new(2026, 11, 24), card.next_payment_due_date(as_of: as_of)
    assert card.statement_summary(as_of: as_of, viewer: users(:family_admin)).earlier_bill_unknown?
  end

  # A due date up to the last statement's own is a closed bill's: that one,
  # or an earlier one still unpaid. A later one is the next statement's.
  test "the summary's due date is a closed bill's up to the last statement's due date" do
    last_due = Date.new(2026, 11, 24)

    assert summary_with_due_dates(last_due, last_due).due_for_closed_bill?
    assert summary_with_due_dates(Date.new(2026, 10, 25), last_due).due_for_closed_bill?, "an earlier bill's"
    assert_not summary_with_due_dates(last_due + 1, last_due).due_for_closed_bill?, "a day past it"
    assert_not summary_with_due_dates(nil, last_due).due_for_closed_bill?
    assert_not summary_with_due_dates(last_due, nil).due_for_closed_bill?
  end

  # September paid in full, late, beside a credit that cannot be read: once
  # the 10 Nov close passes it is settled, so it no longer carries interest.
  test "an earlier statement paid late beside a payment that cannot be read stops holding the bill after a later close" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 11, 5), -100)
    card.account.entries.create!(
      name: "Foreign credit", date: Date.new(2026, 11, 6), amount: -1, currency: "EUR", entryable: Transaction.new
    )

    summary = card.statement_summary(as_of: Date.new(2026, 11, 10), viewer: users(:family_admin))
    assert_nil summary.earlier_bill_remaining
    assert_not summary.residual_interest
  end

  # A balance kept current with balance updates and no payments reads as
  # unpaid at every close. Only the statement before the open ones is held,
  # so the deadline is weeks old, not the first statement's.
  test "a rolling balance with no payments is held against the last passed deadline, not the first" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    balance_update(card.account, Date.new(2025, 1, 5), 1000)
    balance_update(card.account, Date.new(2026, 6, 5), 1000)

    assert_equal Date.new(2026, 11, 24), card.next_payment_due_date(as_of: Date.new(2026, 12, 10))
  end

  test "an earlier statement paid after its deadline stops holding the bill once a later close passes" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 11, 5), -100)

    as_of = Date.new(2026, 11, 10)
    assert_equal Date.new(2026, 12, 25), card.next_payment_due_date(as_of: as_of)
    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_nil summary.earlier_bill_remaining
    assert_not_equal :overdue, summary.status
    # October's bill, which holds September's, was paid in full before its
    # 24 Nov deadline, so the cycle after the 10 Nov close keeps its grace.
    assert_not summary.residual_interest
  end

  test "an earlier statement paid late leaves the bill to the last statement's deadline, not overdue" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 45)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 10, 1), 40)
    charge(card.account, Date.new(2026, 10, 27), -100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 28), viewer: users(:family_admin))
    assert_equal Date.new(2026, 11, 24), summary.due_date
    assert_nil summary.earlier_bill_remaining
    assert_equal :partial, summary.status
  end

  # Sep 10 + 30 days is 10 Oct, the next close: the September bill is still
  # payable on that day and overdue from the next.
  test "a bill due on the next close stays the deadline on that day" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 30)
    charge(card.account, Date.new(2026, 9, 1), 100)

    on_close = Date.new(2026, 10, 10)
    assert_equal Date.new(2026, 10, 10), card.next_payment_due_date(as_of: on_close)
    summary = card.statement_summary(as_of: on_close, viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 10), summary.due_date
    assert_equal Money.new(100, "USD"), summary.earlier_bill_remaining
    assert_equal :unpaid, summary.status

    day_after = card.statement_summary(as_of: Date.new(2026, 10, 11), viewer: users(:family_admin))
    assert_equal Date.new(2026, 10, 10), day_after.due_date
    assert_equal :overdue, day_after.status
  end

  test "a bill due the day before the next close rolls into the next statement, and one due the day after does not" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 29)
    charge(card.account, Date.new(2026, 9, 1), 100)
    assert_equal Date.new(2026, 11, 8), card.next_payment_due_date(as_of: Date.new(2026, 10, 10))

    card.update!(due_days_after_close: 31)
    assert_equal Date.new(2026, 10, 11), card.next_payment_due_date(as_of: Date.new(2026, 10, 10))
  end

  test "a bill due on the next close and paid that day gives way to the next deadline" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 30)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 10, 10), -100)

    as_of = Date.new(2026, 10, 10)
    assert_equal Date.new(2026, 11, 9), card.next_payment_due_date(as_of: as_of)
    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_nil summary.earlier_bill_remaining
    assert_equal :no_balance, summary.status
  end

  # A 60-day offset leaves two statements open: 10 Feb is due 11 Apr and
  # 10 Mar is due 9 May, both after the 10 Apr close.
  test "with a 60-day offset the oldest unpaid statement sets the deadline" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 60)
    charge(card.account, Date.new(2026, 2, 1), 100)

    as_of = Date.new(2026, 4, 10)
    assert_equal Date.new(2026, 4, 11), card.next_payment_due_date(as_of: as_of)
    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Date.new(2026, 4, 11), summary.due_date
    assert_equal Date.new(2026, 6, 9), summary.last_due_date
    assert_equal Money.new(100, "USD"), summary.earlier_bill_remaining
  end

  test "with a 60-day offset the oldest statement unpaid past its deadline is overdue and carries residual interest" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 60)
    charge(card.account, Date.new(2026, 2, 1), 100)

    on_due_date = card.statement_summary(as_of: Date.new(2026, 4, 11), viewer: users(:family_admin))
    assert_equal :unpaid, on_due_date.status
    assert_not on_due_date.residual_interest, "February's bill is still payable on 11 Apr"

    day_after = card.statement_summary(as_of: Date.new(2026, 4, 12), viewer: users(:family_admin))
    assert_equal Date.new(2026, 4, 11), day_after.due_date
    assert_equal :overdue, day_after.status
    assert day_after.residual_interest
  end

  test "with a 60-day offset a paid oldest statement gives way to the next one's deadline and amount" do
    card = interest_card(close_day: 10, due_day: nil)
    card.update!(due_days_after_close: 60)
    charge(card.account, Date.new(2026, 2, 1), 100)
    charge(card.account, Date.new(2026, 2, 20), 50)
    charge(card.account, Date.new(2026, 3, 15), -100)

    summary = card.statement_summary(as_of: Date.new(2026, 4, 12), viewer: users(:family_admin))
    assert_equal Date.new(2026, 5, 9), summary.due_date
    assert_equal Money.new(50, "USD"), summary.earlier_bill_remaining
    assert_not summary.residual_interest
  end

  test "new purchases accrue nothing after a statement with no balance" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 9, 15), 1000)

    assert_equal 0, card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "without a due day, a payment after the cycle closed does not restore its grace" do
    card = interest_card(close_day: 31, due_day: 25)
    card.update!(due_day: nil)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 10, 15), -1000)

    # Unpaid through the September cycle: 1,000 x 30 x 0.18 / 365
    assert_equal BigDecimal("14.79"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 10, 20)).first.amount
  end

  test "without a due day, paying the next statement keeps the residual interest from a carried one" do
    card = interest_card(close_day: 31, due_day: nil)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -400)

    # August's $1,000 was carried into September, so October accrues on
    # September's $600: 600 x 19 (1-19 Oct) x 0.18 / 365 = 5.62
    summary = card.statement_summary(as_of: Date.new(2026, 10, 19), viewer: users(:family_admin))
    assert_equal BigDecimal("5.62"), summary.estimated_interest.amount
    assert summary.residual_interest

    # Paying September's $600 on 20 October settles September, not August:
    # 600 x 20 (1-20 Oct, the payment day included) x 0.18 / 365 = 5.92
    charge(card.account, Date.new(2026, 10, 20), -600)
    summary = card.statement_summary(as_of: Date.new(2026, 10, 20), viewer: users(:family_admin))
    assert_equal BigDecimal("5.92"), summary.estimated_interest.amount
    assert summary.residual_interest
  end

  test "without a due day, an earlier statement paid within its own cycle leaves the next cycle in grace" do
    card = interest_card(close_day: 31, due_day: nil)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -1000)
    charge(card.account, Date.new(2026, 9, 22), 600)
    charge(card.account, Date.new(2026, 10, 20), -600)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 20), viewer: users(:family_admin))
    assert_equal 0, summary.estimated_interest.amount
    assert_not summary.residual_interest
  end

  # A linked card's balances are calculated back from the provider's, so with
  # no entry on or before the close, what was owed there comes from the
  # balance record, not from an empty scope read as nothing owed.
  test "a linked card's closed bill with no earlier entry is read from its balance record" do
    card = interest_card(close_day: 10, due_day: 26)
    card.account.update!(plaid_account: plaid_accounts(:one))
    charge(card.account, Date.new(2026, 10, 14), 100)
    card.account.balances.create!(date: Date.new(2026, 10, 10), balance: 1000, start_cash_balance: 1000, cash_balance: 1000, currency: "USD")

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal Money.new(1000, "USD"), summary.balance
    assert_equal :unpaid, summary.status
    assert summary.estimated_interest.positive?
  end

  # Without that record the closed bill is unknown, so neither the status
  # nor the interest claims it was paid.
  test "a linked card's closed bill with no earlier entry or record is unknown" do
    card = interest_card(close_day: 10, due_day: 26)
    card.account.update!(plaid_account: plaid_accounts(:one))
    charge(card.account, Date.new(2026, 10, 14), 100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_nil summary.balance
    assert_nil summary.status
    assert_nil summary.estimated_interest
  end

  # With the bill unknown, a passed due date is not shown as overdue: nothing
  # says a bill was owed or that it went unpaid.
  test "an unknown closed bill does not keep its passed due date" do
    card = interest_card(close_day: 10, due_day: 26)
    card.account.update!(plaid_account: plaid_accounts(:one))
    charge(card.account, Date.new(2026, 10, 14), 100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_nil summary.remaining
    assert_nil summary.status
    assert_nil summary.due_date
    assert_equal Date.new(2026, 10, 26), summary.last_due_date
  end

  # The other side: before it passes, the due date is the cycle's own and
  # stays, whatever is known about the bill.
  test "an unknown closed bill keeps its due date until it passes" do
    card = interest_card(close_day: 10, due_day: 26)
    card.account.update!(plaid_account: plaid_accounts(:one))
    charge(card.account, Date.new(2026, 10, 14), 100)

    assert_equal Date.new(2026, 10, 26), card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin)).due_date
    assert_equal Date.new(2026, 10, 26), card.statement_summary(as_of: Date.new(2026, 10, 26), viewer: users(:family_admin)).due_date
  end

  # A bill read from the records whose payments cannot be added up is still a
  # bill, so its passed due date stays.
  test "a known closed bill with payments that cannot be read keeps its passed due date" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 10, 1), 100)
    card.account.entries.create!(
      name: "Foreign credit", date: Date.new(2026, 10, 15), amount: -1, currency: "EUR", entryable: Transaction.new
    )

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_equal Money.new(100, "USD"), summary.balance
    assert_nil summary.remaining
    assert_equal Date.new(2026, 10, 26), summary.due_date
  end

  # The other side: a manual card's balances start from zero, so no entry by
  # the close means nothing was owed.
  test "a manual card with no entry by the close owed nothing at it" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 10, 14), 100)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal Money.new(0, "USD"), summary.balance
    assert_equal :no_balance, summary.status
    assert_equal Money.new(0, "USD"), summary.estimated_interest
  end

  test "cycle interest is unknown while a backdated entry waits for its sync" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    as_of = Date.new(2026, 10, 16)

    # 1,000 over 11-16 Oct and 100 over 15-16 Oct: 6,200 x 0.18 / 365 = 3.06
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: as_of).first.amount

    # Saved as the transaction form saves it: the entry, then a sync from its date.
    # The latest balance record is still 15 October, so the records look current.
    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    assert_nil card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: as_of)

    # 1,000 x 1 + 1,500 x 3 + 1,600 x 2 = 8,700 x 0.18 / 365 = 4.29
    card.account.syncs.incomplete.sole.perform
    assert_equal BigDecimal("4.29"), card.reload.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: as_of).first.amount
  end

  # The Overview says why interest is unknown while a covering sync is still
  # to finish, and says nothing once it has.
  test "the statement summary marks interest awaiting a sync only while one is" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    as_of = Date.new(2026, 10, 16)

    assert_not card.statement_summary(as_of: as_of, viewer: users(:family_admin)).interest_awaiting_sync

    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    waiting = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_nil waiting.estimated_interest
    assert waiting.interest_awaiting_sync

    card.account.syncs.incomplete.sole.perform
    done = card.reload.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal BigDecimal("4.29"), done.estimated_interest.amount
    assert_not done.interest_awaiting_sync
  end

  # The other side: interest unknown for another reason, with no sync to wait
  # for, gets no such note.
  test "the statement summary does not mark interest unknown for another reason as awaiting a sync" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    card.account.entries.create!(
      name: "Foreign charge", date: Date.new(2026, 10, 14), amount: 50, currency: "EUR", entryable: Transaction.new
    )
    assert_empty card.account.syncs.incomplete

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))
    assert_nil summary.estimated_interest
    assert_not summary.interest_awaiting_sync
  end

  # A new entry dated after the newest balance record, with its sync queued:
  # that sync will make interest known, so the note shows.
  test "the statement summary marks interest awaiting a sync for an entry after the newest record" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    entry = card.account.entries.create!(
      name: "New charge", date: Date.new(2026, 10, 16), amount: 50, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))
    assert_nil summary.estimated_interest
    assert summary.interest_awaiting_sync
  end

  # On the close day the cycle accrues to the next close, so interest can be
  # unknown that day too; the note says why.
  test "the statement summary marks interest awaiting a sync on the close day" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 5), 100)
    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 1), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later

    summary = card.statement_summary(as_of: Date.new(2026, 10, 10), viewer: users(:family_admin))
    assert_nil summary.estimated_interest
    assert summary.interest_awaiting_sync
  end

  # A sync would not make interest known while an entry in another currency
  # keeps it unknown, so the note does not promise that it will.
  test "the statement summary does not mark interest awaiting a sync when another currency keeps it unknown" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    card.account.entries.create!(
      name: "Foreign charge", date: Date.new(2026, 10, 14), amount: 50, currency: "EUR", entryable: Transaction.new
    )
    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    assert card.account.syncs.incomplete.exists?

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))
    assert_nil summary.estimated_interest
    assert_not summary.interest_awaiting_sync
  end

  test "cycle interest stays known while a sync covers only days after the cycle's last day" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)

    card.account.sync_later(window_start_date: Date.new(2026, 10, 17))

    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: Date.new(2026, 10, 16)).first.amount
  end

  test "cycle interest is unknown while a sync starts on the cycle's last day or rebuilds every day" do
    [ Date.new(2026, 10, 16), nil ].each do |window_start|
      card = interest_card(close_day: 10, due_day: 26)
      charge(card.account, Date.new(2026, 9, 20), 1000)
      charge(card.account, Date.new(2026, 10, 15), 100)

      card.account.sync_later(window_start_date: window_start)

      assert_nil card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: Date.new(2026, 10, 16)), "window from #{window_start.inspect}"
    end
  end

  # A sync that never rebuilt the records leaves them as they were, so the
  # figure stays unknown until a sync that covers its days completes, however
  # long that takes and however it ended.
  test "cycle interest stays unknown when a pending sync was cancelled or its job was lost" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    sync = card.account.sync_later(window_start_date: Date.new(2026, 10, 12))
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    sync.update_columns(cancel_requested_at: Time.current, status: "stale")
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    sync.update_columns(cancel_requested_at: nil, status: "pending", created_at: (Sync::STALE_AFTER + 1.minute).ago)
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    card.account.syncs.create!(window_start_date: Date.new(2026, 10, 12)).update_columns(status: "completed")
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  # A failed sync rebuilt nothing either: the backdated 500 is left out
  # (3.06) until a rebuild that includes it completes (4.29).
  test "cycle interest stays unknown after a backdated entry's sync fails, until a rebuild covers it" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    card.account.syncs.incomplete.sole.update_columns(status: "failed")
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    card.account.sync_later(window_start_date: Date.new(2026, 10, 12)).perform
    assert_equal BigDecimal("4.29"), card.reload.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  # A running sync has already read its window, so a backdated entry saved
  # while it runs is not in what it rebuilds. It is asked for a full resync
  # once it finishes, and the figure stays unknown until that has run.
  test "cycle interest stays unknown when a backdated entry is saved during a running sync" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    running = card.account.sync_later(window_start_date: Date.new(2026, 10, 15))
    running.start!
    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    card.account.perform_sync(running)
    running.finalize_if_all_children_finalized
    assert running.reload.completed?
    assert_nil card.reload.cycle_interest(last_close: last_close, as_of: as_of)

    follow_up = card.account.syncs.incomplete.sole
    assert_nil follow_up.window_start_date
    follow_up.perform
    assert_equal BigDecimal("4.29"), card.reload.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  test "cycle interest stays unknown while a long sync is still running" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)

    sync = card.account.sync_later(window_start_date: Date.new(2026, 10, 12))
    sync.update_columns(status: "syncing", created_at: (Sync::VISIBLE_FOR + 1.minute).ago)

    assert_nil card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: Date.new(2026, 10, 16))
  end

  # A restart can leave a sync marked running that will never finish. Once a
  # newer sync on the account has completed, the records have been rebuilt
  # after it, so it no longer counts; a completed sync from before it does
  # not clear it.
  test "cycle interest ignores an orphaned sync once a newer one has completed" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    orphan = card.account.syncs.create!(window_start_date: Date.new(2026, 10, 12))
    orphan.update_columns(status: "syncing", created_at: 10.minutes.ago)
    earlier = card.account.syncs.create!
    earlier.update_columns(status: "completed", created_at: 20.minutes.ago)
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    newer = card.account.syncs.create!
    newer.update_columns(status: "completed", created_at: 5.minutes.ago)
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  # A manual account's newer sync rebuilds only from its own window's start,
  # so it clears an older one only when that window covers the older one's.
  test "cycle interest stays unknown when a newer sync rebuilt only later days" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    running = card.account.syncs.create!(window_start_date: Date.new(2026, 10, 1))
    running.update_columns(status: "syncing", created_at: 10.minutes.ago)
    newer = card.account.syncs.create!(window_start_date: Date.current)
    newer.update_columns(status: "completed", created_at: 5.minutes.ago)
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    # A newer window starting the same day, or earlier, covers it
    newer.update_columns(window_start_date: Date.new(2026, 10, 1))
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount
    newer.update_columns(window_start_date: Date.new(2026, 9, 25))
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount

    # A running full rebuild is covered only by another full rebuild
    running.update_columns(window_start_date: nil)
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)
    newer.update_columns(window_start_date: nil)
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  # A linked account's balances are rebuilt from the provider's balance on
  # every sync, whatever the window, so any newer completed sync clears an
  # older one.
  test "on a linked card a newer completed sync clears an older one whatever its window" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    card.account.update!(plaid_account: plaid_accounts(:one))
    last_close = Date.new(2026, 10, 10)
    as_of = Date.new(2026, 10, 16)

    stuck = card.account.syncs.create!(window_start_date: Date.new(2026, 10, 1))
    stuck.update_columns(status: "syncing", created_at: 10.minutes.ago)
    assert_nil card.cycle_interest(last_close: last_close, as_of: as_of)

    newer = card.account.syncs.create!(window_start_date: Date.new(2026, 10, 15))
    newer.update_columns(status: "completed", created_at: 5.minutes.ago)
    assert_equal BigDecimal("3.06"), card.cycle_interest(last_close: last_close, as_of: as_of).first.amount
  end

  # A linked account's balances are calculated back from the provider's
  # balance on every sync, whatever the window, so an entry dated after the
  # cycle still moves the cycle's records.
  test "cycle interest on a linked card is unknown while any sync is pending" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    card.account.update!(plaid_account: plaid_accounts(:one))

    card.account.sync_later(window_start_date: Date.new(2026, 10, 17))

    assert_nil card.cycle_interest(last_close: Date.new(2026, 10, 10), as_of: Date.new(2026, 10, 16))
  end

  # The earlier statement counts payments up to and including the close that
  # ends its following cycle: one on that close day settles August, one the
  # day after goes to September and leaves August carried.
  test "without a due day, a payment on the following close day settles the earlier statement" do
    { Date.new(2026, 9, 30) => false, Date.new(2026, 10, 1) => true }.each do |paid_on, residual|
      card = interest_card(close_day: 31, due_day: nil)
      charge(card.account, Date.new(2026, 8, 15), 1000)
      charge(card.account, paid_on, -1000)
      charge(card.account, Date.new(2026, 10, 5), 500)

      summary = card.statement_summary(as_of: Date.new(2026, 10, 20), viewer: users(:family_admin))
      assert_equal residual, summary.residual_interest, "paid on #{paid_on}"
      assert_equal residual, summary.estimated_interest.positive?, "paid on #{paid_on}"
    end
  end

  test "an actual/360 card divides the APR by 360 days" do
    card = interest_card(close_day: 10, due_day: 26)
    card.update!(day_count_convention: "actual_360")
    charge(card.account, Date.new(2026, 8, 20), 1000)
    charge(card.account, Date.new(2026, 9, 20), -500)

    # 20,000 balance-days x 0.18 / 360
    assert_equal BigDecimal("10.00"), card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first.amount
  end

  test "a balance update that lowers the balance counts from its own day" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    balance_update(card.account, Date.new(2026, 9, 21), 500)

    # A balance update is not a payment, so it has no next-day rule:
    # 1,000 x 20 (1-20 Sep) + 500 x 10 (21-30 Sep) = 25,000 balance-days.
    # From the next day it would be 25,500, or 12.58.
    assert_equal BigDecimal("12.33"), card.cycle_interest(last_close: Date.new(2026, 8, 31), as_of: Date.new(2026, 9, 30)).first.amount
  end

  test "cycle interest is unknown without an APR" do
    card = interest_card(close_day: 10, due_day: 26)
    card.update!(apr: nil)
    charge(card.account, Date.new(2026, 8, 20), 1000)

    assert_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))
  end

  test "cycle interest is unknown when the cycle holds an entry in another currency" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 8, 20), 1000)
    card.account.entries.create!(
      name: "Foreign charge", date: Date.new(2026, 9, 15), amount: 50, currency: "EUR", entryable: Transaction.new
    )

    assert_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))
  end

  test "cycle interest is unknown when an entry in the cycle is newer than the balance records" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 8, 20), 1000)
    charge(card.account, Date.new(2026, 10, 5), 100)
    assert_not_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))

    # Posted after the last sync built the balance records, which end on 5 October.
    card.account.entries.create!(
      name: "Unsynced charge", date: Date.new(2026, 10, 8), amount: 2000, currency: "USD", entryable: Transaction.new
    )

    assert_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))
  end

  test "cycle interest is unknown when an entry before the cycle is newer than the balance records" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 5), 1000)
    assert_not_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))

    # Posted after the records, which end on 5 September, and before the cycle opens
    card.account.entries.create!(
      name: "Unsynced charge", date: Date.new(2026, 9, 8), amount: 2000, currency: "USD", entryable: Transaction.new
    )

    assert_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))
  end

  test "cycle interest is unknown rather than in grace when a stale record shows the statement cleared" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 1), 100)
    charge(card.account, Date.new(2026, 9, 5), -100)
    assert_equal 0, card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first.amount

    # The records end at 0 on 5 September; this charge is in the closed statement
    card.account.entries.create!(
      name: "Unsynced charge", date: Date.new(2026, 9, 8), amount: 2000, currency: "USD", entryable: Transaction.new
    )

    assert_nil card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10))
  end

  test "a card takes actual/365 by default and accepts only the listed bases" do
    card = statement_card(close_day: 10, due_day: 26)

    assert_equal "actual_365", card.day_count_convention

    card.day_count_convention = "actual_360"
    assert card.valid?

    card.day_count_convention = "thirty_360"
    assert_not card.valid?
    assert card.errors[:day_count_convention].present?
  end

  test "the statement summary refuses a remaining amount it cannot total" do
    card = statement_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 20), 300)
    foreign = card.account.entries.create!(
      name: "Foreign payment",
      date: Date.new(2026, 10, 12),
      amount: -100,
      currency: "EUR",
      entryable: Transaction.new
    )

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_nil summary.remaining
    assert_nil summary.status
    assert_nil summary.charges
    assert_nil summary.credits
    assert_nil summary.accrued
    assert_nil summary.estimated_interest
    assert foreign.persisted?
  end

  # Statement cycles from uploaded statements. The card closes on the 13th
  # by its fixed day; Bankwest's real closes move between the 11th and 15th.

  # Without an APR the interest's own check up to `as_of` stays out of it.
  test "one statement summary checks each close's currency once" do
    card = earlier_bill_card_with_foreign_charge(Date.new(2026, 9, 11))
    card.update!(apr: nil)

    counts = []
    count_checks = ->(*, payload) do
      sql = payload[:sql]
      counts << [ sql, payload[:type_casted_binds].then { |binds| binds.respond_to?(:call) ? binds.call : binds } ] if sql.start_with?("SELECT COUNT(") && sql.match?(/"entries"\."date" <= \$\d+( AND "entries"\."currency" = \$\d+)?\z/)
    end
    ActiveSupport::Notifications.subscribed(count_checks, "sql.active_record") do
      card.statement_summary(as_of: Date.new(2026, 11, 12), viewer: users(:family_admin))
    end
    assert counts.any?
    assert_equal counts.uniq.size, counts.size, "a close's currency was checked twice in one summary"
  end

  test "a due offset counts days from the close, and wins over a due day" do
    card = statement_card(close_day: 13, due_day: nil)
    card.update!(due_days_after_close: 14)
    assert_equal Date.new(2026, 7, 29), card.payment_due_date_for(Date.new(2026, 7, 15))
    assert_equal Date.new(2026, 2, 14), card.payment_due_date_for(Date.new(2026, 1, 31))

    card.update!(due_day: 27)
    assert_equal Date.new(2026, 7, 29), card.payment_due_date_for(Date.new(2026, 7, 15))

    card.update!(due_days_after_close: nil)
    assert_equal Date.new(2026, 7, 27), card.payment_due_date_for(Date.new(2026, 7, 15))
  end

  test "without a close day, a due day falls in the month of the date it is given" do
    card = statement_card(close_day: nil, due_day: 27)

    assert_equal Date.new(2026, 7, 27), card.payment_due_date_for(Date.new(2026, 7, 15))
  end

  # A known miss: Bankwest moved the 11 Dec 2025 statement's due date to
  # 29 Dec for the holidays. Holidays are out of scope; the Overview shows
  # 25 Dec for that statement.
  test "a due offset does not move for holidays" do
    card = statement_card(close_day: 13, due_day: nil)
    card.update!(due_days_after_close: 14)

    assert_equal Date.new(2025, 12, 25), card.payment_due_date_for(Date.new(2025, 12, 11))
  end

  test "the due offset is 1 to 60 days" do
    card = statement_card(close_day: 13, due_day: nil)

    [ 1, 60, nil ].each { |days| card.due_days_after_close = days; assert card.valid?, "#{days.inspect} should be valid" }
    [ 0, 61 ].each { |days| card.due_days_after_close = days; assert_not card.valid?, "#{days} should be invalid" }
  end

  # Bankwest: 2% of the closing balance or $20, whichever is greater, or the
  # whole balance under $20. The bank truncates to the cent: these are the
  # eight printed minimums, four of which rounding would get wrong.
  test "a percentage minimum truncates to the cent, as the bank prints it" do
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: 100)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)

    {
      "1813.38" => "36.26", "1159.90" => "23.19", "1405.14" => "28.10", "1086.24" => "21.72",
      "3728.24" => "74.56", "1097.76" => "21.95", "3158.41" => "63.16", "2242.12" => "44.84"
    }.each do |balance, minimum|
      assert_equal Money.new(BigDecimal(minimum), "USD"), card.minimum_payment_for(Money.new(BigDecimal(balance), "USD")), "on #{balance}"
    end
  end

  test "the floor applies below it, and a balance under the floor is the minimum" do
    card = statement_card(close_day: 13, due_day: 27)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)

    assert_equal Money.new(20, "USD"), card.minimum_payment_for(Money.new(500, "USD"))
    assert_equal Money.new(15, "USD"), card.minimum_payment_for(Money.new(15, "USD"))
  end

  test "no minimum is due on a zero, credit or unknown balance" do
    card = statement_card(close_day: 13, due_day: 27)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)

    assert_nil card.minimum_payment_for(Money.new(0, "USD"))
    assert_nil card.minimum_payment_for(Money.new(-50, "USD"))
    assert_nil card.minimum_payment_for(nil)
  end

  test "without a percentage the fixed minimum is used exactly as before" do
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: 100)

    assert_equal Money.new(100, "USD"), card.minimum_payment_for(Money.new(2242.12, "USD"))
    assert_nil statement_card(close_day: 13, due_day: 27, minimum_payment: nil).minimum_payment_for(Money.new(2242.12, "USD"))
  end

  test "a 0% minimum with no floor is no minimum, and with a floor is the floor" do
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: 100)
    card.update!(minimum_payment_percent: 0)
    assert_nil card.minimum_payment_for(Money.new(500, "USD"))

    card.update!(minimum_payment_floor: 20)
    assert_equal Money.new(20, "USD"), card.minimum_payment_for(Money.new(500, "USD"))
  end

  test "the minimum percentage is 0 to 100" do
    card = statement_card(close_day: 13, due_day: 27)

    [ 0, 100, nil ].each { |pct| card.minimum_payment_percent = pct; assert card.valid?, "#{pct.inspect} should be valid" }
    [ BigDecimal("-0.01"), BigDecimal("100.01") ].each { |pct| card.minimum_payment_percent = pct; assert_not card.valid?, "#{pct} should be invalid" }
  end

  test "the minimum floor is not negative and fits its column" do
    card = statement_card(close_day: 13, due_day: 27)

    [ 0, BigDecimal("99999999.99"), nil ].each { |floor| card.minimum_payment_floor = floor; assert card.valid?, "#{floor.inspect} should be valid" }
    [ BigDecimal("-0.01"), 100_000_000 ].each do |floor|
      card.minimum_payment_floor = floor
      assert_not card.valid?, "#{floor} should be invalid"
      assert card.errors[:minimum_payment_floor].present?
    end
  end

  test "a minimum payment is not negative and fits its column" do
    card = statement_card(close_day: 13, due_day: 27)

    [ 0, BigDecimal("99999999.99"), nil ].each { |minimum| card.minimum_payment = minimum; assert card.valid?, "#{minimum.inspect} should be valid" }
    [ BigDecimal("-0.01"), 100_000_000 ].each do |minimum|
      card.minimum_payment = minimum
      assert_not card.valid?, "#{minimum} should be invalid"
      assert card.errors[:minimum_payment].present?
    end
  end

  test "an existing card with a negative minimum payment still saves other changes" do
    card = statement_card(close_day: 13, due_day: 27)
    card.update_column(:minimum_payment, -5)

    assert card.reload.update(minimum_payment_floor: 20)
    assert_equal 20, card.reload.minimum_payment_floor
  end

  test "an existing card with a negative floor still saves other changes" do
    card = statement_card(close_day: 13, due_day: 27)
    card.update_column(:minimum_payment_floor, -5)

    assert card.reload.update(minimum_payment: 90)
    assert_equal 90, card.reload.minimum_payment
  end

  test "on a Plaid-synced card the minimum Plaid reported wins over the percentage" do
    travel_to Date.new(2026, 12, 20)
    statement = Money.new(BigDecimal("2242.12"), "USD")
    linked = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    linked.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    legacy = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    legacy.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: linked.account, provider: plaid_card_account("acc_card_linked"))
    legacy.account.update!(plaid_account: plaid_card_account("acc_card_legacy"))

    assert_equal Money.new(44.84, "USD"), linked.reload.minimum_payment_for(statement)
    assert_equal Money.new(44.84, "USD"), legacy.reload.minimum_payment_for(statement)

    report_plaid_minimum(linked, 120)
    report_plaid_minimum(legacy, 130)

    assert_equal Money.new(120, "USD"), linked.reload.minimum_payment_for(statement)
    assert_equal Money.new(130, "USD"), legacy.reload.minimum_payment_for(statement)
    assert linked.provider_reported_minimum?
  end

  test "a minimum typed by hand on a Plaid-linked card does not override the percentage" do
    travel_to Date.new(2026, 12, 20)
    statement = Money.new(BigDecimal("2242.12"), "USD")
    typed = statement_card(close_day: 13, due_day: 27, minimum_payment: 120)
    typed.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: typed.account, provider: plaid_card_account("acc_card_typed"))
    edited = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    edited.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: edited.account, provider: plaid_card_account("acc_card_edited"))
    report_plaid_minimum(edited, 120)
    edited.update!(minimum_payment: 90)

    assert_equal Money.new(44.84, "USD"), typed.reload.minimum_payment_for(statement)
    assert_equal Money.new(44.84, "USD"), edited.reload.minimum_payment_for(statement)
    assert_not typed.provider_reported_minimum?
  end

  test "a card no longer linked to Plaid uses the percentage" do
    travel_to Date.new(2026, 12, 20)
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    link = AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_unlinked"))
    report_plaid_minimum(card, 120)
    link.destroy!

    assert_equal Money.new(44.84, "USD"), card.reload.minimum_payment_for(Money.new(BigDecimal("2242.12"), "USD"))
  end

  test "Plaid's minimum is capped at the statement balance and a zero minimum is none" do
    travel_to Date.new(2026, 12, 20)
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_capped"))
    report_plaid_minimum(card, 120)

    assert_equal Money.new(50, "USD"), card.reload.minimum_payment_for(Money.new(50, "USD"))
    assert_equal Money.new(120, "USD"), card.minimum_payment_for(Money.new(500, "USD"))

    report_plaid_minimum(card, 0)

    assert_nil card.reload.minimum_payment_for(Money.new(500, "USD"))
  end

  test "Plaid's minimum stands uncapped when the statement balance is unknown" do
    travel_to Date.new(2026, 12, 20)
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_unknown"))
    plain = statement_card(close_day: 13, due_day: 27, minimum_payment: 120)
    plain.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    report_plaid_minimum(card, 120)

    assert_equal Money.new(120, "USD"), card.reload.minimum_payment_for(nil)
    assert_not card.minimum_payment_shortfall?(balance: nil)
    assert_nil plain.minimum_payment_for(nil)

    report_plaid_minimum(card, 0)

    assert_nil card.reload.minimum_payment_for(nil)
  end

  test "a minimum Plaid reported for an earlier statement gives way to the percentage" do
    statement = Money.new(BigDecimal("2242.12"), "USD")
    cards = { "2026-10-10" => nil, "2026-11-05" => nil, "2026-11-06" => nil }.to_h do |issued_on, _|
      card = statement_card(close_day: 10, due_day: 26, minimum_payment: nil)
      card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
      AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_#{issued_on}"))
      report_plaid_minimum(card, 25, issued_on: Date.parse(issued_on))
      [ issued_on, card.reload ]
    end
    as_of = Date.new(2026, 11, 16)

    assert_equal Money.new(44.84, "USD"), cards["2026-10-10"].minimum_payment_for(statement, as_of: as_of)
    assert_equal Money.new(44.84, "USD"), cards["2026-11-05"].minimum_payment_for(statement, as_of: as_of)
    assert_equal Money.new(25, "USD"), cards["2026-11-06"].minimum_payment_for(statement, as_of: as_of)
    assert_equal Money.new(25, "USD"), cards["2026-10-10"].minimum_payment_for(statement, as_of: Date.new(2026, 10, 16))
  end

  # Judged as of 16 Oct, the last close is 10 Oct and the next 10 Nov. A
  # statement Plaid dates from 6 Nov, within the tolerance of that next close,
  # is the next statement's.
  test "a minimum Plaid reported for a later statement gives way to the percentage" do
    statement = Money.new(BigDecimal("2242.12"), "USD")
    cards = %w[2026-11-05 2026-11-06].to_h do |issued_on|
      card = statement_card(close_day: 10, due_day: 26, minimum_payment: nil)
      card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
      AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_later_#{issued_on}"))
      report_plaid_minimum(card, 25, issued_on: Date.parse(issued_on))
      [ issued_on, card.reload ]
    end
    as_of = Date.new(2026, 10, 16)

    assert_equal Money.new(25, "USD"), cards["2026-11-05"].minimum_payment_for(statement, as_of: as_of)
    assert_equal Money.new(44.84, "USD"), cards["2026-11-06"].minimum_payment_for(statement, as_of: as_of)
  end

  test "a percentage minimum can ask for a payment unless it is 0% with no floor" do
    card = statement_card(close_day: 10, due_day: 26, minimum_payment: nil)
    assert_not card.percentage_minimum?, "no rule"

    card.update!(minimum_payment_percent: 0, minimum_payment_floor: nil)
    assert_not card.percentage_minimum?, "0% with no floor"

    card.update!(minimum_payment_floor: 0)
    assert_not card.percentage_minimum?, "0% with a zero floor"

    card.update!(minimum_payment_floor: 20)
    assert card.percentage_minimum?, "0% with a floor"

    card.update!(minimum_payment_percent: 2, minimum_payment_floor: nil)
    assert card.percentage_minimum?, "2% with no floor"
  end

  test "a Plaid minimum without a readable statement date gives way to the percentage" do
    statement = Money.new(BigDecimal("2242.12"), "USD")
    [ 13, nil ].product([ nil, "not-a-date" ]).each_with_index do |(close_day, issued_on), index|
      card = statement_card(close_day: close_day, due_day: 27, minimum_payment: nil)
      card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
      AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_undated_#{index}"))
      report_plaid_minimum(card, 25, issued_on: issued_on)

      assert_equal Money.new(44.84, "USD"), card.reload.minimum_payment_for(statement), "close day #{close_day.inspect}, issue date #{issued_on.inspect}"
    end
  end

  test "a dated Plaid minimum on a card with no close day stands" do
    card = statement_card(close_day: nil, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_no_close"))
    report_plaid_minimum(card, 25, issued_on: Date.new(2026, 10, 10))

    assert_equal Money.new(25, "USD"), card.reload.minimum_payment_for(Money.new(BigDecimal("2242.12"), "USD"))
  end

  test "the statement summary and the shortfall judge Plaid's minimum on their own date" do
    card = statement_card(close_day: 10, due_day: 26, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_summary"))
    report_plaid_minimum(card, 2300, issued_on: Date.new(2026, 10, 10))
    charge(card.account, Date.new(2026, 9, 20), 2242.12)
    card.reload
    as_of = Date.new(2026, 10, 16)

    assert_equal Money.new(BigDecimal("2242.12"), "USD"), card.statement_summary(as_of: as_of, viewer: users(:family_admin)).minimum
    assert_not card.minimum_payment_shortfall?(as_of: as_of)
  end

  test "the Plaid minimum check is worked out once per load" do
    travel_to Date.new(2026, 12, 20)
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_memo"))
    report_plaid_minimum(card, 120)
    card.reload
    statement = Money.new(BigDecimal("2242.12"), "USD")

    ActiveRecord::Base.uncached do
      assert_equal Money.new(120, "USD"), card.minimum_payment_for(statement)
      assert_no_queries { card.minimum_payment_for(statement) }
    end
  end

  test "a Plaid-synced card with no reported minimum uses the percentage" do
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: nil)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    AccountProvider.create!(account: card.account, provider: plaid_card_account("acc_card_none"))

    assert_equal Money.new(44.84, "USD"), card.reload.minimum_payment_for(Money.new(BigDecimal("2242.12"), "USD"))
  end

  test "the shortfall and the summary use the percentage minimum" do
    card = statement_card(close_day: 13, due_day: 27, minimum_payment: 100)
    card.update!(minimum_payment_percent: 2, minimum_payment_floor: 20)
    charge(card.account, Date.new(2026, 7, 1), 2242.12)
    as_of = Date.new(2026, 7, 20)

    summary = card.statement_summary(as_of: as_of, viewer: users(:family_admin))
    assert_equal Money.new(44.84, "USD"), summary.minimum
    assert card.minimum_payment_shortfall?(as_of: as_of)

    card.update!(minimum_payment_floor: 5000)
    # The floor caps at the balance, so the minimum is the whole bill.
    assert_not card.minimum_payment_shortfall?(as_of: as_of)
  end

  # Introductory APR: the step-up applies from the expiry date itself.
  test "the effective APR is the intro rate before the expiry and the step-up rate from it" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    assert_equal 0, card.effective_apr(on: Date.new(2027, 1, 4))
    assert_equal BigDecimal("22.9"), card.effective_apr(on: Date.new(2027, 1, 5))
    assert_equal BigDecimal("22.9"), card.effective_apr(on: Date.new(2027, 1, 6))
  end

  test "without an intro rate the effective APR is the APR" do
    card = statement_card(close_day: 10, due_day: 26)

    assert_equal BigDecimal("18.99"), card.effective_apr(on: Date.new(2030, 1, 1))
  end

  test "an expiry needs a step-up rate and a step-up rate needs an expiry" do
    card = statement_card(close_day: 10, due_day: 26)

    card.assign_attributes(intro_apr_expires_on: Date.new(2027, 1, 5), after_intro_apr: nil)
    assert_not card.valid?
    assert_includes card.errors[:after_intro_apr], I18n.t("activerecord.errors.models.credit_card.attributes.after_intro_apr.required_with_expiry")

    card.assign_attributes(intro_apr_expires_on: nil, after_intro_apr: 22.9)
    assert_not card.valid?
    assert_includes card.errors[:intro_apr_expires_on], I18n.t("activerecord.errors.models.credit_card.attributes.intro_apr_expires_on.required_with_rate")

    card.assign_attributes(intro_apr_expires_on: Date.new(2027, 1, 5), after_intro_apr: 22.9)
    assert card.valid?
  end

  test "an intro rate needs an APR" do
    card = statement_card(close_day: 10, due_day: 26)

    card.assign_attributes(apr: nil, intro_apr_expires_on: Date.new(2027, 1, 5), after_intro_apr: 22.9)
    assert_not card.valid?
    assert_includes card.errors[:apr], I18n.t("activerecord.errors.models.credit_card.attributes.apr.required_with_intro")

    card.assign_attributes(apr: 0)
    assert card.valid?
  end

  test "the step-up rate is not negative and fits its column" do
    card = statement_card(close_day: 10, due_day: 26)

    card.assign_attributes(after_intro_apr: BigDecimal("-0.01"), intro_apr_expires_on: Date.new(2027, 1, 5))
    assert_not card.valid?
    assert card.errors.of_kind?(:after_intro_apr, :greater_than_or_equal_to)

    card.assign_attributes(after_intro_apr: 100_000_000)
    assert_not card.valid?
    assert card.errors.of_kind?(:after_intro_apr, :less_than)

    [ 0, BigDecimal("99999999.99") ].each { |rate| card.assign_attributes(after_intro_apr: rate); assert card.valid?, "#{rate} should be valid" }
  end

  # 1,000 owed over the 30-day cycle 11 Sep - 10 Oct, the intro ending on
  # 26 Sep. A rate after the intro of 18% saved on 1 Oct prices the 15 days
  # from the expiry: 1,000 x 18% / 365 x 15 = 7.40. The 15 intro days stay at
  # 0%; re-pricing them too would give 14.79.
  test "a new rate after the intro saved after the expiry keeps the cycle's intro days at the intro rate" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 1), 1000)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2026, 9, 26))

    travel_to(Date.new(2026, 10, 1)) { card.update!(after_intro_apr: 18) }

    interest = card.reload.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first
    assert_equal Money.new(7.40, "USD"), interest
  end

  test "clearing the intro's end date makes the rate after the intro the APR" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      card.update!(intro_apr_expires_on: nil)

      card.reload
      assert_equal BigDecimal("22.9"), card.apr
      assert_nil card.after_intro_apr
      assert_nil card.intro_apr_expires_on
      assert_equal BigDecimal("22.9"), card.effective_apr(on: Date.current)
    end
  end

  test "clearing the intro's end date as the form sends it, empty, ends the intro too" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    card.update!(intro_apr_expires_on: "")

    card.reload
    assert_equal BigDecimal("22.9"), card.apr
    assert_nil card.after_intro_apr
  end

  test "clearing the intro end date with a non-numeric step-up rate is refused and keeps the APR" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 1.99, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    [ "bad", "0x1A" ].each do |rate|
      assert_not card.update(intro_apr_expires_on: "", after_intro_apr: rate), "#{rate} should be refused"
      assert card.errors.of_kind?(:after_intro_apr, :not_a_number), "#{rate} should be not a number"

      card.reload
      assert_equal BigDecimal("1.99"), card.apr
      assert_equal BigDecimal("22.9"), card.after_intro_apr
      assert_equal Date.new(2027, 1, 5), card.intro_apr_expires_on
    end

    card.update!(intro_apr_expires_on: "", after_intro_apr: "24.5")
    assert_equal BigDecimal("24.5"), card.reload.apr
    assert_nil card.after_intro_apr
  end

  test "clearing the intro end date with an out-of-range step-up rate is refused and keeps the APR" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 1.99, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    { "-5" => :greater_than_or_equal_to, CreditCard::CREDIT_LIMIT_CEILING.to_s => :less_than }.each do |rate, kind|
      assert_not card.update(intro_apr_expires_on: "", after_intro_apr: rate), "#{rate} should be refused"
      assert card.errors.of_kind?(:after_intro_apr, kind), "#{rate} should be refused as #{kind}"

      card.reload
      assert_equal BigDecimal("1.99"), card.apr
      assert_equal BigDecimal("22.9"), card.after_intro_apr
      assert_equal Date.new(2027, 1, 5), card.intro_apr_expires_on
    end

    card.update!(intro_apr_expires_on: "", after_intro_apr: "0")
    assert_equal BigDecimal("0"), card.reload.apr
    assert_nil card.after_intro_apr
  end

  test "an intro end date that is not a real date is invalid" do
    card = statement_card(close_day: 10, due_day: 26)

    card.assign_attributes(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: "2027-02-30")
    assert_not card.valid?
    assert_equal [ :invalid ], card.errors.details[:intro_apr_expires_on].pluck(:error), "wrong, not missing"

    card.assign_attributes(intro_apr_expires_on: "2027-02-28")
    assert card.valid?

    card.assign_attributes(after_intro_apr: nil, intro_apr_expires_on: "")
    assert card.valid?
  end

  test "an end date that is not a date is refused instead of ending the intro" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    assert_not card.update(intro_apr_expires_on: "not-a-date")
    assert card.errors.of_kind?(:intro_apr_expires_on, :invalid)

    card.reload
    assert_equal 0, card.apr
    assert_equal BigDecimal("22.9"), card.after_intro_apr
    assert_equal Date.new(2027, 1, 5), card.intro_apr_expires_on
  end

  test "clearing the intro's end date and its rate after keeps the APR" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    card.update!(intro_apr_expires_on: nil, after_intro_apr: nil)

    assert_equal 0, card.reload.apr
  end

  test "a new APR while the intro runs keeps the intro rate" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 1, 4) do
      card.update!(apr: 1.9)

      card.reload
      assert_equal BigDecimal("1.9"), card.apr
      assert_equal Date.new(2027, 1, 5), card.intro_apr_expires_on
      assert_equal BigDecimal("22.9"), card.after_intro_apr
    end
  end

  test "after the intro has ended, a new APR is saved as the intro rate" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      card.update!(apr: 1.9)

      card.reload
      assert_equal BigDecimal("1.9"), card.apr
      assert_equal BigDecimal("22.9"), card.after_intro_apr
    end
  end

  test "after the intro has ended, a save that leaves the APR alone keeps the intro rate" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

    travel_to Date.new(2027, 3, 1) do
      card.update!(minimum_payment: 50)

      assert_equal Date.new(2027, 1, 5), card.reload.intro_apr_expires_on
      assert_equal BigDecimal("22.9"), card.effective_apr(on: Date.current)
    end
  end

  # An import restores the APR and its intro fields in one save, after the
  # expiry as often as before it.
  test "an APR saved with its intro fields keeps them after the expiry" do
    travel_to Date.new(2027, 3, 1) do
      card = CreditCard.create!(apr: 0, after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2027, 1, 5))

      assert_equal Date.new(2027, 1, 5), card.reload.intro_apr_expires_on
      assert_equal BigDecimal("22.9"), card.effective_apr(on: Date.current)
    end
  end

  # 1,000 owed over the 30-day cycle 11 Sep - 10 Oct: 0% for 15 days, 18%
  # for the 15 from the expiry on 26 Sep. 1,000 x 18% / 365 x 15 = 7.40.
  test "cycle interest charges each day at that day's rate" do
    card = interest_card(close_day: 10, due_day: 26)
    charge(card.account, Date.new(2026, 9, 1), 1000)
    card.update!(apr: 0, after_intro_apr: 18, intro_apr_expires_on: Date.new(2026, 9, 26))

    interest = card.cycle_interest(last_close: Date.new(2026, 9, 10), as_of: Date.new(2026, 10, 10)).first
    assert_equal Money.new(7.40, "USD"), interest
  end

  test "the daily rate in the summary follows the effective APR" do
    card = interest_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 18, intro_apr_expires_on: Date.new(2026, 9, 26))

    assert_equal 0, card.statement_summary(as_of: Date.new(2026, 9, 20), viewer: users(:family_admin)).daily_rate
    assert_equal BigDecimal(18) / 365, card.statement_summary(as_of: Date.new(2026, 10, 1), viewer: users(:family_admin)).daily_rate
  end

  # The next statement if nothing more is paid: what is still owed on the
  # closed one, what has been charged since, and the interest the open cycle
  # will add by its close. 1,200 carried and 412 charged on
  # 12 Oct at 12%: 11 Oct at 1,200 and the 30 days from 12 Oct at 1,612 come
  # to 16.29 by the 10 Nov close.
  test "the next statement forecast carries the unpaid bill, the new charges and the cycle's interest" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_equal Money.new(1628.29, "USD"), summary.forecast
    assert_equal Date.new(2026, 11, 26), summary.next_due_date
  end

  # The forecast's principal is the printed bill, so the cycle's interest is
  # charged on it too: each day's recorded balance plus the 1,000 the records
  # do not hold. 1,200 x 31 days (11 Oct-10 Nov) x 12% / 365 = 12.23, of
  # which the 6 days to 16 Oct are 2.37.
  # Without an APR there is no interest to wait for, but the forecast still
  # reads the balance records, so a backdated entry's pending sync leaves it
  # unknown until the rebuild: 1,000 + 100 + 500 once it has run.
  test "the forecast without an APR is unknown while a backdated entry waits for its sync" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: nil)
    charge(card.account, Date.new(2026, 9, 20), 1000)
    charge(card.account, Date.new(2026, 10, 15), 100)
    as_of = Date.new(2026, 10, 16)
    assert_equal Money.new(1100, "USD"), card.statement_summary(as_of: as_of, viewer: users(:family_admin)).forecast

    entry = card.account.entries.create!(
      name: "Backdated charge", date: Date.new(2026, 10, 12), amount: 500, currency: "USD", entryable: Transaction.new
    )
    entry.sync_account_later
    assert_nil card.statement_summary(as_of: as_of, viewer: users(:family_admin)).forecast

    card.account.syncs.incomplete.sole.perform
    assert_equal Money.new(1600, "USD"), card.reload.statement_summary(as_of: as_of, viewer: users(:family_admin)).forecast
  end

  test "after an intro expires the forecast charges the step-up rate, not the intro rate" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 0, after_intro_apr: 12, intro_apr_expires_on: Date.new(2026, 9, 1))
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    assert_equal Money.new(1628.29, "USD"), summary.forecast
  end

  # The forecast is the statement if nothing more is paid. Paying the bill by
  # its due date waives the interest, which the grace line says; the forecast
  # still adds it, so it matches the statement that comes if the bill is not.
  test "up to the due date the forecast adds the interest an unpaid bill would bring" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 26), viewer: users(:family_admin))

    assert_equal Money.new(1628.29, "USD"), summary.forecast
  end

  # Before the due date too, a forecast without its interest would be the
  # bill plus the new charges, a statement no path reaches, so none is given.
  test "up to the due date the forecast is unknown when the cycle's interest is" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)
    # Posted after the last sync built the balance records.
    card.account.entries.create!(
      name: "Unsynced charge", date: Date.new(2026, 10, 14), amount: 50, currency: "USD", entryable: Transaction.new
    )

    summary = card.reload.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_nil summary.estimated_interest
    assert_not_nil summary.remaining
    assert_not_nil summary.accrued
    assert_nil summary.forecast
  end

  test "without a due date the forecast keeps the interest of an unpaid bill" do
    card = statement_card(close_day: 10, due_day: nil)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal Money.new(1628.29, "USD"), summary.forecast
  end

  test "a bill paid in full leaves only the new charges, with no interest" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)
    charge(card.account, Date.new(2026, 10, 14), -1200)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal Money.new(412, "USD"), summary.forecast
  end

  test "a part-paid bill carries its remainder, the new charges and the cycle's interest" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)
    charge(card.account, Date.new(2026, 10, 14), -600)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 27), viewer: users(:family_admin))

    # 1,200 x 1 + 1,612 x 3 + 1,012 x 27 = 33,360 balance-days x 12% / 365 = 10.97
    assert_equal Money.new(1022.97, "USD"), summary.forecast
  end

  # A payment dated after today has not been made yet, so it neither waives
  # the open cycle's interest nor lowers the balance the cycle accrues on.
  test "a scheduled payment of the bill does not take the interest out of the forecast" do
    travel_to Date.new(2026, 10, 27) do
      card = statement_card(close_day: 10, due_day: 26)
      card.update!(apr: 12)
      charge(card.account, Date.new(2026, 9, 20), 1200)
      charge(card.account, Date.new(2026, 10, 12), 412)
      charge(card.account, Date.new(2026, 10, 30), -1200)

      summary = card.statement_summary(as_of: Date.current, viewer: users(:family_admin))

      assert_equal Money.new(1628.29, "USD"), summary.forecast
    end
  end

  test "an entry in another currency dated after today does not hide the forecast" do
    travel_to Date.new(2026, 10, 27) do
      card = statement_card(close_day: 10, due_day: 26)
      card.update!(apr: 12)
      charge(card.account, Date.new(2026, 9, 20), 1200)
      charge(card.account, Date.new(2026, 10, 12), 412)
      card.account.entries.create!(name: "Booked abroad", date: Date.new(2026, 10, 30), amount: 50, currency: "EUR", entryable: Transaction.new)

      summary = card.statement_summary(as_of: Date.current, viewer: users(:family_admin))

      assert_not_nil summary.forecast
      assert_equal Money.new(1628.29, "USD"), summary.forecast
    end
  end

  # Grace turns on the last statement and the one before it, so the one grace
  # check the summary makes reads each of them once.
  test "the summary checks once whether each of the two statements grace turns on was paid by its due date" do
    card = statement_card(close_day: 10, due_day: 26)
    card.update!(apr: 12)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    card.expects(:statement_paid_by_due_date?).twice.returns(false)

    card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))
  end

  test "before the due date a residual cycle's forecast still adds its interest" do
    card = interest_card(close_day: 31, due_day: 25)
    charge(card.account, Date.new(2026, 8, 15), 1000)
    charge(card.account, Date.new(2026, 9, 20), -400)

    # September's 600 is due 25 Oct, but August was carried, so October accrues
    # however September is paid: 600 x 31 x 0.18 / 365 = 9.173
    summary = card.statement_summary(as_of: Date.new(2026, 10, 10), viewer: users(:family_admin))

    assert summary.residual_interest
    assert_equal Money.new(600, "USD"), summary.remaining
    assert_equal Money.new(BigDecimal("609.17"), "USD"), summary.forecast
  end

  test "without an APR the forecast adds no interest, and without a due rule there is no next due date" do
    card = statement_card(close_day: 10, due_day: nil)
    card.update!(apr: nil)
    charge(card.account, Date.new(2026, 9, 20), 1200)
    charge(card.account, Date.new(2026, 10, 12), 412)

    summary = card.statement_summary(as_of: Date.new(2026, 10, 16), viewer: users(:family_admin))

    assert_equal Money.new(1612, "USD"), summary.forecast
    assert_nil summary.next_due_date
  end

  # Judged on 16 Oct for the statement closed on 10 Oct: 1,200 left to pay
  # by 26 Oct, the next close on 10 Nov.
  test "grace applies while something is owed by a due date still ahead, at an APR above zero" do
    card = interest_card(close_day: 10, due_day: 26)
    as_of = Date.new(2026, 10, 16)

    assert card.grace_applies?(grace_summary, as_of: as_of)
    assert card.grace_applies?(grace_summary(due_date: as_of, last_due_date: as_of), as_of: as_of), "the due date is today"

    assert_not card.grace_applies?(grace_summary(due_date: as_of - 1, last_due_date: as_of - 1), as_of: as_of), "the due date has passed"
    assert_not card.grace_applies?(grace_summary(due_date: Date.new(2026, 11, 26)), as_of: as_of), "the due date is the next bill's"
    assert_not card.grace_applies?(grace_summary(remaining: Money.new(0, "USD")), as_of: as_of), "nothing owed"
    assert_not card.grace_applies?(grace_summary(remaining: nil), as_of: as_of), "what is owed is unknown"
    assert_not card.grace_applies?(grace_summary(estimated_interest: nil), as_of: as_of), "the interest is unknown"
    assert_not card.grace_applies?(grace_summary(residual_interest: true), as_of: as_of), "residual interest accrues however it is paid"
  end

  test "grace applies only with an APR above zero today or by the next close" do
    card = interest_card(close_day: 10, due_day: 26)
    as_of = Date.new(2026, 10, 16)

    card.update!(apr: nil)
    assert_not card.grace_applies?(grace_summary, as_of: as_of), "no APR"

    card.update!(apr: 0)
    assert_not card.grace_applies?(grace_summary, as_of: as_of), "0% with no intro"

    card.update!(after_intro_apr: 22.9, intro_apr_expires_on: Date.new(2026, 11, 1))
    assert card.grace_applies?(grace_summary, as_of: as_of), "a 0% intro that ends before the next close"

    card.update!(apr: 22.9, after_intro_apr: 0, intro_apr_expires_on: Date.new(2026, 11, 1))
    assert card.grace_applies?(grace_summary, as_of: as_of), "an APR today that drops to 0% before the next close"
  end

  private
    def grace_summary(**overrides)
      CreditCard::StatementSummary.new(**{
        balance: Money.new(1200, "USD"), remaining: Money.new(1200, "USD"), charges: nil, credits: nil,
        payments_applied: nil, accrued: nil, adjustments: nil,
        due_date: Date.new(2026, 10, 26), last_due_date: Date.new(2026, 10, 26), next_close: Date.new(2026, 11, 10),
        status: :unpaid, scheduled_payment: nil, estimated_interest: Money.new(5, "USD"), residual_interest: false,
        daily_rate: nil, minimum: nil, next_due_date: nil, forecast: nil, earlier_bill: false, earlier_bill_remaining: nil,
        interest_awaiting_sync: false
      }.merge(overrides))
    end

    def statement_card(close_day:, due_day:, minimum_payment: 100, currency: "USD")
      card = CreditCard.create!(
        statement_close_day: close_day,
        due_day: due_day,
        minimum_payment: minimum_payment,
        apr: 18.99,
        available_credit: 5_000
      )

      account = Account.create!(
        family: accounts(:credit_card).family,
        name: "Statement Cycle Card",
        balance: 0,
        currency: currency,
        classification: "liability",
        status: "active",
        accountable: card
      )

      card.reload
    end

    def plaid_card_account(plaid_id)
      plaid_items(:one).plaid_accounts.create!(
        name: "Plaid Card", plaid_id: plaid_id, plaid_type: "credit", plaid_subtype: "credit card", currency: "USD", current_balance: 1000
      )
    end

    # A minimum as Plaid's sync records it, with the last_statement_issue_date
    # that dates the statement it belongs to.
    def report_plaid_minimum(card, minimum, issued_on: Date.current)
      card.enrich_attribute(:minimum_payment, minimum, source: "plaid", ignore_locks: true,
                            metadata: { "last_statement_issue_date" => issued_on&.to_s })
    end

    # 18% so the worked figures read as the usual card examples.
    def interest_card(close_day:, due_day:)
      card = statement_card(close_day: close_day, due_day: due_day)
      card.update!(apr: 18)
      card
    end

    # A 45-day card closing on the 10th that owes 100 from 31 Aug, plus a
    # 110 EUR charge the balance records do not hold.
    def earlier_bill_card_with_foreign_charge(foreign_on)
      card = interest_card(close_day: 10, due_day: nil)
      card.update!(due_days_after_close: 45)
      charge(card.account, Date.new(2026, 8, 31), 100)
      card.account.entries.create!(
        name: "Foreign charge", date: foreign_on, amount: 110, currency: "EUR", entryable: Transaction.new
      )
      card
    end

    def summary_with_due_dates(due_date, last_due_date)
      fields = CreditCard::StatementSummary.members.index_with { nil }
      CreditCard::StatementSummary.new(**fields, due_date: due_date, last_due_date: last_due_date)
    end

    def scheduled_payment_series(card, source:, stale:)
      series = card.account.family.recurring_transactions.create!(
        name: "Card payment #{stale}",
        account: source,
        destination_account: card.account,
        amount: 100,
        currency: "USD",
        status: "active",
        bill_type: "transfer",
        manual: true,
        dedup_scope: "card-payment-#{card.account.id}-#{stale}",
        expected_day_of_month: stale.day,
        last_occurrence_date: stale << 1,
        next_expected_date: stale
      )

      series.reload
    end

    # A balance update states what is owed on that date, as a reconciliation
    # or the opening balance does.
    def balance_update(account, date, balance)
      entry = account.entries.create!(
        name: "Balance update",
        date: date,
        amount: balance,
        currency: account.currency,
        entryable: Valuation.new(kind: "reconciliation")
      )
      materialize_balances(account)
      entry
    end

    # Positive amount is a charge on a liability; negative is a payment, which
    # is how ForwardCalculator reads a card's entries.
    def charge(account, date, amount)
      entry = account.entries.create!(
        name: "Statement test entry",
        date: date,
        amount: amount,
        currency: account.currency,
        entryable: Transaction.new
      )
      materialize_balances(account)
      entry
    end

    # The statement reads the account's balance records, which sync builds from
    # the entries. Tests build them the same way after changing the entries.
    def materialize_balances(account)
      Balance::Materializer.new(account, strategy: :forward).materialize_balances
    end
end
