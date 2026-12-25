# The daily return series a set of accounts produced over a period.
#
# Division of labour: the database does the joining and windowing
# -- what it is good at -- and returns raw components. The arithmetic that
# has to be exact and auditable happens here in BigDecimal, where it can be unit
# tested without a fixture round-trip. Computing `r_t` inside a CASE expression
# would bury the flow convention in SQL and make it a query edit.
#
# The query is always DAILY regardless of what interval a chart eventually
# displays: chaining at a coarser interval silently changes the answer
# whenever a flow lands mid-interval.
class Portfolio::DailyReturns
  # One day. `r` is nil until #returns computes it, so a caller reading rows
  # directly cannot mistake a raw component for a return.
  Row = Data.define(
    :date, :value_open, :value_close, :external_flow, :composition_flow,
    :income, :fees, :market, :revaluations,
    :suppressed, :unvalued_journal, :contribution_journal_unpriced
  ) do
    # unvalued_journal says WHY a day is suppressed when the reason is a
    # journal the series could not value, as opposed to a non-positive
    # denominator: its flow is missing while its value moved, which matters
    # to a reader that sums flows (a money-weighted return), not only to one
    # that chains returns. Defaults to false for a Row built by hand.
    #
    # contribution_journal_unpriced narrows unvalued_journal to the deposits
    # and withdrawals external_flow counts: a reader of net contributions is
    # not short of anything when an internal move could not be valued.
    def initialize(unvalued_journal: false, contribution_journal_unpriced: false, **fields)
      super
    end

    # Flows are start-of-day: the day's start-of-day capital is the opening value plus every
    # flow that joined it -- external flows, and the value an account brought
    # into or carried out of the scope.
    def denominator
      value_open + external_flow + composition_flow
    end

    # Zero or negative denominators are suppressed rather than inverted.
    # `suppressed` is the answer to "does this day contribute a return?", so it
    # is what #returns must consult.
    def computable?
      !suppressed && denominator.positive?
    end

    def change
      value_close - value_open
    end

    # What the named components do not account for. Zero for an ordinary day,
    # and zero when an account enters or leaves the scope, because that is
    # described as a composition flow. Non-zero only when the value moved for a reason
    # no driver records.
    def unexplained
      change - (external_flow + composition_flow + income - fees + market + revaluations)
    end
  end

  # Where a fragment built elsewhere goes in the query; see #bind_and_splice.
  FRAGMENT_MARKER = %r{/\* fragment (\w+) \*/}

  attr_reader :account_ids, :period, :active_until_dates

  # The flow classifier's "inside" is `account_ids` itself: a scope is
  # external to everything it does not contain (see Portfolio::FlowClassifier).
  #
  # Deliberately not a separate, wider set. Classifying against accounts the
  # series does not value makes a transfer to one of them internal, so it
  # leaves the denominator alone while the money leaves the close, and the
  # source account's drop reads as a loss.
  #
  # Tenancy is the caller's: the ids are read as given, with no family filter,
  # as Portfolio::FlowClassifier's are. Pass only accounts already scoped to
  # one family (Portfolio::Performance resolves them through family.accounts).
  #
  # Asset accounts only. The levels are multiplied by flows_factor, but the
  # flows (-entries.amount, a journal's value) are not, so on a liability they
  # would carry the wrong sign against its balance and nothing would flag it.
  # A liability is refused when the series is first queried (see
  # #refuse_liabilities!), so building one stays free for a caller that only
  # reads its attributes.
  def initialize(account_ids:, period:, active_until_dates: {})
    @account_ids = Array(account_ids).compact.map(&:to_s)
    @period = period
    @active_until_dates = (active_until_dates || {}).compact
      .transform_keys(&:to_s)
      .transform_values { |date| date.to_date.iso8601 }
  end

  # Signed value of external security journals recognised in the period: the
  # journals' part of what #rows sums as external_flow. It reads the journals
  # alone, not each day's balances or every other entry, so it costs a
  # fraction of #rows on an account with years of trades.
  def net_security_transfers
    sql = <<~SQL
      #{daily_ctes(journals_only: true)}
      SELECT COALESCE((SELECT SUM(journal_flow) FROM flows_by_account_date), 0)
        + COALESCE((SELECT SUM(carried_flow) FROM carried_journals_by_date), 0)
    SQL
    decimal(ActiveRecord::Base.connection.select_value(bind_and_splice(sql)))
  end

  # Every day in the period, with its raw components. Empty when no accounts.
  def rows
    @rows ||= begin
      return [] if account_ids.empty?

      previous_close = nil

      raw_rows.map do |raw|
        value_close = decimal(raw["value_close"])

        # The opening value is the previous day's close. On the first day of
        # the period there is no previous row, so the balance row's own
        # start_balance is used, which equals the prior close by construction.
        value_open = previous_close || decimal(raw["value_open"])
        previous_close = value_close

        # A change in what the scope CONTAINS is a flow, not a return.
        #
        # An account arriving mid-period appears in value_close with nothing in
        # value_open, and an account passing its active_until_date drops out of
        # value_close while value_open still carries yesterday's close. Read as a
        # return, the first is a gain of the whole arriving balance and the
        # second a loss of the whole departing one.
        #
        # So both join the day's start-of-day capital, exactly as a deposit or a
        # withdrawal would: the value that arrived is added, the value that
        # left is taken away, and the rest of the scope's genuine return that day
        # survives. An empty account arriving or leaving carries zero and changes
        # nothing. See arrivals_by_date and departures_by_date in #daily_ctes.
        composition_flow = decimal(raw["arrived_value"]) - decimal(raw["departed_value"])
        external_flow = decimal(raw["external_flow"])
        denominator = value_open + external_flow + composition_flow

        Row.new(
          date: raw["date"].to_date,
          value_open: value_open,
          value_close: value_close,
          external_flow: external_flow,
          composition_flow: composition_flow,
          income: decimal(raw["income"]),
          fees: decimal(raw["fees"]),
          market: decimal(raw["market"]),
          revaluations: decimal(raw["revaluations"]),
          # Same rule as a non-positive denominator: a day carrying a journal that
          # could not be valued is suppressed rather than returned. Its flow is
          # missing from the denominator while its value is present in the
          # close, so the day would read as return the portfolio did not earn.
          suppressed: !denominator.positive? || raw["journal_unpriced"] == true,
          unvalued_journal: raw["journal_unpriced"] == true,
          contribution_journal_unpriced: raw["contribution_journal_unpriced"] == true
        )
      end
    end
  end

  # [[date, r_t], ...] in BigDecimal. Suppressed days contribute a return of
  # zero and stay in the series so the calendar is unbroken.
  def returns
    @returns ||= rows.map do |row|
      r = if row.computable?
        (row.value_close / row.denominator) - 1
      else
        BigDecimal(0)
      end

      [ row.date, r ]
    end
  end

  # Days whose return was suppressed. Surfaced rather than hidden so
  # the UI can say why a figure is not what a user expects.
  def suppressed_rows
    rows.select(&:suppressed)
  end

  def any?
    rows.any?
  end

  # Income paid in the period by the security that paid it:
  # { "security-uuid" => BigDecimal }. Only income that names a
  # security is here (a Trade's column, or the `extra` keys
  # Transaction#activity_security_id reads); the caller keeps the rest of the
  # rows' income as an unattributed remainder. That only adds up if this reads
  # the entries the rows do, so it shares their fragments rather than copying
  # them: the flow classifier and the date, active-until and split-parent
  # predicates.
  def income_by_security
    return {} if account_ids.empty?

    @income_by_security ||= ActiveRecord::Base.connection.select_all(
      bind_and_splice(income_by_security_query)
    ).to_a.reject { |raw| raw["security_id"].nil? }.to_h { |raw| [ raw["security_id"], decimal(raw["income"]) ] }
  end

  # A security journal: a Transfer-labelled trade with no cash amount.
  #
  # Deliberately NOT every Trade classified external -- the flow classifier
  # makes a Contribution or Withdrawal labelled Trade external too, and those
  # carry a real cash amount that must keep flowing at its amount rather than
  # being revalued from a position.
  #
  # The amount is checked as well as the label, and it is not belt and braces.
  # A Transfer-labelled trade that carries `amount = qty x price` is ordinary
  # -- the onchain processor, the web edit form, the API update and any Buy
  # relabelled Transfer all write one -- and for those the balance calculator
  # has already booked a cash-settled purchase, so the close does not move and
  # there is no market flow to take the value out of. Valued from the position
  # anyway, a 500 purchase in a 1,000 account read as external_flow 500,
  # market -500, denominator 1,500 and a -33% day, with `unexplained` at 0:
  # a phantom loss that reconciles, which the drivers table cannot flag.
  #
  # Takes the aliases of the entry and its trade, as each query names them.
  def self.journal_sql(entry:, trade:)
    "#{entry}.entryable_type = 'Trade' " \
      "AND #{trade}.investment_activity_label = '#{Portfolio::FlowClassifier::TRANSFER_LABEL}' " \
      "AND #{entry}.amount = 0"
  end

  # A journal out (.journal_sql) that nothing prices on its day: no holdings
  # row and no price on the trade, its units then counting in the day's net
  # sale, or a holdings row at 0, which values it whatever the trade says. Its
  # units are valued at nothing. Narrower than the private
  # #journal_out_unpriced_sql, which has no trade-price or net-sale arms. Takes
  # the aliases of the entry, its trade, the holdings row it moved and the day's
  # net trades in the security (net_qty), as each query names them.
  # InvestmentStatement#period_return_opening_trades_sql reads it too.
  def self.unpriced_journal_out_sql(entry:, trade:, holding:, unheld_day:)
    <<~SQL.squish
      (#{journal_sql(entry: entry, trade: trade)}
       AND #{trade}.qty < 0
       AND ((#{holding}.price IS NULL AND NOT COALESCE(#{trade}.price > 0, false)
             AND #{unheld_day}.net_qty < 0)
            OR #{holding}.price <= 0))
    SQL
  end

  private
    def decimal(value)
      return BigDecimal(0) if value.nil?
      BigDecimal(value.to_s)
    end

    def raw_rows
      ActiveRecord::Base.connection.select_all(bind_and_splice(query)).to_a
    end

    # Only this class's own template goes through sanitize_sql_array. Rails
    # reads every `:word` in the string it is handed as a bind variable, so the
    # classifier's SQL -- already sanitized, and full of quoted labels -- would
    # raise there if a label or literal ever carried one (see
    # Portfolio::FlowClassifier#classify_ids). The template holds a marker
    # where each fragment belongs, and it is split on those markers before any
    # bind is filled, so a fragment is never scanned and a bound value that
    # spells a marker stays a literal.
    def bind_and_splice(template)
      refuse_liabilities!

      binds = query_binds

      # Split keeps the marker's capture, so odd positions are fragment names.
      template.split(FRAGMENT_MARKER).each_with_index.map do |part, index|
        index.odd? ? fragments.fetch(part) : bind_values(part, binds)
      end.join
    end

    # A piece with no bind would reach sanitize_sql_array's `%` formatting.
    def bind_values(sql, binds)
      return sql unless sql.match?(/:\w/)

      ActiveRecord::Base.sanitize_sql_array([ sql, binds ])
    end

    # Every query this class runs goes through #bind_and_splice, so checking
    # here covers each figure it can return. Once per instance.
    def refuse_liabilities!
      @liabilities_refused ||= begin
        if Account.where(id: account_ids, classification: "liability").exists?
          raise ArgumentError, "Portfolio::DailyReturns reads asset accounts only; liabilities are not supported"
        end
        true
      end
    end

    def fragment(name)
      "/* fragment #{name} */"
    end

    def fragments
      @fragments ||= {
        "flow_class_sql" => flow_classifier.sql_case,
        "flow_class_joins" => flow_classifier.sql_joins,
        "journal_predicate" => journal_predicate,
        "unpriced_journal_out" => self.class.unpriced_journal_out_sql(
          entry: "entries", trade: "trades", holding: "journal_holdings", unheld_day: "unheld_day"
        )
      }
    end

    def query_binds
      {
        account_ids: account_ids,
        start_date: period.start_date,
        end_date: period.end_date,
        today: Date.current,
        active_until_json: active_until_dates.to_json
      }
    end

    # Mirrors Balance::ChartSeriesBuilder's balance query deliberately: the same
    # LATERAL LOCF over balances and the same active-until windowing.
    #
    # `journals_only` keeps flows_by_account_date to security journals: its
    # journal_flow is unchanged, and every other column covers them alone.
    # Postgres runs only the CTEs the statement reads.
    def daily_ctes(journals_only: false)
      <<~SQL
        WITH dates AS (
          SELECT generate_series(DATE :start_date, DATE :end_date, '1 day'::interval)::date AS date
        ),
        account_windows AS (
          SELECT
            account_window.account_id::uuid AS account_id,
            account_window.active_until_date::date AS active_until_date
          FROM jsonb_each_text(CAST(:active_until_json AS jsonb))
            AS account_window(account_id, active_until_date)
        ),
        scoped_accounts AS (
          SELECT accounts.id, account_windows.active_until_date
          FROM accounts
          LEFT JOIN account_windows ON account_windows.account_id = accounts.id
          WHERE accounts.id = ANY(array[:account_ids]::uuid[])
        ),
        -- The value an account carried OUT of the scope, keyed by the day
        -- after its cut-off -- the first day value_close excludes it while
        -- value_open still carries yesterday's close. It is a composition
        -- outflow on that day, so it is signed: its closing balance. An account holding
        -- nothing carries out zero and changes nothing.
        --
        -- Cut-offs before the period's first day are excluded: value_open is
        -- read from the query itself there, and it already excludes an account
        -- that was out of window before the period began, so nothing departs.
        departures_by_date AS (
          SELECT
            (sa.active_until_date + 1)::date AS date,
            COALESCE(SUM(lb.end_balance * lb.flows_factor), 0) AS departed_value
          FROM scoped_accounts sa
          LEFT JOIN LATERAL (
            SELECT b.end_balance, b.flows_factor
            FROM balances b
            WHERE b.account_id = sa.id
              AND b.date <= sa.active_until_date
            ORDER BY b.date DESC
            LIMIT 1
          ) lb ON TRUE
          WHERE sa.active_until_date IS NOT NULL
            AND sa.active_until_date >= DATE :start_date
          GROUP BY sa.active_until_date
        ),
        -- The value an account brought INTO the scope, keyed by the date of
        -- its first balance row. The balance calculators write that row with
        -- the opening position as its start_balance -- the forward calculator
        -- seeds from the opening anchor, the reverse calculator carries the
        -- anchor's total, and without an anchor derives the start backwards
        -- from the current balance -- so start_balance is the value that
        -- arrived, with the positions it held at that row's open (see
        -- openings_by_date). It joins the day's start-of-day capital.
        --
        -- Only a first row AFTER the period's first day is an arrival. A first
        -- row on the first day already reaches value_open through its own
        -- start_balance, and counting it here as well would double it. A first
        -- row after the account's cut-off never enters the scope.
        arrivals_by_date AS (
          SELECT
            fb.date,
            COALESCE(SUM(fb.start_balance * fb.flows_factor), 0) AS arrived_value
          FROM scoped_accounts sa
          JOIN LATERAL (
            SELECT b.date, b.start_balance, b.flows_factor
            FROM balances b
            WHERE b.account_id = sa.id
            ORDER BY b.date ASC
            LIMIT 1
          ) fb ON TRUE
          WHERE fb.date > DATE :start_date
            AND fb.date <= DATE :end_date
            AND (sa.active_until_date IS NULL OR fb.date <= sa.active_until_date)
          GROUP BY fb.date
        ),
        balances_by_date AS (
          SELECT
            d.date,
            -- flows_factor is +1 for assets and -1 for liabilities. The series
            -- refuses liabilities, so this is an identity here; it is applied
            -- anyway so the expression matches the chart series builder.
            COALESCE(SUM(lb.end_balance * lb.flows_factor), 0) AS value_close,
            -- The opening level, which is only read for the FIRST day of the
            -- period (#rows carries the previous close afterwards).
            --
            -- A row dated on this day gives its own start_balance. A row
            -- CARRIED FORWARD from before the period is a level that was
            -- already reached, so its END balance is the opening value here.
            -- Reading its start_balance instead re-reported that historical
            -- day's change as a return on the period's first day, and left the
            -- difference in Row#unexplained.
            COALESCE(SUM(CASE WHEN lb.date < d.date THEN lb.end_balance ELSE lb.start_balance END
                         * lb.flows_factor), 0) AS value_open,
            -- Components come from a balance row dated EXACTLY on this day, not
            -- from the carried-forward one. LOCF is right for a level and wrong
            -- for a flow: re-reading yesterday's net_market_flows on every day
            -- of a gap would multiply the market driver by the gap's length.
            COALESCE(SUM(tb.net_market_flows * tb.flows_factor), 0) AS market,
            COALESCE(SUM((tb.cash_adjustments + tb.non_cash_adjustments)
                         * tb.flows_factor), 0) AS revaluations
          FROM dates d
          LEFT JOIN scoped_accounts sa
            ON sa.active_until_date IS NULL OR d.date <= sa.active_until_date
          LEFT JOIN LATERAL (
            SELECT b.date, b.end_balance, b.start_balance, b.flows_factor
            FROM balances b
            WHERE b.account_id = sa.id
              AND b.date <= d.date
            ORDER BY b.date DESC
            LIMIT 1
          ) lb ON TRUE
          LEFT JOIN LATERAL (
            SELECT b.net_market_flows, b.cash_adjustments, b.non_cash_adjustments, b.flows_factor
            FROM balances b
            WHERE b.account_id = sa.id
              AND b.date = d.date
            LIMIT 1
          ) tb ON TRUE
          GROUP BY d.date
        ),
        -- Per account as well as per day, so openings_by_date can read the
        -- journals on one account's first row; flows_by_date sums them by day.
        flows_by_account_date AS (
          SELECT
            entries.account_id,
            entries.date AS date,
            -- A security journalled in or out is an external flow whose
            -- magnitude is the POSITION's value, not the entry's cash amount.
            -- A journal is written with `amount: 0` (Questrade writes
            -- `price: 0, amount: 0`), so `-entries.amount` values it at nothing
            -- and the arriving position lands in the numerator with the
            -- denominator unchanged -- a position worth half the account read
            -- as a 50% day.
            --
            -- Valued as qty x the holding's price for that date, and NOT as
            -- `journal_holdings.amount`: `amount` is the whole position for
            -- that security in the account, including units already held, so it
            -- overstates the flow whenever a journal tops up a position the
            -- scope already had. qty is what arrived.
            --
            -- The price comes from the same `holdings` row that
            -- Balance::BaseCalculator#market_value_change_on_date reads, so the
            -- numerator and the denominator move by one number rather than two
            -- independently derived ones. See #journal_value_sql for a journal
            -- out on a day with no price.
            COALESCE(SUM(CASE WHEN #{fragment(:flow_class_sql)} IN ('external_inflow', 'external_outflow')
                              THEN CASE WHEN #{fragment(:journal_predicate)}
                                        THEN COALESCE(#{journal_value_sql}, 0)
                                        ELSE -entries.amount
                                   END
                              ELSE 0 END), 0) AS external_flow,
            -- The SAME value is already in the balance row's
            -- net_market_flows: a journal carries `amount: 0`, so
            -- Balance::BaseCalculator books its whole arriving value as market
            -- movement. Counting it as an external flow as well would leave the
            -- identity short by exactly the journal, and `unexplained` would
            -- carry minus its value on every journal day. Reported separately
            -- here so the final SELECT can take it back out of `market`.
            COALESCE(SUM(CASE WHEN #{fragment(:journal_predicate)}
                              AND #{fragment(:flow_class_sql)} IN ('external_inflow', 'external_outflow')
                              THEN COALESCE(#{journal_value_sql}, 0)
                              ELSE 0 END), 0) AS journal_flow,
            -- The units every trade moved (a buy, a sale, a journal), at the
            -- day's price from the same holdings row as a journal's value: what openings_by_date takes out of a first
            -- row's holdings to leave the units it held at the open. A
            -- security with no holdings row that day (its sales emptied a
            -- position the provider no longer reports) was held at the open
            -- only for the units its trades sold on net, valued at the price
            -- they sold at: every sale contributes
            -- its share of that net (unheld_day). A buy with no holdings row
            -- is not valued itself, only offsets that day's sales of the same
            -- security.
            COALESCE(SUM(CASE WHEN entries.entryable_type = 'Trade' AND trades.qty <> 0
                              THEN CASE WHEN journal_holdings.price IS NOT NULL
                                        THEN trades.qty * journal_holdings.price
                                        WHEN trades.qty < 0
                                        THEN trades.qty * trades.price
                                             * LEAST(unheld_day.net_qty, 0) / unheld_day.sold_qty
                                   END
                         END), 0) AS traded_value,
            -- A journal out counts in the units the day moved but adds no
            -- value to them when nothing prices it that day: no holdings row
            -- and no price on the trade (its units then count in the net
            -- sale), or a row priced at 0, which values it whatever the trade
            -- says. What the first row opened holding is then short of them,
            -- and says so.
            COALESCE(BOOL_OR(#{fragment(:unpriced_journal_out)}), false) AS traded_unpriced,
            COALESCE(SUM(CASE WHEN #{fragment(:flow_class_sql)} = 'income'
                              THEN -entries.amount ELSE 0 END), 0) AS income,
            COALESCE(SUM(CASE WHEN #{fragment(:flow_class_sql)} = 'fee'
                              THEN entries.amount ELSE 0 END), 0) AS fees,
            -- A commission recorded on a buy or sell (`trades.fee`) and folded
            -- into its entry amount, as the trade form, SnapTrade and IBKR write
            -- it: amount = qty x price + fee. Balance::BaseCalculator books it
            -- as a market loss, so the final SELECT moves it from `market` to
            -- `fees`. An amount nearer
            -- qty x price than qty x price + fee left the fee out, so the
            -- balance never charged it and there is nothing to move.
            COALESCE(SUM(CASE WHEN #{trade_commission_sql}
                              THEN trades.fee ELSE 0 END), 0) AS trade_fees,
            -- The journal suppression condition, and it keys on the PRICE rather
            -- than on the row. When Holding::PortfolioCache#load_prices finds no
            -- other price for a journal date -- an instance with no feed, a
            -- security never priced -- it prices the day at the journal trade's
            -- zero, so `build_holdings` still writes a row, valued at qty x 0.
            -- Keying on "no row exists" would never fire and the phantom gain
            -- would simply move to the day the price appears.
            --
            -- Keyed on the JOURNAL predicate, not on `entryable_type` alone:
            -- the flow classifier makes a Contribution or Withdrawal labelled
            -- trade external too, and one of those is valued from `-entries.amount` like any
            -- other external flow. It needs no holdings row, and a trade with
            -- qty 0 writes none, so keying on the type suppressed a day whose
            -- figures were complete.
            --
            -- A NULL quantity counts as unpriced too. `trades.qty` is nullable
            -- and only Trade's presence validation fills it; without it the
            -- COALESCE above values the journal at nothing, which is the
            -- phantom gain this suppression exists to stop.
            --
            -- Every journal leg, internal ones included. A position moved
            -- between two selected accounts on an unpriced day leaves the
            -- source at its value and lands in the destination at zero, so
            -- the day reads as a loss of the whole position.
            --
            -- The one unpriced journal that is complete is an outbound one
            -- that emptied the position: #journal_value_sql values it from the
            -- previous day's row, and with nothing left there is no unit at
            -- the zero price to misread. Part of a position leaving still
            -- suppresses the day, for the units that stayed. A previous row
            -- priced at zero left at nothing.
            --
            -- A quantity of 0 moves no units and has nothing to value, as the
            -- carried pass also reads it, so it never suppresses the day. A
            -- NULL quantity is unknown and does.
            COALESCE(BOOL_OR(#{journal_unpriced_sql}), false) AS journal_unpriced,
            -- Narrower than journal_unpriced: a partial journal out whose
            -- leaving units are valued has a known contribution even though
            -- the units that stayed are unpriced and still suppress the day.
            COALESCE(BOOL_OR(#{journal_flow_unvalued_sql} AND #{external_flow_class_sql}), false) AS contribution_journal_unpriced
          FROM entries
          -- The same active-until window the balances use: a flow dated after
          -- an account stopped contributing value must not enter the
          -- denominator of a day that account is no longer part of.
          LEFT JOIN account_windows flow_windows ON flow_windows.account_id = entries.account_id
          #{fragment(:flow_class_joins)}
          -- The position this entry moved, on the day it moved, for valuing a
          -- journal. Absent for every non-trade entry and for a trade whose
          -- security the account holds no row for that date.
          LEFT JOIN holdings journal_holdings
            ON entries.entryable_type = 'Trade'
           AND journal_holdings.account_id = entries.account_id
           AND journal_holdings.security_id = trades.security_id
           AND journal_holdings.date = entries.date
          -- For a sale of a security with no holdings row that day, the units
          -- all of that day's trades in it moved on net and the units its
          -- sales moved, both negative when it sold more than it bought. Read
          -- only on the account's first row, as openings_by_date reads it.
          LEFT JOIN LATERAL (
            SELECT SUM(day_trades.qty) AS net_qty,
                   SUM(day_trades.qty) FILTER (WHERE day_trades.qty < 0) AS sold_qty
            FROM entries day_entries
            JOIN trades day_trades ON day_trades.id = day_entries.entryable_id
            WHERE entries.entryable_type = 'Trade'
              AND journal_holdings.price IS NULL
              AND trades.qty < 0
              AND entries.date = (SELECT MIN(first_b.date) FROM balances first_b
                                  WHERE first_b.account_id = entries.account_id
)
              AND day_entries.entryable_type = 'Trade'
              AND day_entries.account_id = entries.account_id
              AND day_entries.date = entries.date
              AND day_trades.security_id = trades.security_id
              AND NOT EXISTS (SELECT 1 FROM entries split_children WHERE split_children.parent_entry_id = day_entries.id)
          ) unheld_day ON TRUE
          -- The account's last row for the security BEFORE the entry's date:
          -- the price the balance carried the position at going into the day.
          -- Read only for a journal out on a day with no price (see
          -- #journal_value_sql). Any price, zero included: a position the
          -- balance carried at nothing left at nothing.
          LEFT JOIN LATERAL (
            SELECT h.date, h.price
            FROM holdings h
            WHERE entries.entryable_type = 'Trade'
              AND h.account_id = entries.account_id
              AND h.security_id = trades.security_id
              AND h.date < entries.date
            ORDER BY h.date DESC
            LIMIT 1
          ) journal_prior ON TRUE
          -- The splits between that row and the journal, which the prior
          -- price predates and the journal's quantity does not.
          LEFT JOIN LATERAL (
            #{split_product_sql('journal_prior.date', to: 'entries.date')}
          ) journal_prior_splits ON TRUE
          WHERE entries.account_id = ANY(array[:account_ids]::uuid[])
            -- Never after today: Balance::SyncCache applies nothing dated after
            -- it, so a scheduled entry has not moved the balance yet.
            AND entries.date BETWEEN :start_date AND LEAST(DATE :end_date, DATE :today)
            AND (flow_windows.active_until_date IS NULL OR entries.date <= flow_windows.active_until_date)
            -- Excluded entries count: excluding one hides it from budgets, but
            -- Balance::SyncCache still applies it, so it moved the balance and
            -- belongs in the denominator (the classifier is built with
            -- include_excluded). A split parent is the exception: SyncCache
            -- skips it and its children carry the amount.
            AND #{not_split_parent_sql}
            #{"AND #{fragment(:journal_predicate)}" if journals_only}
          GROUP BY entries.account_id, entries.date
        ),
        flows_by_date AS (
          SELECT
            date,
            SUM(external_flow) AS external_flow,
            SUM(journal_flow) AS journal_flow,
            SUM(income) AS income,
            SUM(fees) AS fees,
            SUM(trade_fees) AS trade_fees,
            BOOL_OR(journal_unpriced) AS journal_unpriced,
            BOOL_OR(contribution_journal_unpriced) AS contribution_journal_unpriced
          FROM flows_by_account_date
          GROUP BY date
        ),
        -- A journal that could not be valued on its own date, carried to the
        -- first later day on which the account's holding of that security has
        -- a price, and settled THERE when that day is in the period, whether
        -- or not the journal itself is.
        --
        -- Suppressing the journal day alone is not enough. The journal day's
        -- row prices the WHOLE position at zero, and Holding.gapfill carries
        -- that forward, so every unit held sits in the balance at nothing until
        -- a price arrives; on that first priced day those units jump from 0 to
        -- qty x price, and Balance::BaseCalculator books the jump as
        -- net_market_flows. None of it is a return.
        --
        -- Units journalled IN FROM OUTSIDE the scope are a flow arriving, so
        -- they join that day's start-of-day capital and leave `market`, exactly
        -- as a priced journal does on its own day. Any other unit in the jump --
        -- one held before an inbound journal, one left behind by a journal out,
        -- one moved in from another selected account -- is the zero price
        -- undoing itself, which is no flow either. Its fall to zero was on the
        -- suppressed journal day, so the first priced day is suppressed too
        -- (carry_incomplete), and an internal move adds nothing to
        -- external_flow.
        --
        -- The units repriced are what the zero-priced row held going into the
        -- day, not what the first priced row holds: units that arrived and
        -- left again before any price never reached the balance at a value,
        -- and a unit bought on the first priced day was bought at its price.
        -- The carried units are capped at that, shared by every journal
        -- waiting for the same row (carried_journals_by_date). A journal whose
        -- day wrote no zero-priced row leaves nothing to read that from; its
        -- carry is capped at what the first priced row holds. With no earlier
        -- row at all, every unit that row holds appeared from
        -- nothing, so any of them not journalled in from outside leaves the
        -- carry incomplete -- a unit bought on that day included, which
        -- suppresses a day that could have been valued rather than guess.
        --
        -- Units journalled out on or after the first external arrival are
        -- netted against it: they may be the arrivals leaving again, and a
        -- later arrival from another selected account must not take their
        -- place. Out of order on the same day, or out of units held before,
        -- the netting carries too little, so a netted carry is incomplete
        -- whenever there is no zero-priced row to measure the shortfall by.
        --
        -- Both quantities are scaled through the splits between them and the
        -- first priced row. The calculators apply a split at the open of its
        -- ex-date, so the row counts post-split shares at a post-split price; a
        -- split on a quantity's own date has already applied to it. Numerators
        -- and denominators are multiplied separately (both integers, so the
        -- products are exact) and applied as Security::Split.scale does, then
        -- rounded to the stored quantity scale.
        --
        -- Valued from the same holdings row the calculator read that day.
        carried_journals AS (
          SELECT
            entries.account_id,
            trades.security_id,
            first_priced.date,
            first_priced.price,
            first_priced.qty AS held_qty,
            CASE WHEN trades.qty < 0 OR (trades.qty > 0 AND #{fragment(:flow_class_sql)} = 'external_inflow')
                 THEN ROUND(trades.qty * carry_splits.numerator / carry_splits.denominator, #{Security::Split::QTY_SCALE})
                 ELSE 0 END AS qty,
            trades.qty IS NULL AS qty_unknown,
            entries.date AS journal_date,
            MIN(CASE WHEN trades.qty > 0 AND #{fragment(:flow_class_sql)} = 'external_inflow' THEN entries.date END)
              OVER (PARTITION BY entries.account_id, trades.security_id, first_priced.date) AS first_in_date,
            CASE WHEN before_priced.price <= 0
                 THEN ROUND(before_priced.qty * zero_splits.numerator / zero_splits.denominator, #{Security::Split::QTY_SCALE})
                 WHEN NOT EXISTS (SELECT 1 FROM holdings h
                                  WHERE h.account_id = entries.account_id
                                    AND h.security_id = trades.security_id
                                    AND h.date < first_priced.date)
                 THEN first_priced.qty
                 END AS zero_qty
          FROM entries
          #{fragment(:flow_class_joins)}
          LEFT JOIN account_windows carry_windows ON carry_windows.account_id = entries.account_id
          LEFT JOIN holdings journal_day
            ON journal_day.account_id = entries.account_id
           AND journal_day.security_id = trades.security_id
           AND journal_day.date = entries.date
          JOIN LATERAL (
            SELECT h.date, h.price, h.qty
            FROM holdings h
            WHERE h.account_id = entries.account_id
              AND h.security_id = trades.security_id
              AND h.date > entries.date
              AND h.date <= DATE :end_date
              AND h.price > 0
            ORDER BY h.date
            LIMIT 1
          ) first_priced ON TRUE
          -- The row the first priced day opens from: the last one before it.
          -- Its units are repriced from zero only when it is itself priced at
          -- zero.
          LEFT JOIN LATERAL (
            SELECT h.date, h.qty, h.price
            FROM holdings h
            WHERE h.account_id = entries.account_id
              AND h.security_id = trades.security_id
              AND h.date < first_priced.date
            ORDER BY h.date DESC
            LIMIT 1
          ) before_priced ON TRUE
          LEFT JOIN LATERAL (
            #{split_product_sql('entries.date')}
          ) carry_splits ON TRUE
          LEFT JOIN LATERAL (
            #{split_product_sql('before_priced.date')}
          ) zero_splits ON TRUE
          -- Selected by the day the carry lands on, not by the journal's own
          -- date: a journal dated before the period whose first priced day
          -- falls inside it moved that day's balance as much as one dated in
          -- the period. A journal inside the period still qualifies, since its
          -- first priced day is after its own date.
          WHERE entries.account_id = ANY(array[:account_ids]::uuid[])
            AND entries.date < DATE :end_date
            AND first_priced.date >= DATE :start_date
            AND #{fragment(:journal_predicate)}
            -- A NULL quantity is carried too, contributing no units: it
            -- suppressed its own day (flows_by_date), and whatever its
            -- zero-priced row left at nothing is settled here, through
            -- carry_incomplete, like any other unit not journalled in. With
            -- no zero-priced row to measure that by, its unknown units leave
            -- the carry incomplete on their own (qty_unknown).
            AND (trades.qty <> 0 OR trades.qty IS NULL)
            AND (journal_day.price IS NULL OR journal_day.price <= 0)
            AND (carry_windows.active_until_date IS NULL OR first_priced.date <= carry_windows.active_until_date)
        ),
        -- One row per first priced holdings row: the units carried to it,
        -- kept per account so openings_by_date can take one account's carry
        -- out of its first row.
        carried_journal_rows AS (
          SELECT
            cj.account_id,
            cj.date,
            cj.price,
            cj.zero_qty,
            BOOL_OR(cj.qty < 0 AND cj.journal_date >= cj.first_in_date) AS netted,
            BOOL_OR(cj.qty_unknown) AS qty_unknown,
            GREATEST(LEAST(COALESCE(SUM(cj.qty) FILTER (WHERE cj.qty > 0 OR cj.journal_date >= cj.first_in_date), 0),
                           COALESCE(cj.zero_qty, cj.held_qty)), 0) AS carried_qty
          FROM carried_journals cj
          GROUP BY cj.account_id, cj.security_id, cj.date, cj.price, cj.held_qty, cj.zero_qty
        ),
        -- One settlement per first priced row: the external journals waiting
        -- for it, capped together at what was repriced from zero, and whether
        -- anything else was repriced with them.
        carried_journals_by_date AS (
          SELECT
            per_row.date,
            COALESCE(SUM(per_row.carried_qty * per_row.price), 0) AS carried_flow,
            COALESCE(BOOL_OR(per_row.zero_qty > per_row.carried_qty
                             OR (per_row.zero_qty IS NULL AND (per_row.netted OR per_row.qty_unknown))), false) AS carry_incomplete,
            -- The part of carry_incomplete that is the external journals' own
            -- shortfall: a journal with no quantity (always external, since no
            -- counterpart can match it) or a netted arrival, short either with
            -- nothing to measure it by or by what the zero-priced row held.
            COALESCE(BOOL_OR(per_row.qty_unknown
                             OR (per_row.netted AND (per_row.zero_qty IS NULL
                                                     OR per_row.zero_qty > per_row.carried_qty))), false) AS carry_contribution_incomplete
          FROM carried_journal_rows per_row
          GROUP BY per_row.date
        ),
        -- What an account held at the open of its first-ever balance row, when
        -- that row opens with nothing in start_non_cash_balance. The reverse
        -- calculator writes the previous day's holdings value there; the
        -- forward calculator carries it from day to day and seeds the first
        -- row from the opening anchor's holdings, or 0 when history starts
        -- before the anchor. Either way a linked account whose history starts
        -- after its positions were bought opens at 0 and books them as
        -- net_market_flows. Nothing in that was
        -- earned that day: the positions arrive, like the row's start_balance
        -- in arrivals_by_date.
        --
        -- Valued at the open as the units held at the close less the units
        -- traded that day, at the day's price. With nothing in
        -- start_non_cash_balance, net_market_flows plus the day's buys less
        -- its sales is the close's holdings value; traded_value is the traded
        -- units at the same prices. What `market` keeps is the gain on the
        -- traded units: a bought unit's move from its price, a journal's value
        -- (already a flow, or offset by the other leg between two selected
        -- accounts). A journal carried to this row is the same: its units are
        -- in the close but traded on an earlier day, and carried_flow already
        -- makes them a flow.
        openings_by_date AS (
          SELECT
            fb.date,
            COALESCE(SUM((fb.net_market_flows + fb.non_cash_inflows - fb.non_cash_outflows) * fb.flows_factor
                         - COALESCE(fa.traded_value, 0) - COALESCE(fc.carried_flow, 0)), 0) AS opened_value,
            BOOL_OR(COALESCE(fa.traded_unpriced, false)) AS opening_journal_unpriced
          FROM scoped_accounts sa
          JOIN LATERAL (
            SELECT b.date, b.start_non_cash_balance, b.non_cash_inflows, b.non_cash_outflows, b.net_market_flows, b.flows_factor
            FROM balances b
            WHERE b.account_id = sa.id
            ORDER BY b.date ASC
            LIMIT 1
          ) fb ON TRUE
          LEFT JOIN flows_by_account_date fa ON fa.account_id = sa.id AND fa.date = fb.date
          LEFT JOIN LATERAL (
            SELECT SUM(cr.carried_qty * cr.price) AS carried_flow
            FROM carried_journal_rows cr
            WHERE cr.account_id = sa.id AND cr.date = fb.date
          ) fc ON TRUE
          WHERE fb.start_non_cash_balance = 0
            AND fb.date >= DATE :start_date
            AND fb.date <= DATE :end_date
            AND (sa.active_until_date IS NULL OR fb.date <= sa.active_until_date)
          GROUP BY fb.date
        )
      SQL
    end

    def query
      <<~SQL
        #{daily_ctes}
        SELECT
          b.date,
          b.value_close,
          -- On the period's first day an opening reaches the series here, as
          -- that first row's start_balance does; later it arrives.
          b.value_open + CASE WHEN b.date = DATE :start_date THEN COALESCE(o.opened_value, 0) ELSE 0 END AS value_open,
          -- The journal is now an external flow, so it must stop being a
          -- market move. Same value, same row, taken out of the driver that
          -- double-counted it.
          -- A commission on a trade is a fee, not a market loss: added back
          -- here and counted in `fees` below, so the identity is unchanged.
          -- An opening is value arriving (openings_by_date), not a market move.
          b.market - COALESCE(f.journal_flow, 0) - COALESCE(cj.carried_flow, 0) + COALESCE(f.trade_fees, 0)
            - COALESCE(o.opened_value, 0) AS market,
          b.revaluations,
          (COALESCE(f.contribution_journal_unpriced, false)
           OR COALESCE(cj.carry_contribution_incomplete, false)
           OR COALESCE(o.opening_journal_unpriced, false)) AS contribution_journal_unpriced,
          COALESCE(arr.arrived_value, 0)
            + CASE WHEN b.date > DATE :start_date THEN COALESCE(o.opened_value, 0) ELSE 0 END AS arrived_value,
          COALESCE(dep.departed_value, 0) AS departed_value,
          -- A first priced day that repriced units other than an external
          -- journal's is suppressed for the same reason as the journal day.
          (COALESCE(f.journal_unpriced, false) OR COALESCE(cj.carry_incomplete, false)) AS journal_unpriced,
          COALESCE(f.external_flow, 0) + COALESCE(cj.carried_flow, 0) AS external_flow,
          COALESCE(f.income, 0) AS income,
          COALESCE(f.fees, 0) + COALESCE(f.trade_fees, 0) AS fees
        FROM balances_by_date b
        LEFT JOIN flows_by_date f ON f.date = b.date
        LEFT JOIN carried_journals_by_date cj ON cj.date = b.date
        LEFT JOIN arrivals_by_date arr ON arr.date = b.date
        LEFT JOIN departures_by_date dep ON dep.date = b.date
        LEFT JOIN openings_by_date o ON o.date = b.date
        ORDER BY b.date
      SQL
    end

    # Excluded entries count as flows (the balance still applied them); a
    # split parent does not, because Balance::SyncCache skips it and its
    # children carry the amount.
    def not_split_parent_sql
      "NOT EXISTS (SELECT 1 FROM entries split_children WHERE split_children.parent_entry_id = entries.id)"
    end

    # One classifier for both fragments, built on the accounts this instance
    # values. Its table aliases are fixed rather than passed in; nothing in
    # the queries above joins `trades` or `transactions` itself, so there is
    # nothing to collide with.
    #
    # include_excluded, because an excluded entry still moved the balance
    # (see the flows' WHERE).
    #
    # active_until_dates, because an account past its cut-off is outside the
    # scope: a transfer to it after that date is external, or the live
    # account's leg would stay out of the denominator while the cut-off
    # account's leg is dropped by the flow window, and the move would read as
    # a loss.
    #
    # strict_leg_pairing, because each row reconciles one day's balances: a
    # transfer whose legs post on different days moved each balance on its own
    # day, and a journal leg is netted against another only when the pair is
    # unambiguous.
    def flow_classifier
      @flow_classifier ||= Portfolio::FlowClassifier.new(
        scope_account_ids: account_ids, include_excluded: true, active_until_dates: active_until_dates,
        strict_leg_pairing: true
      )
    end

    # A journal's value, as the flow it is. Priced on its own day, qty times
    # that day's holding price.
    #
    # A journal OUT on a day with no price is valued from the day before.
    # When Holding::PortfolioCache has no other price for the day, it keeps the
    # journal trade's zero, so the forward calculator writes the day's row at
    # price 0, and the balance drops by what it carried the units at the day
    # before; that drop is in net_market_flows. Valued at the zero price instead, the departing value
    # stayed in `market` as a loss. That row's price is scaled through any
    # split going ex after it and on or before the journal, which applied at
    # the open of its ex-date, so the journal's quantity is in post-split
    # shares. NULL when there is no earlier row, and the
    # day is then suppressed (journal_unpriced). A journal in on such a day is
    # carried to its first priced day instead, and what either leaves at the
    # zero price is settled there (carried_journals).
    def journal_value_sql
      <<~SQL.squish
        CASE
          WHEN journal_holdings.price > 0 THEN trades.qty * journal_holdings.price
          WHEN #{journal_out_unpriced_sql}
            THEN trades.qty * journal_prior_splits.denominator / journal_prior_splits.numerator * journal_prior.price
        END
      SQL
    end

    # The product of the ratios of a security's splits going ex after `from`
    # and on or before `to` (the first priced row, for carried_journals), as an
    # exact numerator and denominator (1 and 1 when there are none).
    def split_product_sql(from_expression, to: "first_priced.date")
      <<~SQL.squish
        SELECT COALESCE(ROUND(EXP(SUM(LN(s.numerator::numeric)))), 1) AS numerator,
               COALESCE(ROUND(EXP(SUM(LN(s.denominator::numeric)))), 1) AS denominator
        FROM security_splits s
        WHERE s.security_id = trades.security_id
          AND s.ex_date > #{from_expression}
          AND s.ex_date <= #{to}
      SQL
    end

    # A buy's or sell's commission that its entry amount includes, as
    # trade_fees sums it: amount = qty x price + fee, within half the fee. A
    # trade with no quantity bought or sold nothing; the balance books its
    # amount as cash, so there is no commission in `market` to move.
    def trade_commission_sql
      <<~SQL.squish
        (entries.entryable_type = 'Trade'
          AND #{fragment(:flow_class_sql)} = 'internal'
          AND trades.fee > 0
          AND trades.qty <> 0
          AND ABS(entries.amount - (trades.qty * trades.price + trades.fee)) < trades.fee / 2)
      SQL
    end

    def journal_unpriced_sql
      <<~SQL.squish
        (#{fragment(:journal_predicate)}
          AND (trades.qty IS NULL
               OR (trades.qty <> 0
                   AND NOT COALESCE(journal_holdings.price > 0
                                    OR (#{journal_out_unpriced_sql}
                                        AND journal_holdings.qty = 0
                                        AND journal_prior.price IS NOT NULL), false))))
      SQL
    end

    # The journal's own flow has no value: journal_unpriced_sql without its
    # requirement that an outbound journal emptied the position, since the
    # units that stayed do not change what left.
    def journal_flow_unvalued_sql
      <<~SQL.squish
        (#{fragment(:journal_predicate)}
          AND (trades.qty IS NULL
               OR (trades.qty <> 0
                   AND NOT COALESCE(journal_holdings.price > 0
                                    OR (#{journal_out_unpriced_sql}
                                        AND journal_prior.price IS NOT NULL), false))))
      SQL
    end

    def external_flow_class_sql
      "#{fragment(:flow_class_sql)} IN ('external_inflow', 'external_outflow')"
    end

    # A journal out with no positive price on its holdings row. Broader than
    # .unpriced_journal_out_sql: no trade-price or net-sale arms, and the caller
    # adds journal_predicate.
    def journal_out_unpriced_sql
      "(trades.qty < 0 AND (journal_holdings.price IS NULL OR journal_holdings.price <= 0))"
    end

    # A security journal in this query's aliases; see .journal_sql.
    def journal_predicate
      self.class.journal_sql(entry: "entries", trade: "trades")
    end

    def income_by_security_query
      <<~SQL
        WITH account_windows AS (
          SELECT
            account_window.account_id::uuid AS account_id,
            account_window.active_until_date::date AS active_until_date
          FROM jsonb_each_text(CAST(:active_until_json AS jsonb))
            AS account_window(account_id, active_until_date)
        )
        SELECT
          COALESCE(
            trades.security_id::text,
            LOWER(NULLIF(transactions.extra->>'security_id', '')),
            LOWER(NULLIF(transactions.extra->'security'->>'id', '')),
            -- A split part carries neither the label nor `extra`; the
            -- classifier reads the parent's label, and this its security.
            LOWER(NULLIF(flow_parent_transactions.extra->>'security_id', '')),
            LOWER(NULLIF(flow_parent_transactions.extra->'security'->>'id', ''))
          ) AS security_id,
          SUM(-entries.amount) AS income
        FROM entries
        LEFT JOIN account_windows flow_windows ON flow_windows.account_id = entries.account_id
        #{fragment(:flow_class_joins)}
        WHERE entries.account_id = ANY(array[:account_ids]::uuid[])
          -- The flows' window, so a scheduled dividend is in neither.
          AND entries.date BETWEEN :start_date AND LEAST(DATE :end_date, DATE :today)
          AND (flow_windows.active_until_date IS NULL OR entries.date <= flow_windows.active_until_date)
          AND #{not_split_parent_sql}
          AND #{fragment(:flow_class_sql)} = 'income'
        GROUP BY 1
      SQL
    end
end
