module Family::AutoTransferMatchable
  # The "Transfer?" hint in the transaction list is unprompted, so its window
  # is much narrower than that of the dialog it opens.
  TRANSFER_HINT_DATE_WINDOW = 2

  # A run skipped because the family's lock is held queues one retry for this
  # long after. The guard against queuing another expires before the retry is
  # due, so a retry that is itself skipped can always queue the next one; a
  # skip in the last few seconds may add a second retry, never a pile of them.
  AUTO_MATCH_RETRY_WAIT = 1.minute
  AUTO_MATCH_RETRY_GUARD_TTL = 50.seconds

  # A match from a date follows chains of shared legs this many steps out
  # (two queries each) before it matches the whole history instead.
  AUTO_MATCH_WINDOW_MAX_STEPS = 5

  # An 8-digit run in one of these shapes reads as a 19xx/20xx date
  # (YYYYMMDD, DDMMYYYY or MMDDYYYY), not a bank reference (reference_match_sql).
  REFERENCE_DATE_PATTERN = [
    "(19|20)[0-9]{2}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])",
    "(0[1-9]|[12][0-9]|3[01])(0[1-9]|1[0-2])(19|20)[0-9]{2}",
    "(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])(19|20)[0-9]{2}"
  ].join("|").freeze

  def transfer_match_candidates(
    date_window: 4,
    inflow_transaction_id: nil,
    outflow_transaction_id: nil,
    account_id: nil,
    transaction_ids: nil,
    include_rejected: true,
    exclude_same_connection_pairs: false,
    on_or_after: nil
  )
    date_window = coerce_transfer_match_date_window!(date_window)
    window_start, window_end = transfer_match_window(transaction_ids, date_window) if transaction_ids.present?
    window_start = transfer_match_window_start(window_start, on_or_after, date_window) if on_or_after

    Entry.find_by_sql([
      transfer_match_candidates_sql,
      {
        date_window:,
        family_id: id,
        inflow_transaction_id:,
        outflow_transaction_id:,
        account_id:,
        filter_transaction_ids: !transaction_ids.nil?,
        # IN () is invalid SQL, so an empty list binds a NULL that matches nothing.
        transaction_ids: transaction_ids.presence || [ nil ],
        window_start:,
        window_end:,
        on_or_after: on_or_after&.to_date,
        include_rejected:,
        exclude_same_connection_pairs:
      }
    ])
  end

  # Which of `transactions` have a likely transfer counterpart, so the
  # transaction list can point the user to the "match as transfer" dialog.
  #
  # @return [Set<String>] ids of the given transactions that have a candidate
  def transaction_ids_with_transfer_candidates(transactions)
    page_ids = transactions.map(&:id).to_set

    transfer_hint_candidates(transactions).each_with_object(Set.new) do |candidate, ids|
      [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ].each { |id| ids << id if page_ids.include?(id) }
    end
  end

  # Both sides of every pair the "Transfer?" hint offers for any of
  # `transactions`: rows that show the hint once these transactions are free
  # to pair, such as after a match between them was rejected.
  #
  # @return [Set<String>] transaction ids, including ones outside `transactions`
  def transfer_hint_pair_ids(transactions)
    transfer_hint_candidates(transactions).each_with_object(Set.new) do |candidate, ids|
      ids << candidate.inflow_transaction_id << candidate.outflow_transaction_id
    end
  end

  # "Not a transfer" on a hint: rejects every pair the hint offered for this
  # transaction, the same record a rejected auto-match leaves behind, so neither
  # the hint nor the automatic matcher suggests them again. The manual dialog
  # still lists them.
  def dismiss_transfer_hint!(transaction)
    RejectedTransfer.transaction do
      transfer_hint_candidates([ transaction ]).each do |candidate|
        RejectedTransfer.find_or_create_by!(
          inflow_transaction_id: candidate.inflow_transaction_id,
          outflow_transaction_id: candidate.outflow_transaction_id
        )
      end
    end
  end

  # With `on_or_after`, only pairs with a leg on or after that date are
  # matched (both legs then lie within the date window before it), for a sync
  # that changed nothing earlier. Without it, the whole history is matched.
  def auto_match_transfers!(account: nil, on_or_after: nil)
    return if auto_match_transfers_disabled?

    # Track which transactions we've already matched to avoid duplicates
    used_transaction_ids = Set.new
    created_transfers = []

    Transfer.transaction do
      # One run per family at a time, taken before candidates are selected: two
      # runs that each want the same leg would otherwise lock the same rows in
      # opposite orders and deadlock. A run that finds the lock held
      # is skipped rather than queued behind it: the run holding it already
      # covers its own account but not a pair only this run would see, and
      # waiting could stall a caller that holds row locks of its own. So the
      # skipped run queues a family-wide one for shortly after.
      unless lock_auto_match_transfers!
        queue_auto_match_transfers_retry
        next
      end

      match_options = {
        account_id: account&.id,
        include_rejected: false,
        # Only pair accounts that at least one member can write to on both sides, so
        # someone can always confirm or reject the match.
        # Pairs a provider already links from its own feed, such as two balances
        # of one connection (Provider::Base.auto_match_exclusion_sql), are never
        # guessed here; the manual dialog still offers them.
        exclude_same_connection_pairs: true
      }
      candidates = transfer_match_candidates(**match_options, on_or_after:).to_a
      if on_or_after
        window_pairs = candidates.map { |candidate| transfer_match_legs(candidate) }.to_set
        candidates = transfer_match_candidates_around(candidates, match_options)
        # A chain too long to follow is matched in full instead.
        unless candidates
          window_pairs = nil
          candidates = transfer_match_candidates(**match_options).to_a
        end
      end

      candidates.each do |match|
        next if used_transaction_ids.include?(match.inflow_transaction_id) ||
               used_transaction_ids.include?(match.outflow_transaction_id)
        # A pair outside the window is not matched here, but a full match
        # would take it ahead of the window's lower-ranked pairs, so it
        # holds its legs.
        if window_pairs && !window_pairs.include?(transfer_match_legs(match))
          used_transaction_ids.merge(transfer_match_legs(match))
          next
        end

        # Skip this candidate when the transfer for this exact pair was not created
        # (a concurrent sync claimed one of the transactions for a different pairing).
        # A created transfer stays pending and leaves the transaction kinds untouched
        # until the user confirms it (Transfer#confirm!).
        transfer = find_or_create_transfer!(match)
        next unless transfer

        created_transfers << transfer if transfer.previously_new_record?
        used_transaction_ids << match.inflow_transaction_id
        used_transaction_ids << match.outflow_transaction_id
      end
    end
  end

  private
    # Several runs skipped together (one per account of a provider sync) queue
    # one retry between them. The guard is explicit because sidekiq-unique-jobs'
    # lock options don't take effect on ActiveJob jobs here.
    def queue_auto_match_transfers_retry
      queued = Sidekiq.redis do |conn|
        conn.call("SET", auto_match_retry_guard_key, "1", "NX", "EX", AUTO_MATCH_RETRY_GUARD_TTL.to_i)
      end
      AutoMatchTransfersJob.set(wait: AUTO_MATCH_RETRY_WAIT).perform_later(self) if queued
    end

    def auto_match_retry_guard_key
      "auto_match_transfers:retry:#{id}"
    end

    # True when this transaction now holds the family's auto-match lock.
    def lock_auto_match_transfers!
      key = Digest::SHA1.hexdigest("auto_match_transfers:#{id}").to_i(16) % (2**63)
      locked = self.class.connection.exec_query(
        "SELECT pg_try_advisory_xact_lock($1) AS locked",
        "Auto Match Transfers Lock",
        [ ActiveRecord::Relation::QueryAttribute.new("key", key, ActiveRecord::Type::BigInteger.new) ]
      ).rows.first&.first
      ActiveModel::Type::Boolean.new.cast(locked)
    end

    # A match from a date leaves out pairs with both legs before that date.
    # One of them can rank ahead of a pair in the window that shares a leg
    # with it (a closer pair), and a full match would take it first. Whether it does depends in
    # turn on the pairs sharing its other leg, so this follows shared legs
    # until no new leg turns up and returns every pair reached, the window's
    # own included, in the order a full match takes them. Each step costs two
    # queries, so after AUTO_MATCH_WINDOW_MAX_STEPS it gives up and returns nil.
    def transfer_match_candidates_around(candidates, match_options)
      leg_ids = candidates.flat_map { |candidate| transfer_match_legs(candidate) }.to_set
      return candidates if leg_ids.empty?

      AUTO_MATCH_WINDOW_MAX_STEPS.times do
        candidates = transfer_match_candidates(**match_options, transaction_ids: leg_ids.to_a).to_a
        reached = leg_ids | candidates.flat_map { |candidate| transfer_match_legs(candidate) }
        return candidates if reached.size == leg_ids.size

        leg_ids = reached
      end
      nil
    end

    def transfer_match_legs(candidate)
      [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ]
    end

    # The hint's candidate pairs for `transactions`: the narrower hint
    # window, no rejected pairs, both legs in the same category (or both
    # uncategorized, since a categorized purchase against an income is not a
    # transfer), and `user` able to write to both accounts
    # (TransferMatchesController#create requires that).
    def transfer_hint_candidates(transactions)
      unmatched_ids = transactions.reject { |transaction| transaction.transfer? || transaction.transfer.present? }.map(&:id)
      return [] if unmatched_ids.empty?

      candidates = transfer_match_candidates(
        date_window: TRANSFER_HINT_DATE_WINDOW,
        transaction_ids: unmatched_ids,
        include_rejected: false
      ).to_a
      return [] if candidates.empty?

      leg_ids = candidates.flat_map { |candidate| [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ] }
      category_ids = Transaction.where(id: leg_ids).pluck(:id, :category_id).to_h

      candidates.select { |candidate| category_ids[candidate.inflow_transaction_id] == category_ids[candidate.outflow_transaction_id] }
    end

    # Create the transfer for a matched candidate, tolerating a concurrent sync
    # that already inserted the same pair.
    #
    # The insert runs in its own savepoint (requires_new: true). On PostgreSQL a
    # failed statement aborts the entire surrounding transaction, so rescuing a
    # RecordNotUnique raised by find_or_create_by! is not enough on its own: the
    # next write would fail with PG::InFailedSqlTransaction and the remaining
    # candidates would be silently dropped. Isolating the insert in a savepoint
    # rolls back only the failed statement, leaving the outer transaction healthy.
    def find_or_create_transfer!(match)
      Transfer.transaction(requires_new: true) do
        Transfer.find_or_create_by!(
          inflow_transaction_id: match.inflow_transaction_id,
          outflow_transaction_id: match.outflow_transaction_id,
        )
      end
    rescue ActiveRecord::RecordNotUnique
      # The composite unique index rejected the insert because this exact
      # (inflow, outflow) pair was committed concurrently between our find and our
      # insert. Return that committed row; if it is somehow absent, return nil so the
      # caller skips rather than marking a transaction with no Transfer behind it.
      existing_transfer(match)
    rescue ActiveRecord::RecordInvalid => e
      # The same race surfaces through the per-column uniqueness validation. Re-raise
      # anything that is not a :taken on the transfer's transaction ids...
      raise unless %i[inflow_transaction_id outflow_transaction_id].any? { |attr| e.record.errors.of_kind?(attr, :taken) }
      # ...and even for :taken, only accept it once the exact (inflow, outflow) row is
      # confirmed present; otherwise the :taken came from a different pairing.
      existing_transfer(match)
    end

    # The committed transfer for this exact candidate pair, or nil if none exists.
    def existing_transfer(match)
      Transfer.find_by(
        inflow_transaction_id: match.inflow_transaction_id,
        outflow_transaction_id: match.outflow_transaction_id,
      )
    end

    # Both legs of any pair that touches one of `transaction_ids` lie within
    # `date_window` days of that transaction, so within the ids' date span
    # widened by the window. The id filter spans both legs and only applies
    # once pairs are formed; this range narrows each leg before the join and
    # drops no pair the id filter would keep. nil when none of the ids exist.
    def transfer_match_window(transaction_ids, date_window)
      first, last = Entry.where(entryable_type: "Transaction", entryable_id: transaction_ids)
                         .pick(Arel.sql("MIN(entries.date)"), Arel.sql("MAX(entries.date)"))
      [ first - date_window, last + date_window ] if first
    end

    # A pair with a leg on or after `on_or_after` has its other leg at most
    # `date_window` days earlier, so both legs start there at the latest.
    def transfer_match_window_start(window_start, on_or_after, date_window)
      earliest = on_or_after.to_date - date_window
      window_start ? [ window_start, earliest ].max : earliest
    end

    def coerce_transfer_match_date_window!(value)
      Integer(value)
    rescue ArgumentError, TypeError
      raise ArgumentError, "date_window must be an integer"
    end

    # With :exclude_same_connection_pairs, drops pairs that any registered provider
    # adapter excludes through Provider::Base.auto_match_exclusion_sql. Only auto_match_transfers! sets it (see the comment there);
    # the manual "match as transfer" dialog leaves it off.
    def provider_exclusion_condition_sql
      exclusions = Provider::Factory.registered_adapters.filter_map do |adapter|
        adapter.auto_match_exclusion_sql("inflow_accounts", "outflow_accounts")
      end
      return "TRUE" if exclusions.empty?

      "(:exclude_same_connection_pairs = FALSE OR NOT (#{exclusions.map { |sql| "(#{sql})" }.join(" OR ")}))"
    end

    # Pairs whose descriptions share a bank reference (reference_match_sql) come
    # before a closer date.
    #
    # NOTE: this is passed through `.squish`, which collapses all whitespace (including
    # newlines) into single spaces -- a `--` SQL line comment anywhere in this heredoc would
    # swallow the remainder of the query. Put explanatory comments here in Ruby instead.
    def transfer_match_candidates_sql
      provider_exclusion_condition = provider_exclusion_condition_sql
      reference_match = reference_match_sql

      <<~SQL.squish
        SELECT transfer_match_candidates.*
        FROM (
          SELECT
            inflow_candidates.entryable_id AS inflow_transaction_id,
            outflow_candidates.entryable_id AS outflow_transaction_id,
            ABS(inflow_candidates.date - outflow_candidates.date) AS date_diff,
            #{reference_match} AS reference_match,
            rejected_transfers.id AS rejected_transfer_id
          FROM entries inflow_candidates
          JOIN accounts inflow_accounts ON inflow_accounts.id = inflow_candidates.account_id
          JOIN entries outflow_candidates ON (
            outflow_candidates.entryable_type = 'Transaction' AND
            outflow_candidates.excluded = FALSE AND
            outflow_candidates.amount > 0 AND
            outflow_candidates.account_id <> inflow_candidates.account_id AND
            outflow_candidates.date BETWEEN inflow_candidates.date - :date_window AND inflow_candidates.date + :date_window AND
            outflow_candidates.amount = -inflow_candidates.amount
          )
          JOIN accounts outflow_accounts ON outflow_accounts.id = outflow_candidates.account_id
          LEFT JOIN transfers existing_transfers ON (
            existing_transfers.inflow_transaction_id = inflow_candidates.entryable_id OR
            existing_transfers.outflow_transaction_id = outflow_candidates.entryable_id
          )
          LEFT JOIN rejected_transfers ON (
            rejected_transfers.inflow_transaction_id = inflow_candidates.entryable_id AND
            rejected_transfers.outflow_transaction_id = outflow_candidates.entryable_id
          )
          WHERE
            inflow_candidates.entryable_type = 'Transaction' AND
            inflow_candidates.excluded = FALSE AND
            inflow_candidates.amount < 0 AND
            inflow_accounts.family_id = :family_id AND
            outflow_accounts.family_id = :family_id AND
            inflow_accounts.status IN ('draft', 'active') AND
            outflow_accounts.status IN ('draft', 'active') AND
            existing_transfers.id IS NULL AND
            (:account_id IS NULL OR inflow_candidates.account_id = :account_id OR outflow_candidates.account_id = :account_id) AND
            (:inflow_transaction_id IS NULL OR inflow_candidates.entryable_id = :inflow_transaction_id) AND
            (:outflow_transaction_id IS NULL OR outflow_candidates.entryable_id = :outflow_transaction_id) AND
            (:filter_transaction_ids = FALSE OR inflow_candidates.entryable_id IN (:transaction_ids) OR outflow_candidates.entryable_id IN (:transaction_ids)) AND
            (:window_start IS NULL OR (inflow_candidates.date >= :window_start AND outflow_candidates.date >= :window_start)) AND
            (:window_end IS NULL OR (inflow_candidates.date <= :window_end AND outflow_candidates.date <= :window_end)) AND
            (:on_or_after IS NULL OR inflow_candidates.date >= :on_or_after OR outflow_candidates.date >= :on_or_after) AND
            (:include_rejected = TRUE OR rejected_transfers.id IS NULL) AND
            #{provider_exclusion_condition}
        ) transfer_match_candidates
        ORDER BY
          transfer_match_candidates.reference_match DESC,
          transfer_match_candidates.date_diff ASC,
          transfer_match_candidates.inflow_transaction_id ASC,
          transfer_match_candidates.outflow_transaction_id ASC
      SQL
    end

    # 1 when the inflow's description holds a run of at least 8 digits that is also
    # a whole digit run in the outflow's description, else 0. Many banks print the
    # same transfer reference on both legs. Shorter runs are too often amounts or
    # short dates, and matching only whole runs keeps a reference from matching a
    # slice of a card number. An 8-digit run that reads as a 19xx/20xx date
    # (YYYYMMDD, DDMMYYYY or MMDDYYYY) is a value date, which every transfer that
    # day may carry, so it doesn't count. regexp_matches returns a set, so it
    # stays inside EXISTS to keep one row per pair.
    def reference_match_sql
      <<~SQL.squish
        CASE WHEN EXISTS (
          SELECT 1 FROM regexp_matches(inflow_candidates.name, '[0-9]{8,}', 'g') AS inflow_references(token)
          WHERE
            inflow_references.token[1] !~ '^(#{REFERENCE_DATE_PATTERN})$' AND
            outflow_candidates.name ~ ('(^|[^0-9])' || inflow_references.token[1] || '([^0-9]|$)')
        ) THEN 1 ELSE 0 END
      SQL
    end
end
