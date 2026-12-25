module RecurringTransactionsHelper
  FREQUENCY_PRESET_LABELS = {
    "once" => "Once",
    "monthly" => "Monthly",
    "weekly" => "Weekly",
    "biweekly" => "Every 2 weeks",
    "semimonthly" => "Twice a month",
    "quarterly" => "Quarterly",
    "semiannual" => "Every 6 months",
    "annual" => "Yearly"
  }.freeze

  RECURRING_STATUS_LABELS = {
    "active" => "Active",
    "inactive" => "Paused",
    "suggested" => "Possible bill",
    "paused" => "Paused",
    "ended" => "Dismissed"
  }.freeze

  def recurring_status_label(status)
    RECURRING_STATUS_LABELS.fetch(status)
  end

  def frequency_label(recurring_transaction)
    RecurringTransaction::FrequencyPreset.label(recurring_transaction)
  end

  # Status is domain state; the tone is how the design system says it. The
  # mapping lives here so every surface badges a status the same way.
  def recurring_status_pill_tone(status)
    case status.to_s
    when "active"    then :success
    when "suggested" then :warning
    else :neutral
    end
  end

  def frequency_preset_options(recurring_transaction)
    options = RecurringTransaction::FrequencyPreset::PRESETS.map do |preset|
      [ FREQUENCY_PRESET_LABELS.fetch(preset), preset ]
    end

    # The two custom options sit together after the named presets: "keep this
    # schedule" only when the picker cannot express it, then "set my own".
    if RecurringTransaction::FrequencyPreset.detect(recurring_transaction).key == RecurringTransaction::FrequencyPreset::CUSTOM
      options << [ "Custom schedule", RecurringTransaction::FrequencyPreset::CUSTOM ]
    end

    options << [ "Custom interval", RecurringTransaction::FrequencyPreset::INTERVAL ]
  end

  def frequency_interval_unit_options
    RecurringTransaction::FrequencyPreset::INTERVAL_UNITS.map do |unit|
      [ unit.delete_suffix("ly").pluralize, unit ]
    end
  end

  def frequency_day_options
    (1..31).map { |day| [ day.ordinalize, day ] } +
      [ [ "last day", RecurrenceRule::LAST ] ]
  end

  def frequency_weekday_options
    Date::DAYNAMES.each_with_index.map { |name, index| [ name, index ] }
  end

  def frequency_month_options
    Date::MONTHNAMES.compact.each_with_index.map { |name, index| [ name, index + 1 ] }
  end

  # A bill's next due date reads "Oct 5" when it falls this year and gains the
  # year otherwise, so an every-2-years bill never shows "Sep 1" for a date
  # that is years out. Same rule as Period#label. Payment dates are historical
  # and always carry the year instead.
  def bills_upcoming_date(date)
    date.strftime(date.year == Date.current.year ? "%b %d" : "%b %d, %Y")
  end

  # Which bills a transaction paid, prepared for the transaction drawer.
  # Preview-gated with the rest of the bills surface: bill links would
  # dead-end for users without the flag.
  def entry_bill_allocations(entry)
    return [] unless preview_features_enabled?

    RecurringTransaction::Allocator.active_allocations(entry.recurring_allocations)
                                   .includes(recurring_occurrence: :recurring_transaction)
                                   .to_a
  end

  # The occurrence-level twin of bills_due_label: relative-first, snooze-aware.
  def occurrence_due_label(occurrence)
    due = occurrence.effective_due_on
    days = (due - Date.current).to_i
    date = bills_upcoming_date(due)

    # A settled cycle is not late. This label only ever looked at dates, so a
    # bill paid three weeks after its due date reported "Overdue by 20 days"
    # directly beside its own "$11.99 of $11.99 paid" total. Once a cycle is
    # closed the only useful fact left is when it had been due.
    return "Was due #{date}" unless occurrence.scheduled?

    # Nobody is paying a bill that isn't active, so its leftover isn't late.
    # The label leads with the bill's status instead, as its page does.
    series = occurrence.recurring_transaction
    unless series.active?
      return safe_join([ recurring_status_label(series.status), "Due #{date}" ], " · ")
    end

    # Overdue is the occurrence's own judgement, not a sign test on the date.
    # RecurringOccurrence#derived_state only calls a cycle overdue once its
    # grace period has run out, and every other surface honours that: the
    # overview files a bill inside its grace under This month, and get_bills
    # reports state "due". This label read the raw date and printed "Overdue by
    # 1 day" on the same bill, in the secondary colour, because the surrounding
    # tone check asks overdue? and got false. The screen contradicted itself.
    if occurrence.snoozed_until.present? && occurrence.snoozed_until > occurrence.due_on && days.positive?
      "Snoozed until #{date}"
    elsif occurrence.overdue?
      (days.abs == 1 ? "Overdue by 1 day, was due #{date}" : "Overdue by #{days.abs} days, was due #{date}")
    elsif days.zero?
      "Due today"
    elsif days.negative?
      # Past its date but still inside the grace the bill was given.
      "Due #{date}"
    else
      (days == 1 ? "Due tomorrow, #{date}" : "Due in #{days} days, #{date}")
    end
  end

  # The match score's own components, said in words.
  #
  # Deterministic: every phrase here corresponds to a key the matcher actually
  # wrote, so nothing is inferred and nothing is invented. Works for both
  # callers -- a live candidate scored by Matcher#explain (symbol keys) and a
  # persisted allocation's match_signals (string keys out of jsonb).
  #
  # The account signal is deliberately never rendered. It is a constant 0.10 on
  # every candidate, because identity_matches? has already rejected everything
  # on another account, so "same account" is a reason that never once
  # distinguishes one candidate from another.
  def bills_match_reasons(signals, currency:, expected: nil, actual: nil, due_on: nil, paid_on: nil)
    signals = (signals || {}).symbolize_keys
    reasons = []

    reasons << "Same merchant" if signals[:merchant]
    reasons << "Name matches" if signals[:name]
    reasons << "Transfer to the same account" if signals[:transfer]
    reasons << "Payment note contains \"#{signals[:reference]}\"" if signals[:reference].is_a?(String)

    # Guarded: the review queue can hold an allocation whose entry has been
    # nullified out from under it, so neither figure is guaranteed.
    if signals[:amount] && expected.present? && actual.present?
      difference = (actual - expected).abs

      reasons << if difference < BigDecimal("0.01")
        "Exact amount"
      else
        "#{format_money(Money.new(difference, currency))} off"
      end
    end

    if signals[:date] && due_on.present? && paid_on.present?
      days = (paid_on - due_on).to_i

      reasons << if days.zero?
        "Due-date match"
      elsif days.negative?
        "#{pluralize(days.abs, "day")} before due"
      else
        "#{pluralize(days, "day")} after due"
      end
    end

    reasons
  end
end
