class CreditCardsController < ApplicationController
  include AccountableResource

  permitted_accountable_attributes(
    :id,
    :available_credit,
    :credit_limit,
    :minimum_payment,
    :minimum_payment_percent,
    :minimum_payment_floor,
    :apr,
    :intro_apr_expires_on,
    :after_intro_apr,
    :annual_fee,
    :expiration_date,
    :statement_close_day,
    :due_day,
    :due_days_after_close,
    :day_count_convention
  )
end
