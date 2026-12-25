class Money
  include Comparable, Arithmetic, Formatting
  include ActiveModel::Validations

  # Raised (strict mode) or reported (otherwise) when an operation combines
  # two amounts in different currencies.
  class CurrencyMismatchError < StandardError
    attr_reader :left_currency, :right_currency, :operation

    def initialize(left_currency:, right_currency:, operation:)
      @left_currency = left_currency
      @right_currency = right_currency
      @operation = operation

      super("Can't apply #{operation} to #{left_currency} and #{right_currency} amounts")
    end
  end

  REPORTED_MISMATCHES_LIMIT = 500

  attr_reader :amount, :currency

  validate :source_must_be_of_known_type

  class << self
    def default_currency
      @default ||= Money::Currency.new(:usd)
    end

    def default_currency=(object)
      @default = Money::Currency.new(object)
    end

    # On in development and test (config/initializers/money.rb): mixing
    # currencies raises. Off in production: the mismatch is reported and the
    # operation keeps its legacy result, so a page that shows a wrong figure
    # today doesn't start failing.
    attr_writer :strict_currency

    def strict_currency?
      @strict_currency == true
    end

    # Once the memory is full it starts over instead of going quiet, so a
    # long-running process still reports new call sites (known ones may be
    # reported once more).
    def first_mismatch_report?(key)
      @reported_mismatches ||= Concurrent::Set.new
      @reported_mismatches.clear if @reported_mismatches.size >= REPORTED_MISMATCHES_LIMIT

      !@reported_mismatches.add?(key).nil?
    end

    def reset_reported_mismatches!
      @reported_mismatches = nil
    end
  end

  def initialize(obj, currency = Money.default_currency)
    @source = obj
    @amount = obj.is_a?(Money) ? obj.amount : BigDecimal(obj.to_s)
    @currency = obj.is_a?(Money) ? obj.currency : Money::Currency.new(currency)

    validate!
  end

  # Rounded to the precision `format` actually prints.
  def for_display
    self.class.new(amount.round(currency.default_precision), currency)
  end

  def as_json
    { amount: amount, currency: currency.iso_code, formatted: format }.as_json
  end

  # Amounts in different currencies are simply not equal; ordering them
  # (<, >, <=>) is a mismatch.
  def ==(other)
    return false if other.is_a?(Money) && currency != other.currency

    super
  end

  def <=>(other)
    raise TypeError, "Money can only be compared with other Money objects except for 0" unless other.is_a?(Money) || other.eql?(0)

    if other.is_a?(Numeric)
      amount <=> other
    else
      ensure_same_currency!(other, :<=>)
      amount_comparison = amount <=> other.amount

      if amount_comparison == 0
        currency <=> other.currency
      else
        amount_comparison
      end
    end
  end

  private
    def ensure_same_currency!(other, operation)
      return if currency == other.currency

      error = CurrencyMismatchError.new(left_currency: currency.iso_code, right_currency: other.currency.iso_code, operation: operation)
      raise error if self.class.strict_currency?

      # Once per call site and process: a sort or a long sync would otherwise
      # report the same mismatch thousands of times.
      call_site = caller_locations(2, 1).first&.to_s
      return unless self.class.first_mismatch_report?([ operation, error.left_currency, error.right_currency, call_site ])

      Rails.error.report(error, handled: true, severity: :warning, source: "money", context: { call_site: call_site })
      Rails.logger.warn("[Money] #{error.message} (#{call_site})")
    end

    def source_must_be_of_known_type
      unless @source.is_a?(Money) || @source.is_a?(Numeric) || @source.is_a?(BigDecimal)
        errors.add :source, "must be a Money, Numeric, or BigDecimal"
      end
    end
end
