require "test_helper"

class Family::AutoTransferMatchableTest < ActiveSupport::TestCase
  include EntriesTestHelper
  include LedgerTestingHelper
  include ActiveJob::TestHelper

  setup do
    @family = families(:dylan_family)
    @depository = accounts(:depository)
    @credit_card = accounts(:credit_card)
    # A manual account with no fixture transfers to or from @depository
    @savings = accounts(:savings)
  end

  test "auto-matches transfers" do
    outflow_entry = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_difference -> { Transfer.count } => 1 do
      @family.auto_match_transfers!
    end
  end

  # Candidates for a page of transactions are searched within the page's date
  # span widened by the match window, so a counterpart at the far edge of the
  # window, outside the page's own dates, must still be found -- on either side.
  test "candidates for given transactions reach a counterpart at the edge of the window" do
    outflow = create_transaction(date: Date.new(2026, 3, 10), account: @depository, amount: 432.10)
    early_inflow = create_transaction(date: Date.new(2026, 3, 6), account: @credit_card, amount: -432.10)
    late_inflow = create_transaction(date: Date.new(2026, 3, 14), account: @savings, amount: -432.10)
    beyond = create_transaction(date: Date.new(2026, 3, 15), account: @savings, amount: -432.10)

    pairs = @family.transfer_match_candidates(date_window: 4, transaction_ids: [ outflow.entryable_id ])
      .map { |candidate| [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ] }

    assert_includes pairs, [ early_inflow.entryable_id, outflow.entryable_id ]
    assert_includes pairs, [ late_inflow.entryable_id, outflow.entryable_id ]
    assert_not_includes pairs, [ beyond.entryable_id, outflow.entryable_id ], "five days apart is outside a four-day window"
  end

  # A sync from a date on changed nothing earlier, so only pairs with a leg on
  # or after that date are matched; the other leg may lie up to the date
  # window before it.
  test "matching from a date skips older pairs and reaches back by the date window" do
    on_or_after = Date.new(2026, 3, 10)
    old_outflow = create_transaction(date: Date.new(2026, 2, 1), account: @depository, amount: 210)
    old_inflow = create_transaction(date: Date.new(2026, 2, 2), account: @credit_card, amount: -210)
    new_outflow = create_transaction(date: Date.new(2026, 3, 11), account: @depository, amount: 320)
    early_inflow = create_transaction(date: Date.new(2026, 3, 7), account: @credit_card, amount: -320)
    # Both legs inside the reach-back days, neither on or after the date.
    band_inflow = create_transaction(date: Date.new(2026, 3, 8), account: @depository, amount: -150)
    band_outflow = create_transaction(date: Date.new(2026, 3, 7), account: @savings, amount: 150)

    @family.auto_match_transfers!(account: @depository, on_or_after: on_or_after)

    assert Transfer.exists?(inflow_transaction_id: early_inflow.entryable_id, outflow_transaction_id: new_outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: band_inflow.entryable_id), "a pair with no leg on or after the date is left alone"
    assert_not Transfer.exists?(inflow_transaction_id: old_inflow.entryable_id), "a pair before the window is left to a full match"

    @family.auto_match_transfers!(account: @depository)

    assert Transfer.exists?(inflow_transaction_id: old_inflow.entryable_id, outflow_transaction_id: old_outflow.entryable_id)
    assert Transfer.exists?(inflow_transaction_id: band_inflow.entryable_id, outflow_transaction_id: band_outflow.entryable_id)
  end

  # A chain of equal amounts: the older outflow's closest inflow sits two
  # steps from the window. A full match pairs the older outflow with it, so
  # the closer inflow is left to the new outflow; a match from the date must
  # follow the chain that far to do the same.
  test "matching from a date follows a chain of shared legs like a full match" do
    on_or_after = 6.days.ago.to_date
    new_outflow = create_transaction(date: on_or_after, account: @depository, amount: 500)
    close_inflow = create_transaction(date: on_or_after - 3, account: @credit_card, amount: -500)
    far_inflow = create_transaction(date: on_or_after + 4, account: @credit_card, amount: -500)
    old_outflow = create_transaction(date: on_or_after - 5, account: @depository, amount: 500)
    old_inflow = create_transaction(date: on_or_after - 5, account: @credit_card, amount: -500)

    @family.auto_match_transfers!(account: @depository, on_or_after: on_or_after)

    assert Transfer.exists?(inflow_transaction_id: close_inflow.entryable_id, outflow_transaction_id: new_outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: far_inflow.entryable_id)
    assert_not Transfer.exists?(outflow_transaction_id: old_outflow.entryable_id), "the older pair is left to a full match"

    @family.auto_match_transfers!(account: @depository)

    assert Transfer.exists?(inflow_transaction_id: old_inflow.entryable_id, outflow_transaction_id: old_outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: far_inflow.entryable_id)
  end

  test "matching from a date matches in full when a chain is too long to follow" do
    on_or_after = 6.days.ago.to_date
    new_outflow = create_transaction(date: on_or_after, account: @depository, amount: 500)
    close_inflow = create_transaction(date: on_or_after - 3, account: @credit_card, amount: -500)
    old_outflow = create_transaction(date: on_or_after - 5, account: @depository, amount: 500)
    old_inflow = create_transaction(date: on_or_after - 5, account: @credit_card, amount: -500)

    with_window_max_steps(1) do
      @family.auto_match_transfers!(account: @depository, on_or_after: on_or_after)
    end

    assert Transfer.exists?(inflow_transaction_id: close_inflow.entryable_id, outflow_transaction_id: new_outflow.entryable_id)
    assert Transfer.exists?(inflow_transaction_id: old_inflow.entryable_id, outflow_transaction_id: old_outflow.entryable_id), "the full match also takes the older pair"
  end

  # Two inflows tie on rank and distance; both runs pick the same one, so a
  # match from a date agrees with a full match.
  test "a windowed and a full match break a tie the same way" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflows = Array.new(2) { create_transaction(date: 1.day.ago.to_date, account: @credit_card, amount: -500) }
    first_inflow_id = inflows.map(&:entryable_id).min

    @family.auto_match_transfers!(account: @depository, on_or_after: Date.current)
    windowed = Transfer.find_by!(outflow_transaction_id: outflow.entryable_id).inflow_transaction_id
    Transfer.where(outflow_transaction_id: outflow.entryable_id).delete_all
    @family.auto_match_transfers!(account: @depository)
    full = Transfer.find_by!(outflow_transaction_id: outflow.entryable_id).inflow_transaction_id

    assert_equal first_inflow_id, windowed
    assert_equal first_inflow_id, full
  end

  # A full match pairs the inflow with the closer older outflow first, so a
  # match from a date must not pair it with the newer outflow instead.
  test "matching from a date leaves a leg to a closer exact pair before the date" do
    old_outflow = create_transaction(date: 3.days.ago.to_date, account: @depository, amount: 500)
    inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500)
    new_outflow = create_transaction(date: Date.current, account: @depository, amount: 500)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!(account: @depository, on_or_after: Date.current)
    end

    @family.auto_match_transfers!(account: @depository)

    assert Transfer.exists?(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: old_outflow.entryable_id)
    assert_not Transfer.exists?(outflow_transaction_id: new_outflow.entryable_id)
  end

  test "matching from a date narrows the candidates for given transactions too" do
    outflow = create_transaction(date: Date.new(2026, 3, 10), account: @depository, amount: 432.10)
    early_inflow = create_transaction(date: Date.new(2026, 3, 6), account: @credit_card, amount: -432.10)
    late_inflow = create_transaction(date: Date.new(2026, 3, 14), account: @savings, amount: -432.10)

    pairs = @family.transfer_match_candidates(date_window: 4, transaction_ids: [ outflow.entryable_id ], on_or_after: Date.new(2026, 3, 12))
      .map { |candidate| [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ] }

    assert_includes pairs, [ late_inflow.entryable_id, outflow.entryable_id ]
    assert_not_includes pairs, [ early_inflow.entryable_id, outflow.entryable_id ]
  end

  test "auto-matched transfers wait for confirmation before changing transaction kinds" do
    outflow_entry = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: accounts(:investment), amount: -500)

    @family.auto_match_transfers!

    transfer = Transfer.find_by!(inflow_transaction_id: inflow_entry.entryable_id)
    assert transfer.pending?
    assert_equal "standard", outflow_entry.reload.entryable.kind
    assert_equal "standard", inflow_entry.reload.entryable.kind
    assert_nil outflow_entry.entryable.category
  end

  test "concurrent unique-index race does not abort the surrounding transaction" do
    outflow_entry = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: @credit_card, amount: -500)
    inflow_id = inflow_entry.entryable_id

    # A separate matched pair whose transfer already exists, standing in for the
    # row a concurrent sync committed first. Colliding with its unique index gives
    # us a genuine failing INSERT (not a synthetic raise) -- only that aborts the
    # PostgreSQL transaction, so only that reproduces the bug.
    rival_out = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 250)
    rival_in = create_transaction(date: Date.current, account: @credit_card, amount: -250)
    rival = Transfer.create!(inflow_transaction_id: rival_in.entryable_id, outflow_transaction_id: rival_out.entryable_id)

    # A second, non-conflicting candidate: matching must CONTINUE past the skipped
    # collision and still create this transfer.
    good_out = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 700)
    good_in = create_transaction(date: Date.current, account: @credit_card, amount: -700)

    original = Transfer.method(:find_or_create_by!)
    Transfer.singleton_class.send(:define_method, :find_or_create_by!) do |attributes|
      if attributes[:inflow_transaction_id] == inflow_id
        insert!({ inflow_transaction_id: rival.inflow_transaction_id, outflow_transaction_id: rival.outflow_transaction_id })
      else
        original.call(attributes)
      end
    end

    begin
      assert_nothing_raised { @family.auto_match_transfers! }
    ensure
      Transfer.singleton_class.send(:remove_method, :find_or_create_by!)
    end

    inflow_entry.reload
    outflow_entry.reload

    # The collision was with a DIFFERENT pair (the rival), so no Transfer exists for
    # THIS pair: the match is skipped, not marked. The savepoint kept the surrounding
    # transaction healthy (no abort asserted above).
    assert_nil Transfer.find_by(inflow_transaction_id: inflow_id, outflow_transaction_id: outflow_entry.entryable_id)
    refute_equal "funds_movement", inflow_entry.entryable.kind

    # ...and matching did not stop at the skip: the non-conflicting candidate was
    # still created.
    assert Transfer.exists?(inflow_transaction_id: good_in.entryable_id, outflow_transaction_id: good_out.entryable_id)
  end

  test "a :taken on one column from a different pairing is skipped, not marked" do
    outflow_entry = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    # A concurrent sync matched this inflow to a DIFFERENT outflow, so the per-column
    # uniqueness validation raises :taken on inflow_transaction_id -- but no Transfer
    # exists for THIS (inflow, outflow) pair.
    invalid = Transfer.new(inflow_transaction_id: inflow_entry.entryable_id, outflow_transaction_id: outflow_entry.entryable_id)
    invalid.errors.add(:inflow_transaction_id, :taken)
    Transfer.stubs(:find_or_create_by!).raises(ActiveRecord::RecordInvalid.new(invalid))

    assert_nothing_raised { @family.auto_match_transfers! }

    inflow_entry.reload
    outflow_entry.reload

    # No Transfer was created for this pair, so neither transaction may be marked.
    assert_nil Transfer.find_by(inflow_transaction_id: inflow_entry.entryable_id, outflow_transaction_id: outflow_entry.entryable_id)
    refute_equal "funds_movement", inflow_entry.entryable.kind
    refute_equal "cc_payment", outflow_entry.entryable.kind
  end

  test "non-uniqueness validation failure during matching is not swallowed" do
    create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @credit_card, amount: -500)

    # A genuine (non-race) validation failure must surface, not be skipped silently.
    invalid = Transfer.new
    invalid.errors.add(:base, :different_accounts)
    Transfer.stubs(:find_or_create_by!).raises(ActiveRecord::RecordInvalid.new(invalid))

    assert_raises(ActiveRecord::RecordInvalid) { @family.auto_match_transfers! }
  end

  # Banks often print one reference on both legs of a transfer. Among equal
  # candidates the one whose description shares it is the real counterpart.
  [ 0, 1, 2 ].each do |position|
    test "the candidate sharing a bank reference wins a tie (counterpart created #{position + 1} of 3)" do
      outflow = create_transaction(date: Date.current, account: @depository, amount: 500, name: "IB TRANSFER 40000002 TO CARD")
      references = [ "40000001", "40000003" ].insert(position, "40000002")
      inflows = references.map do |reference|
        create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER #{reference} FROM SAVINGS")
      end

      @family.auto_match_transfers!

      assert Transfer.exists?(inflow_transaction_id: inflows[position].entryable_id, outflow_transaction_id: outflow.entryable_id)
    end
  end

  test "a shared bank reference outranks a closer date within a match rank" do
    outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500, name: "IB TRANSFER 40000002 TO CARD")
    same_day_inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500, name: "TRANSFER 40000001 FROM SAVINGS")
    referenced_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER 40000002 FROM SAVINGS")

    @family.auto_match_transfers!

    assert Transfer.exists?(inflow_transaction_id: referenced_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: same_day_inflow.entryable_id)
  end

  # A value date printed on both legs is not a reference: every transfer that
  # day carries it.
  { "YYYYMMDD" => "20261216", "DDMMYYYY" => "16122026", "MMDDYYYY" => "12162026" }.each do |format, date|
    test "an eight-digit #{format} date is not a bank reference" do
      outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500, name: "IB TRANSFER VALUE #{date}")
      same_day_inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500, name: "TRANSFER FROM SAVINGS")
      later_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "DIRECT CREDIT #{date}")

      @family.auto_match_transfers!

      assert Transfer.exists?(inflow_transaction_id: same_day_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
      assert_not Transfer.exists?(inflow_transaction_id: later_inflow.entryable_id)
    end
  end

  # Just outside a date's ranges, and a longer run that only contains a date.
  { "an eight-digit run just outside a date's ranges" => "20261316", "a ten-digit run containing a date" => "1020261216" }.each do |label, reference|
    test "#{label} still counts as a bank reference" do
      outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500, name: "IB TRANSFER #{reference} TO CARD")
      same_day_inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500, name: "TRANSFER FROM SAVINGS")
      referenced_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER #{reference} FROM SAVINGS")

      @family.auto_match_transfers!

      assert Transfer.exists?(inflow_transaction_id: referenced_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
      assert_not Transfer.exists?(inflow_transaction_id: same_day_inflow.entryable_id)
    end
  end

  test "a shared run of seven digits is not a bank reference" do
    outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500, name: "IB TRANSFER 4000002 TO CARD")
    same_day_inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500, name: "TRANSFER 4000001 FROM SAVINGS")
    later_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER 4000002 FROM SAVINGS")

    @family.auto_match_transfers!

    assert Transfer.exists?(inflow_transaction_id: same_day_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: later_inflow.entryable_id)
  end

  test "a reference that appears only inside a longer digit run is not shared" do
    outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500, name: "IB TRANSFER TO 1200400000021200")
    same_day_inflow = create_transaction(date: 2.days.ago.to_date, account: @credit_card, amount: -500, name: "TRANSFER 40000001 FROM SAVINGS")
    later_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER 40000002 FROM SAVINGS")

    @family.auto_match_transfers!

    assert Transfer.exists?(inflow_transaction_id: same_day_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
    assert_not Transfer.exists?(inflow_transaction_id: later_inflow.entryable_id)
  end

  test "a pair sharing two bank references is offered once" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500, name: "TRANSFER 40000002 REF 50000005")
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, name: "TRANSFER 40000002 REF 50000005")

    pairs = @family.transfer_match_candidates(outflow_transaction_id: outflow.entryable_id)
      .map { |candidate| [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ] }

    assert_equal [ [ inflow.entryable_id, outflow.entryable_id ] ], pairs
  end

  test "auto-matches a same-currency exact pair with different categories on a confirmed route" do
    confirm_transfer!(from: @depository, to: @savings)

    outflow = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 400, category: categories(:food_and_drink))
    inflow = create_transaction(date: Date.current, account: @savings, amount: -400, category: categories(:income))

    assert_difference -> { Transfer.count } => 1 do
      @family.auto_match_transfers!
    end
    assert Transfer.exists?(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
  end

  test "auto-matches a same-currency exact pair whose legs have different categories" do
    outflow = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500, category: categories(:food_and_drink))
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, category: categories(:income))

    assert_difference -> { Transfer.count } => 1 do
      @family.auto_match_transfers!
    end
    assert Transfer.exists?(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
  end

  test "a pending same-currency match is not displaced by another exact match" do
    link_account!(@depository)
    link_account!(@credit_card)

    outflow = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 400)
    first_inflow = create_transaction(date: 1.day.ago.to_date, account: @credit_card, amount: -400)
    @family.auto_match_transfers!
    first = Transfer.find_by!(inflow_transaction_id: first_inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)

    create_transaction(date: Date.current, account: @credit_card, amount: -400)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end

    assert Transfer.exists?(first.id)
  end

  test "a transfer committed for the exact pair after selection counts as the match" do
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -250)
    outflow = create_transaction(date: Date.current, account: @depository, amount: 250)
    candidate = @family.transfer_match_candidates(include_rejected: false).to_a
      .find { |row| row.inflow_transaction_id == inflow.entryable_id && row.outflow_transaction_id == outflow.entryable_id }
    assert candidate

    # Committed by a concurrent run between the candidate query and the insert.
    committed = Transfer.create!(inflow_transaction: inflow.entryable, outflow_transaction: outflow.entryable)

    assert_equal committed, @family.send(:find_or_create_transfer!, candidate)
  end

  test "auto-matching skips the run when another run holds the family's lock" do
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -250)
    outflow = create_transaction(date: Date.current, account: @depository, amount: 250)
    @family.stubs(:lock_auto_match_transfers!).returns(false)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
    assert_not Transfer.exists?(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)
  end

  test "a run skipped because the family's lock is held queues a family-wide retry" do
    family = Family.create!(name: "Retry", currency: "USD")
    family.stubs(:lock_auto_match_transfers!).returns(false)

    assert_enqueued_with(job: AutoMatchTransfersJob, args: [ family ]) do
      family.auto_match_transfers!
    end
  end

  # Fresh families, so parallel workers sharing Redis never share a key.
  test "runs skipped together queue one retry per family" do
    family = Family.create!(name: "Retry", currency: "USD")
    other_family = Family.create!(name: "Other retry", currency: "USD")
    [ family, other_family ].each do |f|
      Sidekiq.redis { |conn| conn.call("DEL", f.send(:auto_match_retry_guard_key)) }
      f.stubs(:lock_auto_match_transfers!).returns(false)
    end

    assert_enqueued_jobs 2, only: AutoMatchTransfersJob do
      3.times { family.auto_match_transfers! }
      other_family.auto_match_transfers!
    end
    assert_equal [ [ family ], [ other_family ] ],
      enqueued_jobs.select { |job| job["job_class"] == "AutoMatchTransfersJob" }.map { |job| ActiveJob::Arguments.deserialize(job["arguments"]) }
  end

  test "auto-matching takes the family's lock before it selects candidates" do
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      @family.auto_match_transfers!
    end

    lock_at = statements.index { |sql| sql.include?("pg_try_advisory_xact_lock") }
    select_at = statements.index { |sql| sql.include?("transfer_match_candidates") }
    assert lock_at, "expected a per-family advisory lock that doesn't wait"
    assert select_at, "expected the candidate query to run"
    assert_operator lock_at, :<, select_at
  end

  # In this scenario, our matching logic should find 4 potential matches.  These matches should be ranked based on
  # days apart, then de-duplicated so that we aren't auto-matching the same transaction across multiple transfers.
  test "when 2 options exist, only auto-match one at a time, ranked by days apart" do
    yesterday_outflow = create_transaction(date: 1.day.ago.to_date, account: @depository, amount: 500)
    yesterday_inflow = create_transaction(date: 1.day.ago.to_date, account: @credit_card, amount: -500)

    today_outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    today_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_difference -> { Transfer.count } => 2 do
      @family.auto_match_transfers!
    end
  end

  test "does not auto-match any transfers that have been rejected by user already" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    RejectedTransfer.create!(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
  end

  test "does not consider inactive accounts when matching transfers" do
    @depository.disable!

    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end

    create_transaction(date: Date.current, account: @depository, amount: 700)
    create_transaction(date: Date.current, account: @credit_card, amount: -700, excluded: true)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
  end

  test "does not consider excluded entries when matching transfers" do
    create_transaction(date: Date.current, account: @depository, amount: 500, excluded: true)
    create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
  end

  test "account-scoped auto-matching only considers pairs touching that account" do
    depository_outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    credit_card_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    connected_outflow = create_transaction(date: Date.current, account: accounts(:connected), amount: 700)
    savings_inflow = create_transaction(date: Date.current, account: @savings, amount: -700)

    assert_difference -> { Transfer.count }, 1 do
      @family.auto_match_transfers!(account: @depository)
    end

    Transfer.find_by!(
      inflow_transaction_id: credit_card_inflow.entryable_id,
      outflow_transaction_id: depository_outflow.entryable_id
    )
    assert_nil Transfer.find_by(inflow_transaction_id: savings_inflow.entryable_id, outflow_transaction_id: connected_outflow.entryable_id)

    assert_difference -> { Transfer.count }, 1 do
      @family.auto_match_transfers!(account: accounts(:connected))
    end
  end

  test "auto-matches across owners when a member can write to both accounts" do
    # family_member owns the savings account and has full_control on the depository
    @savings.update!(owner: users(:family_member))

    create_transaction(date: Date.current, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @savings, amount: -500)

    assert_difference -> { Transfer.count }, 1 do
      @family.auto_match_transfers!
    end
  end

  test "auto-matches an owner-less account against one a member can write to" do
    # owner_id is nullified when the owner is removed; update! would reassign one
    @savings.update_column(:owner_id, nil)

    create_transaction(date: Date.current, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @savings, amount: -500)

    assert_difference -> { Transfer.count }, 1 do
      @family.auto_match_transfers!
    end
  end

  test "does not match transactions outside the 4-day window" do
    create_transaction(date: 10.days.ago.to_date, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
  end

  test "the transfer candidate date window must be a number" do
    assert_raises(ArgumentError) { @family.transfer_match_candidates(date_window: "soon") }
    assert_raises(ArgumentError) { @family.transfer_match_candidates(date_window: nil) }
  end

  test "confirmed auto-match from cash to investment assigns investment contribution category" do
    investment = accounts(:investment)
    outflow_entry = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: investment, amount: -500)

    auto_match_and_confirm_transfers!

    outflow_entry.reload

    category = @family.investment_contributions_category
    assert_equal category, outflow_entry.entryable.category
  end

  test "same-currency matching ignores amount-mismatched busy-window entries" do
    noise_transaction_ids = []

    25.times do |index|
      noise_outflow = create_transaction(date: Date.current, account: @depository, amount: 13_001 + index)
      noise_inflow = create_transaction(date: Date.current, account: @credit_card, amount: -(27_001 + index))

      noise_transaction_ids << noise_outflow.entryable_id
      noise_transaction_ids << noise_inflow.entryable_id
    end

    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    candidate_pairs = @family.transfer_match_candidates.map do |candidate|
      [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ]
    end

    assert_includes candidate_pairs, [ inflow.entryable_id, outflow.entryable_id ]

    noise_pairs = candidate_pairs.select do |inflow_transaction_id, outflow_transaction_id|
      noise_transaction_ids.include?(inflow_transaction_id) || noise_transaction_ids.include?(outflow_transaction_id)
    end

    assert_empty noise_pairs
  end

  test "manual transfer candidates list same-category counterparts first" do
    category = categories(:food_and_drink)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, category: category)
    closer = create_transaction(date: Date.current, account: @depository, amount: 500, category: categories(:income))
    same_category = create_transaction(date: 3.days.ago.to_date, account: @savings, amount: 500, category: category)

    candidates = inflow.transaction.transfer_match_candidates

    assert_equal [ same_category.entryable_id, closer.entryable_id ], candidates.map(&:outflow_transaction_id)
  end

  test "single transaction transfer candidates filter optimized relation aliases" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    outflow_candidates = outflow.transaction.transfer_match_candidates
    inflow_candidates = inflow.transaction.transfer_match_candidates

    assert_equal [ inflow.entryable_id ], outflow_candidates.map(&:inflow_transaction_id)
    assert_equal [ outflow.entryable_id ], inflow_candidates.map(&:outflow_transaction_id)
  end

  test "transaction_ids_with_transfer_candidates flags both legs of an unmatched pair" do
    outflow = create_transaction(date: 2.days.ago.to_date, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)
    lone = create_transaction(date: Date.current, account: @depository, amount: 77)

    ids = @family.transaction_ids_with_transfer_candidates(
      [ outflow.transaction, inflow.transaction, lone.transaction ]
    )

    assert_equal Set[outflow.entryable_id, inflow.entryable_id], ids
  end

  test "transaction_ids_with_transfer_candidates only looks at the given transactions" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @credit_card, amount: -500)
    create_transaction(date: Date.current, account: @depository, amount: 600)
    create_transaction(date: Date.current, account: @credit_card, amount: -600)

    ids = @family.transaction_ids_with_transfer_candidates([ outflow.transaction ])

    assert_equal Set[outflow.entryable_id], ids
  end

  test "transaction_ids_with_transfer_candidates skips matched and rejected pairs" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)
    RejectedTransfer.create!(inflow_transaction_id: inflow.entryable_id, outflow_transaction_id: outflow.entryable_id)

    matched_out = create_transaction(date: Date.current, account: @depository, amount: 900)
    matched_in = create_transaction(date: Date.current, account: @credit_card, amount: -900)
    Transfer.create!(inflow_transaction: matched_in.transaction, outflow_transaction: matched_out.transaction)

    transactions = [ outflow, inflow, matched_out, matched_in ].map(&:transaction)

    assert_empty @family.transaction_ids_with_transfer_candidates(transactions)
  end

  test "transaction_ids_with_transfer_candidates skips pairs whose legs carry different categories" do
    groceries = categories(:food_and_drink)
    other = categories(:income)
    purchase = create_transaction(date: Date.current, account: @depository, amount: 500, category: groceries)
    income = create_transaction(date: Date.current, account: @credit_card, amount: -500, category: other)
    half_out = create_transaction(date: Date.current, account: @depository, amount: 300, category: groceries)
    half_in = create_transaction(date: Date.current, account: @credit_card, amount: -300)

    transactions = [ purchase, income, half_out, half_in ].map(&:transaction)

    assert_empty @family.transaction_ids_with_transfer_candidates(transactions)
  end

  test "transaction_ids_with_transfer_candidates keeps pairs that share a category" do
    category = categories(:food_and_drink)
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500, category: category)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500, category: category)

    ids = @family.transaction_ids_with_transfer_candidates([ outflow.transaction, inflow.transaction ])

    assert_equal Set[outflow.entryable_id, inflow.entryable_id], ids
  end

  test "dismiss_transfer_hint! rejects the hinted pairs of one transaction" do
    outflow = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_difference -> { RejectedTransfer.count } => 1 do
      @family.dismiss_transfer_hint!(inflow.transaction)
    end

    assert_empty @family.transaction_ids_with_transfer_candidates([ outflow.transaction, inflow.transaction ])
    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
    # The manual dialog still offers the pair.
    assert_equal [ outflow.entryable_id ], inflow.transaction.transfer_match_candidates.map(&:outflow_transaction_id)
  end

  test "does not auto-match transfers when the family has disabled auto match" do
    @family.update!(auto_match_transfers_disabled: true)

    create_transaction(date: Date.current, account: @depository, amount: 500)
    create_transaction(date: Date.current, account: @credit_card, amount: -500)

    assert_no_difference -> { Transfer.count } do
      @family.auto_match_transfers!
    end
  end

  test "credit card payment (cash to credit card) assigns cc_payment kind to outflow" do
    # Cash → Credit Card: outflow from depository, inflow to credit card
    outflow_entry = create_transaction(date: Date.current, account: @depository, amount: 500)
    inflow_entry = create_transaction(date: Date.current, account: @credit_card, amount: -500)

    auto_match_and_confirm_transfers!

    outflow_entry.reload
    inflow_entry.reload

    # Destination is credit card, so outflow should be cc_payment
    assert_equal "cc_payment", outflow_entry.entryable.kind
    assert_equal "funds_movement", inflow_entry.entryable.kind
  end

  private
    def auto_match_and_confirm_transfers!
      @family.auto_match_transfers!
      Transfer.pending.find_each(&:confirm!)
    end

    # Simulates a live provider connection so `Account#manual?` (and the SQL
    # query's equivalent check) treats the account as linked. `AccountProvider`
    # validates its polymorphic `provider` association is present, so this needs
    # a real (if otherwise-unused) PlaidAccount row rather than an arbitrary id.
    def link_account!(account)
      plaid_account = PlaidAccount.create!(
        plaid_item: plaid_items(:one),
        plaid_id: "acc_mock_#{SecureRandom.hex(6)}",
        name: "Linked #{account.name}",
        plaid_type: "depository",
        currency: account.currency,
        current_balance: 0
      )
      AccountProvider.create!(account: account, provider: plaid_account)
    end

    def candidate_pairs
      @family.transfer_match_candidates.map do |candidate|
        [ candidate.inflow_transaction_id, candidate.outflow_transaction_id ]
      end
    end

    def confirm_transfer!(from:, to:)
      outflow = create_transaction(date: 20.days.ago.to_date, account: from, amount: 100)
      inflow = create_transaction(date: 20.days.ago.to_date, account: to, amount: -100)
      Transfer.create!(inflow_transaction: inflow.transaction, outflow_transaction: outflow.transaction, status: "confirmed")
    end

    def with_window_max_steps(steps)
      original = Family::AutoTransferMatchable::AUTO_MATCH_WINDOW_MAX_STEPS
      Family::AutoTransferMatchable.send(:remove_const, :AUTO_MATCH_WINDOW_MAX_STEPS)
      Family::AutoTransferMatchable.const_set(:AUTO_MATCH_WINDOW_MAX_STEPS, steps)
      yield
    ensure
      Family::AutoTransferMatchable.send(:remove_const, :AUTO_MATCH_WINDOW_MAX_STEPS)
      Family::AutoTransferMatchable.const_set(:AUTO_MATCH_WINDOW_MAX_STEPS, original)
    end
end
