require "digest/md5"

class InvestmentStatement
  include Monetizable

  monetize :total_contributions, :total_dividends, :total_interest, :unrealized_gains

  attr_reader :family, :user, :account_scope

  # `account_ids` narrows every figure to those investment accounts, as the
  # portfolio page's account filter does; nil keeps every account the user
  # counts.
  def initialize(family, user: nil, account_ids: nil)
    @family = family
    @user = user || Current.user
    @account_scope = account_ids&.map(&:to_s)&.sort
  end

  # Get totals for a specific period
  def totals(period: Period.current_month)
    account_ids = investment_account_ids

    result = totals_query(account_ids: account_ids, date_range: period.date_range)

    PeriodTotals.new(
      contributions: Money.new(result[:contributions], family.currency),
      withdrawals: Money.new(result[:withdrawals], family.currency),
      buys: Money.new(result[:buys], family.currency),
      sells: Money.new(result[:sells], family.currency),
      dividends: Money.new(result[:dividends], family.currency),
      interest: Money.new(result[:interest], family.currency),
      trades_count: result[:trades_count],
      currency: family.currency
    )
  end

  # Net contributions (contributions - withdrawals)
  def net_contributions(period: Period.current_month)
    t = totals(period: period)
    cash = t.contributions - t.withdrawals
    journals = Trade.joins(:entry).where(investment_activity_label: Portfolio::FlowClassifier::TRANSFER_LABEL)
      .where(entries: { account_id: investment_account_ids, amount: 0, date: ..period.end_date })
    return cash unless journals.exists?

    # An earlier journal can first acquire a price in this period. The daily
    # returns query handles that carry, in-scope pairs and splits.
    flows = Portfolio::DailyReturns.new(account_ids: investment_account_ids, period: period)
    cash + Money.new(flows.net_security_transfers, family.currency)
  end

  # Total portfolio value across all investment accounts. A balance stored as
  # NULL counts as zero.
  def portfolio_value
    investment_accounts.sum { |a| a.balance || 0 }
  end

  def portfolio_value_money
    Money.new(portfolio_value, family.currency)
  end

  # Total cash in investment accounts
  def cash_balance
    investment_accounts.sum(&:cash_balance)
  end

  def cash_balance_money
    Money.new(cash_balance, family.currency)
  end

  # Total holdings value
  def holdings_value
    portfolio_value - cash_balance
  end

  def holdings_value_money
    Money.new(holdings_value, family.currency)
  end

  # All current holdings across investment accounts.
  #
  # Memoized: top_holdings, allocation, unrealized_gains, unrealized_gains_trend,
  # and day_change each call this, so an unmemoized version ran the same
  # DISTINCT ON query up to 5x per dashboard/report request.
  def current_holdings
    @current_holdings ||= Holding::CurrentForInvestmentAccounts
      .new(investment_account_ids)
      .relation
      .includes(:security, :account)
  end

  # current_holdings as an Array, with the average-cost fallback for every
  # holding that has no stored cost basis computed in one query and handed
  # to the holding (Holding.preload_avg_costs), so the roll-up's trends, the
  # unrealized gains and the holdings table do not run
  # Holding#calculate_avg_cost's two queries per holding. Memoized.
  def holdings_with_avg_costs
    @holdings_with_avg_costs ||= current_holdings.to_a.tap { |holdings| Holding.preload_avg_costs(holdings) }
  end

  # Top investments rolled up by security across accounts, ranked by
  # family-currency value. Weight is a share of the valued portfolio,
  # cash included (see weight_denominator).
  # Presence is gated on holdings, not Account#balance, so a stale zero
  # portfolio_value still surfaces real positions.
  def top_holdings(limit: 5)
    rolled_up = holdings_rolled_up_by_security
    return [] if rolled_up.empty?

    total = weight_denominator(rolled_up.sum { |_, value, _| value })

    # Rank/limit on value first; only then compute cost-basis trends for the
    # rows that will be rendered. The cost basis behind them is preloaded for
    # every holding in one query (holdings_with_avg_costs).
    rolled_up
      .first(limit)
      .map do |security, value, holdings|
        HoldingAllocation.new(
          security: security,
          amount: Money.new(value, family.currency),
          weight: weight_of(value, total),
          trend: combined_holding_trend(priced_holdings(holdings))
        )
      end
  end

  # Portfolio allocation by security (rolled up across accounts), plus one
  # cash row for the part of each account's balance no holding accounts for,
  # so the weights sum to 100 and every security carries the same weight here
  # as in #top_holdings.
  #
  # The cash row is the account cash every grouping files
  # (`account_cash_total`): per account, balance less holdings, positive
  # only. Not Account#cash_balance, which can be stale or default to the whole
  # balance; and not one residual across the portfolio, which would let one
  # account's margin net against another account's cash.
  def allocation
    rolled_up = holdings_rolled_up_by_security
    total = weight_denominator(rolled_up.sum { |_, value, _| value })

    rows = rolled_up.map do |security, value, holdings|
      HoldingAllocation.new(
        security: security,
        amount: Money.new(value, family.currency),
        weight: weight_of(value, total),
        trend: combined_holding_trend(priced_holdings(holdings))
      )
    end

    cash = account_cash_total
    if cash.positive?
      rows << HoldingAllocation.new(
        security: nil,
        amount: Money.new(cash, family.currency),
        weight: weight_of(cash, total),
        trend: nil
      )
    end

    rows
  end

  # Allocation of the portfolio grouped by a classification column of the
  # security, by :account or :kind (cash, standard), or by
  # :security (the #allocation roll-up).
  # Every grouping measures the same portfolio: the holdings plus each
  # account's cash -- its balance less its holdings, positive only
  # (`positive_account_cash`) -- placed where the grouping says cash belongs.
  # So every grouping and every level of the drill-down sums to the same
  # total, and weights sum to 100 within rounding. Segments are sorted largest
  # first.
  ALLOCATION_GROUPINGS = %w[security asset_class asset_sub_class sector region account kind].freeze

  # The bucket a holding falls into when the column it is grouped by is empty.
  # It is a real segment, not a gap, so a portfolio of unclassified securities
  # is told it has nothing classified yet rather than handed an empty list.
  UNCLASSIFIED = "unclassified".freeze

  # Where account cash and cash securities are filed: the asset class and the
  # sub-class a cash balance belongs to. Values from Security::ASSET_CLASSES
  # and Security::ASSET_SUB_CLASSES.
  CASH_ASSET_CLASS = "liquidity".freeze
  CASH_SUB_CLASS = "cash".freeze

  # One level down from a classification segment: asset class -> sub-class ->
  # positions. Security, sector, region, account and kind do not
  # nest, so they return [].
  #
  # `parent` is the asset class the sub-class was reached through. A sub-class
  # name such as `unclassified` repeats across asset classes, so without it the
  # bottom level would list other classes' positions too.
  def allocation_children(by, bucket, parent: nil)
    case by.to_s
    when "asset_class" then allocation_sub_classes_within(bucket)
    when "asset_sub_class" then allocation_holdings_within(:asset_sub_class, bucket, CASH_SUB_CLASS, parent: parent)
    else []
    end
  end

  # Anything that is not another grouping, a missing one included, is the
  # security roll-up, so a grouping name taken from a query string cannot raise
  # and a request without one shows the default.
  def allocation_by(by)
    case by.to_s
    when "account" then allocation_by_account
    when "kind" then allocation_by_kind
    when "asset_class" then allocation_by_classification(:asset_class, cash_bucket: CASH_ASSET_CLASS)
    when "asset_sub_class" then allocation_by_classification(:asset_sub_class, cash_bucket: CASH_SUB_CLASS)
    when "sector" then allocation_by_classification(:sector)
    when "region" then allocation_by_classification(:region)
    else allocation_by_security
    end
  end

  # Every security the family holds as one row, with its positions across
  # accounts, sorted for a holdings table. Built from the preloaded
  # current_holdings (holdings_with_avg_costs) and previous_holdings, so the
  # query count does not grow with the number of holdings.
  #
  # Cost basis and unrealised P&L cover the positions whose Holding#avg_cost
  # is known -- a stored cost basis, or the average of the purchases -- and a
  # row with any position outside them is flagged missing_cost_basis. Weights
  # share top_holdings' denominator.
  #
  # sort: one of HOLDINGS_SORT_KEYS; dir: "asc" or "desc". Each falls back on
  # its own -- an unknown sort to "value", an unknown dir to "desc" -- so the
  # query string cannot raise and a valid half of it is kept.
  HOLDINGS_SORT_KEYS = %w[value weight return day_change name].freeze
  HOLDINGS_SORT_DIRECTIONS = %w[asc desc].freeze

  # The [sort, dir] #holdings_table_rows actually applies, so a caller can
  # show the table's headers the order its rows are in.
  def self.holdings_sort(sort, dir)
    [
      HOLDINGS_SORT_KEYS.include?(sort.to_s) ? sort.to_s : "value",
      HOLDINGS_SORT_DIRECTIONS.include?(dir.to_s) ? dir.to_s : "desc"
    ]
  end

  def holdings_table_rows(sort: "value", dir: "desc")
    rolled_up = holdings_rolled_up_by_security
    return [] if rolled_up.empty?

    total = weight_denominator(rolled_up.sum { |_, value, _| value })

    rows = rolled_up.map do |security, value, positions|
      build_holdings_table_row(security, value, positions, total)
    end

    sort_holdings_table_rows(rows, sort: sort, dir: dir)
  end

  STALE_PRICE_AFTER_DAYS = 5
  DATA_QUALITY_KINDS = %i[missing_cost_basis stale_price provider negative_position].freeze
  DataQualityIssue = Data.define(:kind, :holding, :security, :detail, :account)

  # Holdings the user should look at before trusting the figures: no cost
  # basis anywhere (Holding#avg_cost is nil: nothing stored and nothing the
  # trades can compute, by the same rules the holdings tab applies), a
  # provider that is not healthy, or, where the provider is healthy, a last
  # quote dated more than STALE_PRICE_AFTER_DAYS before as_of or none on or
  # before it. A quote is a non-zero price row, or the price a provider
  # wrote on a holding it synced. Cash securities are never flagged. Issues
  # sort by kind, ticker, security and account, so ties keep their order
  # between requests. The cost bases come from the batched preload and the
  # quote dates from two queries, so the list is bounded regardless of the
  # number of holdings. A position that went below zero on any day
  # (Account#negative_positions, the account page's warning) is flagged even
  # once it recovered, so it reads a few queries per investment account.
  # `as_of` is the price cut-off only; the holdings are today's.
  def data_quality_issues(as_of: Date.current)
    as_of = as_of.to_date
    holdings = holdings_with_avg_costs

    issues = []

    investment_accounts.each do |account|
      account.negative_positions.each do |position|
        issues << DataQualityIssue.new(kind: :negative_position, holding: nil, security: position.security, detail: position, account: account)
      end
    end

    holdings.each do |holding|
      next if holding.security.cash?

      if holding.avg_cost.nil?
        issues << DataQualityIssue.new(kind: :missing_cost_basis, holding: holding, security: holding.security, detail: nil, account: holding.account)
      end
    end

    holdings.map(&:security).uniq.each do |security|
      next if security.cash?

      status = security.provider_status
      if status != :ok
        issues << DataQualityIssue.new(kind: :provider, holding: nil, security: security, detail: status, account: nil)
        next
      end

      latest = latest_quote_dates(as_of)[security.id]
      if latest.nil? || latest < as_of - STALE_PRICE_AFTER_DAYS
        issues << DataQualityIssue.new(kind: :stale_price, holding: nil, security: security, detail: latest, account: nil)
      end
    end

    issues.sort_by do |issue|
      [ DATA_QUALITY_KINDS.index(issue.kind), issue.security.ticker.to_s, issue.security.id.to_s, issue.account&.id.to_s,
        issue.holding&.id.to_s ]
    end
  end

  # Unrealized gains across all holdings, summed in family currency
  def unrealized_gains
    holdings_with_avg_costs.sum do |holding|
      trend = holding.trend
      trend ? trend.value.amount : 0
    end
  end

  # Total contributions (all time) - returns numeric for monetize
  def total_contributions
    all_time_totals.contributions&.amount || 0
  end

  # Total dividends (all time) - returns numeric for monetize
  def total_dividends
    all_time_totals.dividends&.amount || 0
  end

  # Total interest (all time) - returns numeric for monetize
  def total_interest
    all_time_totals.interest&.amount || 0
  end

  def unrealized_gains_trend
    holdings = holdings_with_avg_costs
    return nil if holdings.empty?

    holdings_with_cost_basis = holdings.select(&:avg_cost)
    return nil if holdings_with_cost_basis.empty?

    current = holdings_with_cost_basis.sum(&:amount)
    previous = holdings_with_cost_basis.sum { |h| h.qty * h.avg_cost.amount }

    Trend.new(
      current: Money.new(current, family.currency),
      previous: Money.new(previous, family.currency)
    )
  end

  # How many holdings #unrealized_gains_trend leaves out for want of a cost
  # basis, by the rule #data_quality_issues flags them with.
  def unrealized_missing_cost_basis_count
    holdings_with_avg_costs.count { |holding| !holding.security.cash? && holding.avg_cost.nil? }
  end

  # How many investment accounts #period_return_trend leaves out of the
  # period because what a first row opened holding is unknown: a journal out
  # with nothing to price it that day.
  def period_return_unpriced_count(period: Period.current_month)
    period_return_unpriced_journal_account_ids(period).length
  end

  # An account whose opening is unknown is left out of both legs, so the start
  # value and the flows cover the same accounts. #period_return_unpriced_count
  # says how many were left out, so a caller can show the figure as partial.
  def period_return_trend(period: Period.current_month)
    currency = family.currency
    account_ids = investment_account_ids - period_return_unpriced_journal_account_ids(period)
    return nil if account_ids.empty?

    # An account's first-ever row that opens with nothing in
    # start_non_cash_balance books the positions it held at the open as
    # net_market_flows. They arrived, so only the gain on the units traded that
    # day counts: those units at the day's price, less what the day's buys and
    # sales moved (see openings_by_date in Portfolio::DailyReturns), priced as
    # #period_return_opening_trades_sql prices them.
    absolute_return = ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array([
        <<~SQL.squish,
          SELECT COALESCE(SUM(
            CASE WHEN opening.first_row
                 THEN COALESCE(traded.value, 0) - (b.non_cash_inflows - b.non_cash_outflows)
                 ELSE b.net_market_flows
            END), 0)
          FROM balances b
          JOIN accounts a ON a.id = b.account_id
          CROSS JOIN LATERAL (
            SELECT #{period_return_first_row_sql} AS first_row
          ) opening
          LEFT JOIN (
            SELECT ot.account_id, ot.date, SUM(ot.value) AS value
            FROM (#{period_return_opening_trades_sql}) ot
            GROUP BY ot.account_id, ot.date
          ) traded ON traded.account_id = b.account_id AND traded.date = b.date
          WHERE a.id IN (:account_ids)
            AND a.family_id = :family_id
            AND a.status IN ('draft', 'active')
            AND b.date BETWEEN :start_date AND :end_date
        SQL
        {
          account_ids: account_ids,
          family_id: family.id,
          start_date: period.date_range.begin,
          end_date: period.date_range.end
        }
      ])
    ).to_d

    period_start = period.date_range.begin

    # Single query for all accounts' most recent pre-period balance (strict < to avoid
    # double-counting the first day's net_market_flows in both the denominator and absolute_return).
    start_value = ActiveRecord::Base.connection.select_value(
      ActiveRecord::Base.sanitize_sql_array([
        <<~SQL.squish,
          SELECT COALESCE(SUM(b.end_balance), 0)
          FROM accounts a
          INNER JOIN balances b ON b.account_id = a.id
          INNER JOIN (
            SELECT b2.account_id, MAX(b2.date) AS max_date
            FROM balances b2
            WHERE b2.account_id IN (:account_ids)
              AND b2.date < :period_start
            GROUP BY b2.account_id
          ) latest ON latest.account_id = b.account_id AND b.date = latest.max_date
          WHERE a.id IN (:account_ids)
            AND a.family_id = :family_id
            AND a.status IN ('draft', 'active')
        SQL
        { account_ids: account_ids, period_start: period_start, family_id: family.id }
      ])
    ).to_d

    return nil if start_value.zero?

    Trend.new(
      current: Money.new(start_value + absolute_return, currency),
      previous: Money.new(start_value, currency)
    )
  end

  # Portfolio value (cash + holdings) over the period, in family currency.
  #
  # Charted from the *historical* account scope, so a disabled broker keeps its
  # history up to its cut-off date. The last point therefore diverges from
  # #portfolio_value (visible accounts only) whenever a disabled account still
  # carries a non-zero balance. See HistoricalScope for the rationale.
  def value_series(period: Period.last_30_days, require_valued_balance: false)
    if require_valued_balance
      fetch_series(:valued_balance, period) { |builder| builder.balance_series(require_valued_balance: true) }
    else
      fetch_series(:value, period) { |builder| builder.balance_series }
    end
  end

  # Holdings-only value (portfolio value minus cash) over the period.
  def holdings_value_series(period: Period.last_30_days)
    fetch_series(:holdings_value, period) { |builder| builder.holdings_balance_series }
  end

  # Unrealized gains (market value minus cost basis) over the period.
  def gains_series(period: Period.last_30_days)
    fetch_series(:gains, period) { |builder| builder.gains_series }
  end

  def historical_scope
    @historical_scope ||= HistoricalScope.new(family, user: user, account_ids: account_scope)
  end

  # The snapshot before each current holding, keyed by the current holding's
  # id: the latest row for the same account and security dated
  # before the current row, which is what Holding#day_change compares
  # against. One query for every holding rather than one per holding, so a
  # page that lists every position does not issue a query per row. Memoized
  # like current_holdings.
  def previous_holdings
    @previous_holdings ||= begin
      current_ids = current_holdings.map(&:id)

      if current_ids.any?
        Holding.find_by_sql([ <<~SQL.squish, { current_ids: current_ids } ]).index_by(&:current_holding_id)
          SELECT prior.*, current_holdings.id AS current_holding_id
          FROM holdings current_holdings
          JOIN LATERAL (
            SELECT holdings.*
            FROM holdings
            WHERE holdings.account_id = current_holdings.account_id
              AND holdings.security_id = current_holdings.security_id
              AND holdings.date < current_holdings.date
            ORDER BY holdings.date DESC
            LIMIT 1
          ) prior ON TRUE
          WHERE current_holdings.id IN (:current_ids)
        SQL
      else
        {}
      end
    end
  end

  # Day change for one current holding against its previous snapshot, in the
  # holding's currency, or nil without a prior snapshot. Same result as
  # Holding#day_change, without its per-holding query.
  def holding_day_change(holding)
    return nil unless holding.amount_money

    previous = previous_holdings[holding.id]
    return nil unless previous&.amount_money

    Trend.new(current: holding.amount_money, previous: previous.amount_money)
  end

  # Day change across portfolio, summed in family currency
  def day_change
    changes = day_change_legs

    return nil if changes.empty?

    Trend.new(
      current: Money.new(changes.sum { |c, _| c }, family.currency),
      previous: Money.new(changes.sum { |_, p| p }, family.currency)
    )
  end

  # [covered, total]: how many current holdings #day_change sums, against how
  # many there are. A holding without an amount or a previous snapshot
  # is left out of it.
  def day_change_coverage
    [ day_change_legs.size, current_holdings.to_a.size ]
  end

  # Time- and money-weighted returns, volatility, drawdown and the drivers
  # breakdown for the family's investment accounts over `period`.
  #
  # The engine is read-only and cached, so it is safe from a GET.
  #
  # ACCOUNT SCOPE. The *historical* scope, matching #value_series and the
  # net-worth series: a closed or disabled account keeps its history up to its
  # cut-off date instead of vanishing from the return. Returns and the value
  # chart are measured over the same accounts -- the alternative let a family
  # that closed a large account see a return history contradicting its own
  # chart.
  #
  # `active_until_dates` is what carries the cut-off: Portfolio::DailyReturns
  # stops counting an account's balances and flows after its date, so the
  # account contributes the days it was real and nothing after.
  #
  # The default period is the family's month, which starts on its custom
  # month-start day when it has one (`Period.current_month_for`), as the
  # period picker's default does.
  def performance(period: Period.current_month_for(family))
    Portfolio::Performance.new(
      family: family,
      account_ids: historical_scope.account_ids,
      period: period,
      user: user,
      active_until_dates: historical_scope.active_until_dates
    )
  end

  # What return method each account's data can support, keyed by account id.
  # Callers must not quote a figure an account's scope does not support.
  #
  # Same historical scope as #performance, and for the same reason: an account
  # whose history is inside the aggregate return must have a scope a reader can
  # look up, or the per-account breakdown silently omits a contributor to the
  # total it sits beside.
  def return_scopes(period: Period.current_month_for(family))
    Portfolio::ReturnScope.resolve_all(
      accounts: historical_scope.accounts, period: period,
      active_until_dates: historical_scope.active_until_dates
    )
  end

  # Realised profit and loss over the period, by the month it was crystallised.
  #
  # Same historical scope, and for the same reason #performance gives: a
  # realised-P&L timeline printed beside a return figure must be measured over
  # the same accounts, or the two quietly describe different portfolios.
  def realized_gains(period: Period.current_month_for(family))
    Portfolio::RealizedGains.new(
      accounts: historical_scope.accounts,
      period: period,
      active_until_dates: historical_scope.active_until_dates
    )
  end

  # Investment accounts
  def investment_accounts
    @investment_accounts ||= account_scope ? all_investment_accounts.where(id: account_scope) : all_investment_accounts
  end

  private
    # Two layers of caching, mirroring BalanceSheet::NetWorthSeriesBuilder:
    # Rails.cache across requests, plus a per-instance memo so a single
    # dashboard render that asks for the same series twice runs one query.
    #
    # Every series is trimmed to the first date any linked account in the
    # scope has history for: the balance rows before a broker's first snapshot
    # are zeros, and charting them shows a portfolio that appears from nothing
    # on the day the connection was made. The earliest start, not the common
    # one, so linking a new broker does not erase the history of an older
    # one, open or closed. A period that ends before that start has nothing
    # to chart, and its series is empty.
    def fetch_series(kind, period)
      @series_cache ||= {}
      @series_cache[[ kind, period.start_date, period.end_date ]] ||= Rails.cache.fetch(series_cache_key(kind, period)) do
        series = yield(series_builder(period))
        trimmed = Balance::LinkedInvestmentSeriesNormalizer.trim_to_supported_history(
          series,
          account_ids: historical_scope.account_ids,
          history_start: series_history_start
        )
        trimmed.equal?(series) && before_supported_history?(series) ? empty_series(series) : trimmed
      end
    end

    # The trim hands a series back untrimmed when none of its points reach the
    # supported start, as well as when it starts on or after it.
    def before_supported_history?(series)
      return false if series.values.empty?

      start_date = Balance::LinkedInvestmentSeriesNormalizer.supported_history_start_for(historical_scope.account_ids, series_history_start)
      start_date.present? && series.values.last.date < start_date
    end

    def empty_series(series)
      Series.new(
        start_date: series.start_date,
        end_date: series.end_date,
        interval: series.interval,
        values: [],
        favorable_direction: series.favorable_direction
      )
    end

    # The trim fetch_series applies, read by its cache key too, so a series
    # cached under one trim is never served under another.
    def series_history_start
      :earliest
    end

    def series_builder(period)
      Balance::ChartSeriesBuilder.new(
        account_ids: historical_scope.account_ids,
        account_active_until_dates: historical_scope.active_until_dates,
        currency: family.currency,
        period: period,
        favorable_direction: "up"
      )
    end

    # Beyond the family key (sync time and accounts.updated_at), the key
    # carries a version for each table the series reads that can change
    # without a sync or an account write:
    #
    # - shares (every kind): revoking a share deletes a row, which changes
    #   neither maximum(:updated_at) nor accounts.updated_at, and a key built
    #   from those alone would keep serving a series that still counts the
    #   revoked account.
    # - holdings (every kind): the gains series reads holdings.cost_basis,
    #   which a manual cost-basis edit, an unlock or a security remap
    #   rewrites in place. Every series is also trimmed to the supported
    #   history start, which provider holdings' dates and securities
    #   decide, so deleting or remapping a holding can move the value and
    #   holdings-value charts' first date without a sync.
    # - the history trim (every kind): it decides the series' first point, and
    #   nothing else in the key moves when only the trim does.
    # - the date format (every kind): a cached series holds its
    #   formatted date strings.
    #
    # The family currency and the accounts' status version come from
    # family.build_cache_key.
    def series_cache_key(kind, period)
      key = [
        "investment_statement_#{kind}_series",
        # "own-history" marks the trim that keeps the history of an account
        # with no provider history (manual, or valuations only), so a series
        # cached under a trim that cut it is not served again. "empty-before"
        # marks the empty series for a period before any history, which was
        # cached as zeros. "user-activity" marks the trim that keeps the
        # entries a user imported or entered before the provider's history.
        "start-#{series_history_start}-own-history-empty-before-user-activity",
        ("accounts-#{Digest::MD5.hexdigest(account_scope.join(","))}" if account_scope),
        user&.id,
        family.date_format,
        holdings_version,
        period.start_date,
        period.end_date
      ].compact.join("_")

      family.build_cache_key(key, invalidate_on_data_updates: true)
    end

    # Count plus latest timestamp over the holdings the series can read, so a
    # cost-basis edit, unlock or remap (rows rewritten in place) and a
    # deletion (a row gone, timestamps unchanged) each move every series key.
    def holdings_version
      @holdings_version ||= begin
        # The provider-linked count covers an unlink, which clears
        # account_provider_id with update_all and leaves updated_at alone,
        # yet moves the supported-history trim that reads that column.
        count, linked, latest = Holding.where(account_id: historical_scope.account_ids)
          .pick(Arel.sql("COUNT(*), COUNT(account_provider_id), MAX(updated_at)"))
        "#{count}-#{linked}-#{latest&.to_f || 0}"
      end
    end

    # Positions with a positive amount. A zero amount is more often a missing
    # price than a worthless holding, so it is kept out of returns.
    def priced_holdings(holdings)
      holdings.select { |holding| holding.amount.positive? }
    end

    # Each current holding's day change legs in family currency, for the
    # holdings that have a previous snapshot. Memoized.
    def day_change_legs
      @day_change_legs ||= current_holdings.to_a.filter_map do |h|
        t = holding_day_change(h)
        next nil unless t
        [
          t.current.amount,
          t.previous.amount
        ]
      end
    end

    def all_time_totals
      @all_time_totals ||= totals(period: Period.all_time)
    end

    PeriodTotals = Data.define(:contributions, :withdrawals, :buys, :sells, :dividends, :interest, :trades_count, :currency) do
      def net_flow
        contributions - withdrawals
      end

      def total_income
        dividends + interest
      end
    end

    # `security` is nil only for the cash row #allocation appends.
    HoldingAllocation = Data.define(:security, :amount, :weight, :trend) do
      def cash? = security.nil?
      def ticker = cash? ? CASH_TICKER : security.ticker
      def name = cash? ? "Cash" : (security.name.presence || ticker)
      def amount_money = amount
    end

    CASH_TICKER = "CASH".freeze

    AllocationSegment = Data.define(:id, :name, :amount, :weight)

    # Each account's holdings plus its cash, by the rule every other grouping
    # files cash by. Not Account#balance: an account below its holdings (margin,
    # or a stale zero balance) would otherwise show less than it holds, or drop
    # out of the grouping altogether.
    # The #allocation rows as segments, without the per-security trend a
    # segment does not carry. build_segments' total is the valued holdings
    # plus account_cash_total, which is weight_denominator, so each weight
    # matches #allocation's.
    def allocation_by_security
      segments = holdings_rolled_up_by_security.map do |security, value, _holdings|
        [ security.id, security.name.presence || security.ticker, value ]
      end
      segments << [ "cash", "Cash", account_cash_total ]
      build_segments(segments)
    end

    def allocation_by_account
      cash = positive_account_cash.to_h { |account, value| [ account.id, value ] }
      segments = investment_accounts.map do |account|
        [ account.id, account.name, account_holdings_totals[account.id] + cash.fetch(account.id, 0) ]
      end
      build_segments(segments)
    end

    # Value by what kind of instrument each holding is -- cash or a
    # standard security -- from the security's own flags, with each account's
    # cash (`positive_account_cash`) under cash.
    def allocation_by_kind
      grouped = Hash.new(0)
      allocatable_holdings.each do |holding|
        kind = holding.security.cash? ? "cash" : "standard"
        grouped[kind] += holding.amount
      end
      grouped["cash"] += account_cash_total if account_cash_total.positive?
      build_segments(grouped.map { |kind, value| [ kind, kind, value ] })
    end

    # One shape for all four classification groupings: read the column off the
    # security, fall back to UNCLASSIFIED, and place each account's cash
    # (`positive_account_cash`) where that grouping says it belongs.
    #
    # `cash_bucket` is the argument that matters. Cash is not a holding -- it
    # sits on the account -- so every grouping has to say where it goes, and
    # the honest answer differs. A cash balance IS liquidity, and IS cash as a
    # sub-class. It has no sector and no region, so for those it falls to
    # UNCLASSIFIED rather than being invented into someone's slice.
    def allocation_by_classification(column, cash_bucket: nil)
      grouped = Hash.new(0)

      allocatable_holdings.each do |holding|
        value = holding.amount
        grouped[classification_bucket(holding.security, column, cash_bucket)] += value
      end

      grouped[cash_bucket || UNCLASSIFIED] += account_cash_total if account_cash_total.positive?

      build_segments(grouped.map { |bucket, value| [ bucket, bucket, value ] })
    end

    # Sub-classes inside one asset class. Cash is carried here too: it belongs
    # to `liquidity`/`cash`, so expanding Liquidity has to show it rather than
    # an empty list that contradicts the parent row's amount.
    def allocation_sub_classes_within(asset_class)
      grouped = Hash.new(0)

      holdings_classified_as(:asset_class, asset_class, CASH_ASSET_CLASS).each do |holding|
        bucket = classification_bucket(holding.security, :asset_sub_class, CASH_SUB_CLASS)
        grouped[bucket] += holding.amount
      end

      grouped[CASH_SUB_CLASS] += account_cash_total if asset_class == CASH_ASSET_CLASS && account_cash_total.positive?

      build_segments(grouped.map { |bucket, value| [ bucket, bucket, value ] })
    end

    # The bottom of the ladder. Named by security so the row reads as a position
    # rather than as another bucket.
    #
    # It lists one row per security, summed in the family currency, and adds the
    # account cash the parent counts (`account_cash_rows`), so at every level a
    # bucket's positions sum to the bucket.
    def allocation_holdings_within(column, bucket, cash_bucket = nil, parent: nil)
      cash_rows = account_cash_rows(bucket, cash_bucket, parent)

      # One row per security: `current_holdings` has a row per account, so a
      # security held in several accounts is summed here.
      grouped = Hash.new(0)
      names = {}
      holdings_classified_as(column, bucket, cash_bucket, parent: parent).each do |holding|
        grouped[holding.security_id] += holding.amount
        names[holding.security_id] ||= holding.security.name.presence || holding.security.ticker
      end
      build_segments(grouped.map { |id, value| [ id, names[id], value ] } + cash_rows)
    end

    # Account cash as a position of the cash bucket: ONE row, the sum over
    # accounts of each account's cash (balance less holdings) in the family
    # currency where it is positive -- the rule `allocation_sub_classes_within` and
    # `allocation_by_classification` count it by. It belongs to Liquidity/Cash
    # only, so any other bucket, or a cash sub-class reached from another asset
    # class, gets none.
    def account_cash_rows(bucket, cash_bucket, parent)
      return [] unless cash_bucket.present? && bucket == cash_bucket
      return [] unless parent.nil? || parent == CASH_ASSET_CLASS

      [ [ "cash", "Cash", account_cash_total ] ]
    end

    # Each investment account with cash, and that cash in the family currency.
    # An account's cash is its balance less its allocatable holdings, kept only where positive. Every
    # allocation grouping and level counts account cash through this one rule,
    # so a parent bucket and the positions below it cannot disagree about it,
    # and no grouping counts a balance another grouping drops.
    #
    # Not Account#cash_balance. It can be absent (a manual or never-synced
    # account), or default to the whole balance when a provider sends no cash
    # figure (`Account::ProviderImportAdapter#update_balance`), which would
    # count the holdings twice. `Balance::BaseCalculator` derives an
    # investment account's cash the same way, so on synced data the two agree.
    # Per account, so one account's margin cannot net against another's cash.
    #
    def positive_account_cash
      @positive_account_cash ||= investment_accounts.filter_map do |account|
        cash = account.balance.to_d - account_holdings_totals[account.id]
        [ account, cash ] if cash.positive?
      end
    end

    # Each account's allocatable holdings in the family currency, by account id.
    def account_holdings_totals
      @account_holdings_totals ||= allocatable_holdings.each_with_object(Hash.new(0)) do |holding, totals|
        totals[holding.account_id] += holding.amount
      end
    end

    def account_cash_total
      positive_account_cash.sum { |_, value| value }
    end

    # One rule for which bucket a holding falls in, shared by the grouping, the
    # drill-down and the filter, so the three cannot disagree.
    #
    # A cash security is answered from `cash?` rather than from its columns,
    # because its `asset_class` may be nil.
    def classification_bucket(security, column, cash_bucket)
      return cash_bucket if security.cash? && cash_bucket.present?

      security.public_send(column).presence || UNCLASSIFIED
    end

    # The allocatable holdings filed under `bucket` for `column`, which is what
    # the bottom level lists. `parent`, when given, also requires the holding's
    # asset class to match, because a sub-class name such as `unclassified`
    # repeats across asset classes (see `allocation_children`).
    def holdings_classified_as(column, bucket, cash_bucket = nil, parent: nil)
      allocatable_holdings.select do |holding|
        classification_bucket(holding.security, column, cash_bucket) == bucket &&
          (parent.nil? || classification_bucket(holding.security, :asset_class, CASH_ASSET_CLASS) == parent)
      end
    end

    # The allocation ladder's holdings, filtered row by row: a negative amount
    # is corrupt data (`Holding::Materializer` writes through `upsert_all`,
    # skipping validation). It is applied before anything sums, so a
    # level above cannot net a negative row that the bottom level then drops.
    def allocatable_holdings
      @allocatable_holdings ||= current_holdings.select do |holding|
        holding.amount.positive?
      end
    end

    def build_segments(rows)
      rows = rows.reject { |_, _, value| value.nil? || value <= 0 }
      total = rows.sum { |_, _, value| value }
      return [] if total.zero?

      rows
        .sort_by { |_, _, value| -value }
        .map do |id, name, value|
          AllocationSegment.new(id: id.to_s, name: name, amount: Money.new(value, family.currency), weight: (value / total * 100).round(2))
        end
    end

    # One row of #holdings_table_rows: a security rolled up across the
    # accounts that hold it, in family currency.
    HoldingsTableRow = Data.define(
      :security, :positions, :accounts_count, :qty, :avg_cost, :amount, :weight,
      :unrealized, :day_change, :day_change_positions, :priced_positions, :missing_cost_basis
    ) do
      def ticker = security.ticker
      # The Day change sums the priced positions (priced_holdings) with a
      # previous snapshot; it is partial when that is fewer than all of them.
      def day_change_partial? = day_change.present? && day_change_positions < priced_positions
      def name = security.name.presence || ticker
      def amount_money = amount
    end

    # Builds one rolled-up row of the holdings table for `security`: the summed
    # quantity across `positions`, its average cost and unrealised return over
    # the positions whose basis is known, and its weight against the caller's
    # `total` -- which is chosen by #weight_denominator, not here.
    def build_holdings_table_row(security, value, positions, total)
      positions = positions.sort_by { |holding| [ -holding.amount, holding.id.to_s ] }
      qty = positions.sum(&:qty)

      # Same rule as combined_holding_trend: the return covers the positions
      # whose cost basis is known, and a position is known when
      # Holding#avg_cost answers -- which includes the trade-history fallback,
      # preloaded for every holding by holdings_with_avg_costs. Reading
      # `cost_basis` directly instead would hide a return on this table that
      # top_holdings counts for the same security.
      based = positions.select(&:avg_cost)
      missing_cost_basis = based.size < positions.size
      # The return covers the priced positions (priced_holdings) with a known
      # cost; the rest have no price.
      known = priced_holdings(based)

      unrealized = nil
      if known.any?
        cost = known.sum { |holding| holding.qty * holding.avg_cost.amount }
        known_value = known.sum { |holding| holding.amount }
        unrealized = Trend.new(current: Money.new(known_value, family.currency), previous: Money.new(cost, family.currency))
      end

      priced = priced_holdings(positions)
      day_changes = priced.filter_map do |holding|
        trend = holding_day_change(holding)
        next unless trend
        [ trend.current.amount, trend.previous.amount ]
      end
      day_change = if day_changes.any?
        Trend.new(
          current: Money.new(day_changes.sum(&:first), family.currency),
          previous: Money.new(day_changes.sum(&:last), family.currency)
        )
      end

      HoldingsTableRow.new(
        security: security,
        positions: positions,
        accounts_count: positions.map(&:account_id).uniq.size,
        qty: qty,
        avg_cost: average_cost(based),
        amount: Money.new(value, family.currency),
        weight: weight_of(value, total),
        unrealized: unrealized,
        day_change: day_change,
        day_change_positions: day_changes.size,
        priced_positions: priced.size,
        missing_cost_basis: missing_cost_basis
      )
    end

    # The average cost per unit over every position with a known cost, so it
    # reconciles with the row's quantity when no basis is missing.
    def average_cost(based)
      qty = based.sum(&:qty)
      return unless qty.positive?

      Money.new(based.sum { |holding| holding.qty * holding.avg_cost.amount } / qty, family.currency)
    end

    def sort_holdings_table_rows(rows, sort:, dir:)
      sort, dir = self.class.holdings_sort(sort, dir)

      # Rows without the sorted figure go last whichever direction is asked.
      # Ties break by name, then security id, in both directions, so rows with
      # the same figure keep their order between requests.
      present, absent = rows.partition { |row| sort_key_present?(row, sort) }
      # Each row's keys are computed once, not once per comparison.
      keyed = present.map { |row| [ row, sort_value(row, sort), tiebreak(row) ] }
      present = keyed.sort do |(_, a_value, a_tie), (_, b_value, b_tie)|
        order = a_value <=> b_value
        order = -order if dir == "desc"
        order.nonzero? || (a_tie <=> b_tie)
      end.map(&:first)
      present + absent.sort_by { |row| tiebreak(row) }
    end

    def tiebreak(row)
      [ NameSortKey.for(row.name), row.security.id.to_s ]
    end

    def sort_value(row, sort)
      case sort
      when "value" then row.amount.amount
      # Weight is value over one total, rounded for display, so value orders
      # it without the rounding's ties.
      when "weight" then row.amount.amount
      when "return" then row.unrealized.value.amount
      when "day_change" then row.day_change.value.amount
      when "name" then NameSortKey.for(row.name)
      end
    end

    def sort_key_present?(row, sort)
      case sort
      when "value" then row.amount.present?
      when "weight" then row.weight.present?
      when "return" then row.unrealized.present?
      when "day_change" then row.day_change.present?
      else true
      end
    end

    # Groups current holdings by security and sums family-currency value.
    # Returns [[security, value, holdings], ...] sorted by value descending.
    # Callers that need return trends should call combined_holding_trend only
    # for rows they will render (e.g. after top_holdings applies its limit).
    # Shared by top_holdings and allocation so one security cannot report two
    # different percentages.
    #
    # The denominator is the holdings total plus the account cash every grouping files -- the
    # total each allocation grouping sums to -- rather
    # than portfolio_value: Account#balance can lag the holdings (a stale zero)
    # or fall below them (margin, an unsettled buy) and push a weight past
    # 100%. Account cash is positive only, so the denominator is never below
    # the holdings. It equals portfolio_value unless an account's balance is
    # below its holdings.
    def weight_denominator(holdings_total)
      holdings_total + account_cash_total
    end

    # nil when there is nothing to weigh it against.
    def weight_of(value, total)
      (value / total * 100).round(2) if total.positive?
    end

    # Memoized: top_holdings, allocation and holdings_table_rows all start
    # here, and the grouping need only run once per instance.
    def holdings_rolled_up_by_security
      @holdings_rolled_up_by_security ||= holdings_with_avg_costs
        .group_by(&:security_id)
        .filter_map do |_security_id, holdings|
          # Filter row by row rather than on the netted total. current_holdings
          # is DISTINCT ON (account_id, security_id), so one security held in two
          # accounts yields two rows; a negative row in one would otherwise net
          # against the good row in the other and understate the position.
          kept_holdings = holdings.reject { |holding| holding.amount.negative? }
          next if kept_holdings.empty?

          security = kept_holdings.first.security
          value = kept_holdings.sum(&:amount)

          # kept_holdings, not holdings, so the trend excludes the bad row too.
          [ security, value, kept_holdings ]
        end
        .sort_by { |_, value, _| -value }
    end

    # Latest price date per held security on or before as_of, so a price
    # recorded after as_of cannot make a past check look fresh.
    # The last quote on or before `as_of` per held security: a real price row
    # (not a carried-forward or provisional row, nor a zero placeholder, which
    # the price importer skips too), or the date of a holding a provider
    # synced with its own price, whichever is later.
    def latest_quote_dates(as_of)
      @latest_quote_dates ||= {}
      @latest_quote_dates[as_of] ||= read_latest_quote_dates(as_of)
    end

    def read_latest_quote_dates(as_of)
      security_ids = current_holdings.map(&:security_id).uniq
      priced = Security::Price
        .where(security_id: security_ids)
        .where(date: ..as_of, carried_forward: false, provisional: false)
        .where("price > 0")
        .group(:security_id)
        .maximum(:date)
      return priced if current_holdings.none?(&:account_provider_id)

      synced = Holding
        .where(security_id: security_ids, account_id: current_holdings.map(&:account_id).uniq)
        .where.not(account_provider_id: nil)
        .where(date: ..as_of)
        .where("price > 0")
        .group(:security_id)
        .maximum(:date)
      priced.merge(synced) { |_id, price_date, holding_date| [ price_date, holding_date ].max }
    end

    def combined_holding_trend(holdings)
      currents = []
      previouses = []

      holdings.each do |holding|
        trend = holding.trend
        next unless trend

        currents << trend.current.amount
        previouses << trend.previous.amount
      end

      return nil if currents.empty?

      Trend.new(
        current: Money.new(currents.sum, family.currency),
        previous: Money.new(previouses.sum, family.currency)
      )
    end

    def investment_account_ids
      @investment_account_ids ||= investment_accounts.pluck(:id)
    end

    # Accounts whose first row journals units out with nothing to price them
    # that day (`unpriced_journal`, #period_return_opening_trades_sql):
    # those units count in what the day moved at no value, so what the row
    # opened holding is short of them.
    def period_return_unpriced_journal_account_ids(period)
      @period_return_unpriced_journal_account_ids ||= {}
      @period_return_unpriced_journal_account_ids[period.date_range] ||= ActiveRecord::Base.connection.select_values(
        ActiveRecord::Base.sanitize_sql_array([
          <<~SQL.squish,
            SELECT DISTINCT ot.account_id
            FROM (#{period_return_opening_trades_sql}) ot
            WHERE ot.unpriced_journal
          SQL
          { account_ids: investment_account_ids, start_date: period.date_range.begin, end_date: period.date_range.end }
        ])
      )
    end

    # An account's first-ever row, opening with nothing in
    # start_non_cash_balance, for `b` joined to its account `a`.
    def period_return_first_row_sql
      <<~SQL.squish
        b.start_non_cash_balance = 0
          AND NOT EXISTS (
            SELECT 1 FROM balances b0
            WHERE b0.account_id = b.account_id
              AND b0.date < b.date
          )
      SQL
    end

    # The trades on each such row in the period, each with its units at the
    # day's price: the holdings row's, or, for a sale of a security with no holdings row that day
    # (its sales emptied the position), its share of the units that day's
    # trades in the security sold on net, at the sale's own price. A buy with no holdings row is not valued itself, only
    # offsets that day's sales of the same security. `unpriced_journal` marks
    # a journal out with nothing to price it that day (no holdings row and no
    # price on the trade, or a row at 0), whose units are valued at nothing (see
    # #period_return_unpriced_journal_account_ids). Binds :account_ids,
    # :start_date and :end_date.
    def period_return_opening_trades_sql
      <<~SQL.squish
        SELECT b.account_id, b.date,
               CASE WHEN h.price IS NOT NULL THEN t.qty * h.price
                    WHEN t.qty < 0 THEN t.qty * t.price * LEAST(unheld_day.net_qty, 0) / unheld_day.sold_qty
               END AS value,
               #{Portfolio::DailyReturns.unpriced_journal_out_sql(entry: "e", trade: "t", holding: "h", unheld_day: "unheld_day")} AS unpriced_journal
        FROM balances b
        JOIN accounts a ON a.id = b.account_id
        JOIN entries e ON e.account_id = b.account_id AND e.date = b.date AND e.entryable_type = 'Trade'
        JOIN trades t ON t.id = e.entryable_id
        LEFT JOIN holdings h ON h.account_id = e.account_id AND h.security_id = t.security_id AND h.date = e.date
        LEFT JOIN LATERAL (
          SELECT SUM(dt.qty) AS net_qty, SUM(dt.qty) FILTER (WHERE dt.qty < 0) AS sold_qty
          FROM entries de
          JOIN trades dt ON dt.id = de.entryable_id
          WHERE h.price IS NULL
            AND t.qty < 0
            AND de.account_id = e.account_id
            AND de.date = e.date
            AND de.entryable_type = 'Trade'
            AND dt.security_id = t.security_id
            AND NOT EXISTS (SELECT 1 FROM entries c WHERE c.parent_entry_id = de.id)
        ) unheld_day ON TRUE
        WHERE b.account_id IN (:account_ids)
          AND b.date BETWEEN :start_date AND :end_date
          AND #{period_return_first_row_sql}
          AND t.qty <> 0
          AND NOT EXISTS (SELECT 1 FROM entries c WHERE c.parent_entry_id = e.id)
      SQL
    end

    def report_accounts
      family.accounts.visible.included_in_reports
    end

    # The investment accounts before account_ids narrows them.
    def all_investment_accounts
      report_accounts.where(accountable_type: HistoricalScope::INVESTMENT_ACCOUNTABLE_TYPES)
    end

    def totals_query(account_ids:, date_range:)
      if account_ids.empty?
        return Totals.new(account_ids: account_ids, date_range: date_range).call
      end

      account_ids_hash = Digest::MD5.hexdigest(account_ids.sort.join(","))

      Rails.cache.fetch([
        "investment_statement", "totals_query/v4", family.id, user&.id, family.currency,
        account_ids_hash, date_range.begin, date_range.end, family.entries_cache_version,
        transfers_version(account_ids)
      ]) { Totals.new(account_ids: account_ids, date_range: date_range).call }
    end

    # Contributions and withdrawals depend on which transactions a confirmed
    # Transfer links (Portfolio::FlowClassifier), and linking, confirming or
    # removing a transfer between two existing transactions need not write
    # to either entry, so entries_cache_version alone would miss it. The
    # count catches a removal; the timestamp catches a confirmation.
    def transfers_version(account_ids)
      leg_ids = Entry.where(account_id: account_ids, entryable_type: "Transaction").select(:entryable_id)
      count, max_at = Transfer
        .where(inflow_transaction_id: leg_ids)
        .or(Transfer.where(outflow_transaction_id: leg_ids))
        .pick(Arel.sql("count(*)"), Arel.sql("max(transfers.updated_at)"))
      "#{count}-#{max_at&.to_f}"
    end

    def monetizable_currency
      family.currency
    end
end
