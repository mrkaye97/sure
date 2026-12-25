# frozen_string_literal: true

# The planner's outcome, milestones, chart and year-by-year table.
#
# Formatting only: every figure comes from the RetirementPlan::Simulation
# (and, in FIRE mode, the RetirementPlan::Solver result) the controller built
# with its one reference date, `as_of`, and so does `spending`: :present, :missing
# (nothing to fund from the retirement year on) or :unconverted (only spending
# with no exchange rate yet).
class RetirementPlans::PlannerComponent < ViewComponent::Base
  MISSING_INPUT_MESSAGES = {
    birth_year: "Add your year of birth in settings to see your plan year by year.",
    retirement_date: "Add a retirement date in settings, or switch to retiring as early as the money allows.",
    retirement_spending: "Add the spending your retirement has to fund to see when the money lasts. With nothing to spend, any year would.",
    spending_unconverted: "Your retirement spending is waiting for an exchange rate into your currency, so there is nothing to plan yet.",
    years: "Your settings leave no years to plan. Check your year of birth, the age you plan to and your retirement date."
  }.freeze

  MILESTONE_NAMES = {
    fi_25: "25% of your FI number",
    fi_50: "50% of your FI number",
    fi_75: "75% of your FI number",
    fi_100: "Financial independence",
    coast: "Coast FI"
  }.freeze

  attr_reader :plan, :simulation, :solution, :currency, :milestones, :spending, :as_of

  def initialize(plan:, simulation:, solution:, currency:, as_of:, spending: :present, milestones: [])
    @plan = plan
    @as_of = as_of
    @simulation = simulation
    @solution = solution
    @currency = currency
    @spending = spending
    @milestones = milestones
  end

  def fire?
    plan.mode == "fire"
  end

  # What stops the page from showing a table, if anything.
  def missing_input
    return :birth_year if plan.birth_year.nil?
    return :retirement_date if !fire? && plan.retirement_date.nil?
    return :years unless years_to_plan?
    return :spending_unconverted if spending == :unconverted
    return :retirement_spending if spending == :missing
    # Anything else that leaves nothing to show.
    return :years if fire? ? solution.nil? : simulation.nil?

    nil
  end

  # The plan's years, and for a traditional plan a retirement no later
  # than the end age.
  def years_to_plan?
    plan.years_to_plan?(as_of: as_of) && (fire? || plan.retirement_date.year <= plan.birth_year + plan.end_age)
  end

  def rows
    simulation&.rows || []
  end

  def row_attributes(row)
    { data: { year: row.year, retired: (true if row.year >= simulation.retirement_year) }.compact }
  end

  def row_class(row)
    "bg-warning/10" if row.year == simulation.depletion_year
  end

  # The milestones reached within the plan, by the year they land in.
  def milestones_in(year)
    @milestones_by_year ||= milestones.select(&:year).group_by(&:year)
    @milestones_by_year.fetch(year, [])
  end

  def coast?
    milestones.any? { |milestone| milestone.key == "coast" }
  end

  # A FIRE year only needs the money to last to the end age, counting income
  # such as a pension and spending that stops, so it can come before the
  # portfolio reaches the FI number. Said when it does, so the two figures
  # don't read as a contradiction.
  def fi_before_fi_number?
    fire? && solution.retirement_year.present? &&
      milestones.any? { |milestone| milestone.key == "fi_100" && milestone.year.nil? && !milestone.reached_already }
  end

  def fi_before_fi_number_note
    rate = plan.safe_withdrawal_rate
    "Your FI number is #{helpers.number_with_precision(1 / rate, precision: 1, strip_insignificant_zeros: true)} times a year of spending, the #{helpers.number_to_percentage(rate * 100, precision: 2, strip_insignificant_zeros: true)} rule. Retiring in #{solution.retirement_year} only needs the money to last to #{plan.end_age}, counting income such as a pension, so it can come before you reach that number."
  end

  def milestone_name(milestone)
    MILESTONE_NAMES.fetch(milestone.key.to_sym)
  end

  def milestone_when(milestone)
    if milestone.reached_already
      "Reached"
    elsif milestone.year
      "#{milestone.year}, at #{milestone.age}"
    else
      "Not within the plan"
    end
  end

  def money(amount)
    Money.new(amount, currency).format(precision: 0)
  end

  # The portfolio at each year end, in today's money.
  def chart_series
    Series.from_raw_values(
      rows.map { |row| { date: Date.new(row.year, 12, 31), value: Money.new(row.end_value_real.round(2), currency) } },
      interval: "1 year"
    )
  end
end
