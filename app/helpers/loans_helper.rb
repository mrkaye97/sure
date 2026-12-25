module LoansHelper
  DAY_COUNT_CONVENTION_LABELS = {
    "thirty_360" => "30/360 (a flat twelfth)",
    "actual_365" => "Actual/365",
    "actual_actual" => "Actual/actual"
  }.freeze

  # The two policies Loan::Insurance knows how to charge.
  def loan_insurance_rate_type_options
    [
      [ "Level term", Loan::Insurance::LEVEL_TERM ],
      [ "Decreasing", Loan::Insurance::DECREASING_LIFE ]
    ]
  end

  # How leveraged the loan was at drawdown, as a design-system colour. Bands are
  # Loan's; the colours are this layer's.
  def loan_leverage_band_class(band)
    {
      conservative: "text-success",
      moderate: "text-warning",
      high: "text-destructive"
    }.fetch(band, "text-secondary")
  end

  # The rate types the form offers, plus the loan's own when a provider wrote
  # one the form does not know (#100 decision 8). Without it the select has no
  # matching option, the browser submits the first one, and saving any other
  # field silently turns an "arm" loan into a fixed one.
  def loan_rate_type_options(loan)
    options = [
      [ "Fixed", Loan::FIXED_RATE_TYPE ],
      [ "Variable", "variable" ],
      [ "Adjustable", "adjustable" ]
    ]
    return options if loan.rate_type.blank? || options.any? { |_, value| value == loan.rate_type }

    options << [ loan.rate_type.titleize, loan.rate_type ]
  end

  def loan_day_count_convention_options
    Loan::DAY_COUNT_CONVENTIONS.map do |convention|
      [ DAY_COUNT_CONVENTION_LABELS.fetch(convention), convention ]
    end
  end
end
