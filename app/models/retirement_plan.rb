# A user's retirement plan: the settings behind the FIRE figures.
#
# Per user, not per family: the figures a plan drives are built from the
# accounts its user can see (see #projection), so a family-level plan would
# project a different set of accounts for each member who opened it.
class RetirementPlan < ApplicationRecord
  belongs_to :user
  has_many :streams, class_name: "RetirementPlan::Stream", dependent: :destroy
  has_many :funding_links, class_name: "RetirementPlan::FundingAccount", dependent: :destroy

  validates :safe_withdrawal_rate, presence: true,
                                   numericality: { greater_than: 0, less_than_or_equal_to: 1 }
  validates :expected_annual_return, presence: true,
                                     numericality: { greater_than: -1, less_than_or_equal_to: 1 }
  # Blank means "derive it from income and expenses", which is a different
  # answer from an explicit zero.
  validates :savings_rate, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 },
                           allow_nil: true
  validate :percent_inputs_are_numbers

  # The year-by-year planner. Mirrors the database checks.
  MODES = %w[traditional fire].freeze
  validates :end_age, numericality: { only_integer: true, greater_than_or_equal_to: 50, less_than_or_equal_to: 120 }
  validates :birth_year, numericality: { only_integer: true, greater_than_or_equal_to: 1900, less_than_or_equal_to: 2100 },
                         allow_nil: true
  validates :inflation_rate, presence: true, numericality: { greater_than: -1, less_than_or_equal_to: 1 }
  validates :mode, inclusion: { in: MODES }

  # Monte Carlo. Mirrors the database checks.
  validates :return_volatility, presence: true, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }
  validates :success_target, presence: true, numericality: { greater_than: 0, less_than_or_equal_to: 1 }

  # The user's saved plan, or an unsaved one carrying the column defaults.
  # Never writes: opening a page must not create a row.
  def self.for(user)
    find_by(user: user) || new(user: user)
  end

  PERCENT_ATTRIBUTES = %i[safe_withdrawal_rate expected_annual_return savings_rate inflation_rate return_volatility success_target].freeze

  # The form speaks in percent; the columns hold fractions. Blank stays blank,
  # which for the savings rate means "derive it". Input that is not a number
  # is refused, not read as zero: "abc".to_d is 0, and an explicit 0% savings
  # rate switches off the derived one. The attribute keeps what it held, and
  # the error sits on the field the user typed into.
  PERCENT_ATTRIBUTES.each do |attribute|
    define_method(:"#{attribute}_percent") do
      value = public_send(attribute)
      value && (value * 100)
    end

    define_method(:"#{attribute}_percent=") do |percent|
      non_numeric_percents.delete(attribute)

      if percent.blank?
        public_send(:"#{attribute}=", nil)
      elsif (parsed = BigDecimal(percent.to_s.strip, exception: false))
        public_send(:"#{attribute}=", parsed / 100)
      else
        non_numeric_percents << attribute
      end
    end
  end

  # The account types whose balance is money the user could live off:
  # cash, and what is invested.
  LIQUID_AND_INVESTMENT_TYPES = %w[Depository Investment].freeze

  # Money moved into an investment account is spending in IncomeStatement
  # while the family counts it so (investment_contributions_as_spending, on by
  # default), which can be right for a budget. For a FIRE plan it is always
  # saving: counted as spending, it would raise the FI number and lower the
  # derived savings rate at once. So the plan leaves it out whatever the
  # family's setting.
  SAVING_KINDS = %w[investment_contribution].freeze

  # Left out of annual income because the plan lists these gifts as streams.
  FAMILY_GIFTS_CATEGORY_NAME = "Family gifts"

  # `as_of` dates the balances and the 12 whole months that living costs, and
  # the spending and income medians behind the savings rate, are read over.
  def projection(as_of:)
    RetirementPlan::Projection.new(
      annual_living_costs: annual_living_costs(as_of),
      annual_expenses: annual_expenses(as_of),
      annual_income: annual_income(as_of),
      current_assets: funding_total(as_of),
      safe_withdrawal_rate: safe_withdrawal_rate,
      savings_rate: savings_rate
    )
  end

  # Only the savings side of #projection: tracked income, spending and the
  # saved rate, without the balances and living costs #projection
  # queries. Its FI number and progress are left empty.
  def savings_projection(as_of:)
    RetirementPlan::Projection.new(annual_living_costs: 0, annual_expenses: annual_expenses(as_of), annual_income: annual_income(as_of),
                                   current_assets: 0, safe_withdrawal_rate: safe_withdrawal_rate, savings_rate: savings_rate)
  end

  def annual_income(as_of)
    family_gifts_category_ids = user.family.categories.where(name: FAMILY_GIFTS_CATEGORY_NAME).pluck(:id)
    monthly = income_statement.net_amounts_by_month(living_costs_period(as_of), excluding_category_ids: family_gifts_category_ids)
      .values.map(&:income).select(&:positive?).sort
    return BigDecimal("0") if monthly.empty?

    (monthly[(monthly.size - 1) / 2] + monthly[monthly.size / 2]) / 2 * 12
  end

  def annual_expenses(as_of)
    actual_expenses(as_of, excluding_kinds: SAVING_KINDS)
  end

  # --- The year-by-year planner ---------------------------------------------

  # The year-by-year projection for a traditional plan, retiring in the
  # #planned_retirement_year (or `retirement_year`, when given). Nil until the plan has
  # a birth year and a retirement date: without them there is no end age and
  # no retirement to plan to. Nil too when retirement falls after the end age,
  # since there is then no retirement inside the plan to fund, and while the
  # plan has no spending from that year on (see #retirement_spending?).
  def simulation(as_of:, retirement_year: planned_retirement_year(as_of: as_of))
    return nil if retirement_year.nil? || !plannable?(as_of)
    return nil if retirement_year > birth_year + end_age
    return nil unless retirement_spending?(as_of: as_of, retirement_year: retirement_year)

    RetirementPlan::Simulation.new(**simulation_inputs(as_of:), retirement_year: retirement_year)
  end

  # The milestones on the path the planner draws: a quarter, a half, three
  # quarters and all of #projection's FI number, and Coast FI measured to the
  # plan's retirement date. The page hands in the simulation it draws, so in
  # FIRE mode they follow the path to the solved retirement year.
  #
  # Coast FI needs the plan's saved retirement date. A FIRE plan that leaves
  # the date blank and relies on the solver gets the four FI milestones and
  # no Coast FI; the page should say why rather than show nothing.
  def milestones(as_of:, simulation: self.simulation(as_of: as_of))
    return [] if simulation.nil? || !plannable?(as_of)

    RetirementPlan::Milestones.new(
      rows: simulation.rows, current_assets: simulation.current_assets,
      fi_number: projection(as_of: as_of).fi_number,
      expected_annual_return: expected_annual_return, inflation_rate: inflation_rate,
      retirement_year: retirement_date&.year, path_retirement_year: simulation.retirement_year,
      first_year: as_of.year, first_year_fraction: simulation.first_year_fraction, birth_year: birth_year
    ).all
  end

  # FIRE mode: the earliest year the money lasts to the end age, among the
  # years that still have spending to fund. Nil while there are no years to
  # plan or no spending in any of them.
  def solve(as_of:)
    return nil unless plannable?(as_of)

    RetirementPlan::Solver.new(**simulation_inputs(as_of:)).call
  end

  # --- Monte Carlo -----------------------------------------------------------

  MONTE_CARLO_PATHS = 5_000

  # Fixed by the plan, so a plan always draws the same paths: the same inputs
  # give the same answer on every visit.
  def monte_carlo_seed
    Zlib.crc32(id.to_s)
  end

  # The run for this plan: retiring in its #planned_retirement_year, or in
  # FIRE mode in the expected-returns year. Nil while the plan cannot be simulated, on the
  # same terms as #simulation: unsaved (the seed is the plan's id), no years
  # to plan, no retirement date, retirement after the end age, or no
  # spending from the retirement year on.
  def monte_carlo(as_of:)
    return nil if new_record? || !plannable?(as_of)

    year = monte_carlo_retirement_year(as_of)
    return nil if year.nil? || year > birth_year + end_age
    return nil unless retirement_spending?(as_of: as_of, retirement_year: year)

    projection = projection(as_of: as_of)
    RetirementPlan::MonteCarlo.new(
      simulation_inputs: simulation_inputs(as_of:), retirement_year: year,
      annual_income: projection.annual_income, savings_rate: projection.effective_savings_rate,
      volatility: return_volatility, seed: monte_carlo_seed, paths: MONTE_CARLO_PATHS
    )
  end

  # The run's answers as plain values, so a caller can cache them. The
  # confident year is a full run for each candidate year and only FIRE mode
  # shows it, so it is searched for only there.
  def monte_carlo_result(as_of:)
    mc = monte_carlo(as_of: as_of)
    return nil if mc.nil?

    {
      as_of: as_of, retirement_year: mc.retirement_year, success_rate: mc.success_rate,
      stress_success_rate: mc.stress_success_rate,
      confident_year: (mc.confident_year(success_target) if mode == "fire"),
      percentiles: mc.percentiles, heatmap: mc.heatmap,
      expected_annual_return: mc.expected_annual_return, savings_rate: mc.savings_rate
    }
  end

  # The accounts a user may fund the plan from: the ones the default funding
  # set draws on. Anything else, a credit card say, has no balance the funding
  # total counts, so linking it would leave the plan with nothing.
  def eligible_funding_accounts
    finance_accounts.where(accountable_type: LIQUID_AND_INVESTMENT_TYPES)
  end

  # Seeds the plan's streams from the user's spending, once. Called
  # by the controller after a save, never on a page view, with the page's
  # reference date. The row lock reloads the plan, so two saves that race
  # here seed once between them. The plan is marked seeded every time, so a
  # seeded stream the user deletes does not come back.
  def seed_streams!(as_of:)
    # with_lock reloads the row; a new record has none, and would either fail
    # on streams.create! or be saved here as a side effect.
    raise ArgumentError, "seed_streams! needs a saved plan" if new_record?

    with_lock do
      next if streams_seeded_on.present?

      seed_living_costs(as_of)
      update!(streams_seeded_on: as_of)
    end
  end

  # Whether a retirement in `retirement_year` has spending to fund: an
  # expense the simulation counts, or a one-off it pays, in a year from then
  # to the end-age year.
  # Without one every withdrawal is zero, so the retirement would last on no
  # money at all, and the page should ask for spending instead.
  def retirement_spending?(as_of:, retirement_year: as_of.year)
    return false if birth_year.nil?

    last = RetirementPlan::Simulation.last_spending_year(simulation_streams, birth_year + end_age, first_year: as_of.year)
    last.present? && last >= retirement_year
  end

  # The year a traditional plan retires in: the year of its retirement date,
  # or the reference year when that date is already past, since the plan
  # runs from the reference year. Nil without a retirement date.
  def planned_retirement_year(as_of:)
    [ retirement_date.year, as_of.year ].max if retirement_date
  end

  # Whether the plan has years to plan: its owner born by the reference year
  # and the end age not yet past.
  def years_to_plan?(as_of:)
    birth_year.present? && birth_year <= as_of.year && birth_year + end_age >= as_of.year
  end

  # The streams as the simulation reads them.
  def simulation_streams
    @simulation_streams ||= streams.map(&:to_simulation_stream)
  end

  private
    def non_numeric_percents
      @non_numeric_percents ||= Set.new
    end

    def percent_inputs_are_numbers
      non_numeric_percents.each { |attribute| errors.add(:"#{attribute}_percent", :not_a_number) }
    end

    # A plan runs from the reference year to the end-age year. With no years
    # to plan an empty table would read as a plan that lasts, and so would a
    # plan with no spending in any of them, which withdraws nothing.
    def plannable?(as_of)
      years_to_plan?(as_of: as_of) && retirement_spending?(as_of: as_of)
    end

    # Called only for a plannable plan, so `solve` always answers. A FIRE
    # plan that never lasts is run retiring in the last year the solver
    # tried, the last with spending to fund.
    def monte_carlo_retirement_year(as_of)
      return planned_retirement_year(as_of: as_of) unless mode == "fire"

      solve(as_of: as_of).retirement_year ||
        RetirementPlan::Simulation.last_spending_year(simulation_streams, birth_year + end_age, first_year: as_of.year)
    end

    # Two spending figures, on purpose. The contribution before retirement is
    # #projection's: income less the median month over the last 12 whole
    # months, without contributions. Spending after it is
    # the streams. The living-costs stream is seeded once from
    # #annual_living_costs, the figure the FI number is built from, but the
    # user can change or delete it and the FI number keeps following the last
    # 12 months' spending. The planner says so beside the streams.
    def simulation_inputs(as_of:)
      {
        as_of: as_of,
        current_assets: funding_total(as_of),
        annual_contribution: projection(as_of: as_of).annual_contribution,
        expected_annual_return: expected_annual_return,
        inflation_rate: inflation_rate,
        streams: RetirementPlan::Simulation.value_streams_on(simulation_streams, as_of: as_of, inflation_rate: inflation_rate),
        birth_year: birth_year,
        end_age: end_age
      }
    end

    def funding_total(as_of)
      @funding_total ||= {}
      @funding_total[as_of] ||= begin
        linked = eligible_funding_accounts.where(id: funding_links.select(:account_id))
        linked.exists? ? asset_total(as_of, linked) : assets_as_of(as_of)
      end
    end

    def seed_living_costs(as_of)
      annual = annual_living_costs(as_of)
      return unless annual.positive?

      streams.create!(kind: "expense", source: "seeded_living_costs", indexed: true, valued_on: as_of,
                      name: "Living costs", annual_amount: annual)
    end

    # The 12 whole months before the reference date's month, for living costs
    # and the savings rate alike. Income is the median of the months in it
    # with income: a month with none is left out, not counted as zero.
    def living_costs_period(as_of)
      month_start = as_of.beginning_of_month
      Period.custom(start_date: month_start - 12.months, end_date: month_start - 1.day)
    end

    def annual_living_costs(as_of)
      actual_expenses(as_of, excluding_kinds: SAVING_KINDS)
    end

    # The year's total, not its median month times 12, which misses bills paid
    # once a year.
    def actual_expenses(as_of, excluding_kinds:)
      income_statement.net_amounts_by_month(living_costs_period(as_of), excluding_kinds: excluding_kinds)
        .values.sum(BigDecimal("0"), &:expenses)
    end

    # The same scope InvestmentStatement#investment_accounts uses.
    def finance_accounts
      user.family.accounts.visible.included_in_reports
    end

    # Account scope passed explicitly, so
    # the figures are this plan's user's whoever happens to be Current.
    def income_statement
      @income_statement ||= IncomeStatement.new(user.family, user: user, accounts: finance_accounts)
    end

    def assets_as_of(as_of)
      @assets_as_of ||= {}
      @assets_as_of[as_of] ||= asset_total(as_of, finance_accounts)
    end

    def asset_total(as_of, accounts)
      latest_balances(as_of, accounts).sum(BigDecimal("0"), &:balance)
    end

    # Each account's latest balance on or before the reference date.
    def latest_balances(as_of, accounts)
      # By id rather than `merge`: the finance scope is DISTINCT, which cannot
      # sit in front of DISTINCT ON.
      Balance
        .where(account_id: accounts.where(accountable_type: LIQUID_AND_INVESTMENT_TYPES).select(:id))
        .where("balances.date <= ?", as_of)
        .select("DISTINCT ON (balances.account_id) balances.account_id, balances.balance")
        .order("balances.account_id, balances.date DESC")
    end
end
