class PlaidAccount::Investments::TransactionsProcessor
  SecurityNotFoundError = Class.new(StandardError)

  # Map Plaid investment transaction types to activity labels
  # All values must be valid Transaction::ACTIVITY_LABELS
  PLAID_TYPE_TO_LABEL = {
    "buy" => "Buy",
    "sell" => "Sell",
    "cancel" => "Other",
    "fee" => "Fee",
    "transfer" => "Transfer",
    "dividend" => "Dividend",
    "interest" => "Interest",
    "contribution" => "Contribution",
    "withdrawal" => "Withdrawal",
    "dividend reinvestment" => "Reinvestment",
    "spin off" => "Other",
    "split" => "Other"
  }.freeze

  # Plaid reports dividends, reinvestments and interest as subtypes of a broader
  # type (a cash dividend is type "cash"), so these are checked before the type.
  # Keyed by type because the same subtypes appear under other types where the
  # type's label is right: "fee" with subtype "interest" can be margin interest
  # charged, and "buy" with subtype "contribution" is still a buy. Those types
  # have no entry here and fall back to PLAID_TYPE_TO_LABEL. Any other "cash"
  # subtype gets no label, so the adapter labels it from its name; a cash
  # contribution or withdrawal stays Other, since its name ("401k
  # contribution") would label it a Contribution.
  PLAID_SUBTYPE_TO_LABEL = {
    "cash" => {
      "dividend" => "Dividend",
      "qualified dividend" => "Dividend",
      "non-qualified dividend" => "Dividend",
      # A fund's capital-gain distribution is income paid in cash, as a dividend is.
      "long-term capital gain" => "Dividend",
      "short-term capital gain" => "Dividend",
      "interest" => "Interest",
      "contribution" => "Other",
      "withdrawal" => "Other"
    },
    "buy" => {
      "dividend reinvestment" => "Reinvestment"
    }
  }.freeze

  def initialize(plaid_account, security_resolver:)
    @plaid_account = plaid_account
    @security_resolver = security_resolver
  end

  def process
    update_ids_of_reissued_transactions

    transactions.each do |transaction|
      if cash_transaction?(transaction)
        find_or_create_cash_entry(transaction)
      else
        find_or_create_trade_entry(transaction)
      end
    end
  end

  private
    attr_reader :plaid_account, :security_resolver

    def import_adapter
      @import_adapter ||= Account::ProviderImportAdapter.new(account)
    end

    def account
      plaid_account.current_account
    end

    # Plaid sometimes replaces a transaction's id and stops sending the old one.
    # A saved entry Plaid no longer sends takes the new id when its date, name
    # and amount match, so the transaction isn't imported twice.
    def update_ids_of_reissued_transactions
      # Loading the account here would leave the balance step a stale copy.
      return if transactions.empty?

      sent_ids = transactions.map { |transaction| transaction["investment_transaction_id"] }
      saved_entries = account.entries.where(source: "plaid")
      saved_ids = saved_entries.where(external_id: sent_ids).pluck(:external_id).to_set
      entries_no_longer_sent = saved_entries.where.not(external_id: sent_ids)
        .group_by { |entry| [ entry.entryable_type, entry.date, entry.name, entry.amount.abs.round(2) ] }

      transactions.each do |transaction|
        id = transaction["investment_transaction_id"]
        next if id.blank? || saved_ids.include?(id)

        type = cash_transaction?(transaction) ? "Transaction" : "Trade"
        key = [ type, transaction["date"].to_date, transaction["name"], transaction["amount"].to_d.abs.round(2) ]
        entries_no_longer_sent[key]&.shift&.update!(external_id: id)
      end
    end

    def cash_transaction?(transaction)
      %w[cash fee transfer contribution withdrawal].include?(transaction["type"])
    end

    def find_or_create_trade_entry(transaction)
      resolved_security_result = security_resolver.resolve(plaid_security_id: transaction["security_id"])

      unless resolved_security_result.security.present?
        Sentry.capture_exception(SecurityNotFoundError.new("Could not find security for plaid trade")) do |scope|
          scope.set_tags(plaid_account_id: plaid_account.id)
        end

        return # We can't process a non-cash transaction without a security
      end

      external_id = transaction["investment_transaction_id"]
      return if external_id.blank?

      quantity = derived_qty(transaction)
      price = trade_price(transaction)

      import_adapter.import_trade(
        external_id: external_id,
        security: resolved_security_result.security,
        quantity: quantity,
        price: price,
        amount: quantity * price,
        currency: transaction["iso_currency_code"],
        date: transaction["date"],
        name: transaction["name"],
        source: "plaid",
        activity_label: label_from_plaid_type(transaction)
      )
    end

    def find_or_create_cash_entry(transaction)
      external_id = transaction["investment_transaction_id"]
      return if external_id.blank?

      import_adapter.import_transaction(
        external_id: external_id,
        amount: transaction["amount"],
        currency: transaction["iso_currency_code"],
        date: transaction["date"],
        name: transaction["name"],
        source: "plaid",
        investment_activity_label: label_from_plaid_type(transaction)
      )
    end

    # A CD's principal coming back at maturity arrives as a plain cash deposit,
    # which would count as income.
    def cd_principal_payout?(transaction)
      transaction["type"] == "cash" && transaction["name"].to_s.include?("REDEMPTION PAYOUT")
    end

    def label_from_plaid_type(transaction)
      return "Exchange" if cd_principal_payout?(transaction)

      plaid_type = transaction["type"]&.downcase
      subtype_label = PLAID_SUBTYPE_TO_LABEL.dig(plaid_type, transaction["subtype"]&.downcase)
      return subtype_label if subtype_label
      return unmapped_cash_label(transaction) if plaid_type == "cash"

      PLAID_TYPE_TO_LABEL[plaid_type] || "Other"
    end

    # Left unlabelled so the adapter can label it from the name, except where
    # that name reads as a contribution: Plaid sorts contributions into their
    # own subtype, so a 401k-style name under any other cash subtype, such as
    # a distribution, is not one.
    def unmapped_cash_label(transaction)
      "Other" if import_adapter.detect_activity_label(transaction["name"], transaction["amount"]) == "Contribution"
    end

    def transactions
      plaid_account.raw_holdings_payload&.dig("transactions") || []
    end

    # Derived from the amount because some bond and CD prices are quoted as a
    # percent of par, which makes quantity * price 100x too large.
    def trade_price(transaction)
      amount, quantity, price = transaction.values_at("amount", "quantity", "price").map(&:to_d)
      return transaction["price"] if transaction["amount"].nil? || quantity.zero? || price.zero?

      amount.abs / quantity.abs
    end

    # Plaid unfortunately returns incorrect signage on some `quantity` values. They claim all "sell" transactions
    # are negative signage, but we have found multiple instances of production data where this is not the case.
    #
    # This method attempts to use several Plaid data points to derive the true quantity with the correct signage.
    def derived_qty(transaction)
      reported_qty = transaction["quantity"]
      abs_qty = reported_qty.abs

      if transaction["type"] == "sell" || transaction["amount"] < 0
        -abs_qty
      elsif transaction["type"] == "buy" || transaction["amount"] > 0
        abs_qty
      else
        reported_qty
      end
    end
end
