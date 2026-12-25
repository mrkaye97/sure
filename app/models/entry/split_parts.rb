# frozen_string_literal: true

# Parses the parts of a manual split request into the rows Entry#split_once! and
# Entry#resplit! take. Amounts are in the entry's own sign convention, as
# GET /api/v1/transactions returns them.
#
# Raises Entry::SplitParts::Invalid on the first bad part. Its #code says what
# was wrong, #position which part (1-based), and #kind/#id the unknown reference.
class Entry::SplitParts
  # entries.amount is decimal(19,4). Children are rounded independently on
  # assignment, so raw values that sum to the parent can persist as a total
  # that does not: 33.33335 + 66.66665 becomes 33.3334 + 66.6667 = 100.0001.
  AMOUNT_SCALE = 4
  # 15 integer digits. Oversized amounts that cancel out pass split!'s sum
  # check and then overflow the column, which surfaces as a 500.
  AMOUNT_LIMIT = BigDecimal(10)**15

  class Invalid < StandardError
    attr_reader :code, :position, :kind, :id

    def initialize(code, message, position: nil, kind: nil, id: nil)
      @code = code
      @position = position
      @kind = kind
      @id = id
      super(message)
    end
  end

  def self.parse(raw, entry:, references:)
    new(entry:, references:).parse(raw)
  end

  def initialize(entry:, references:)
    @entry = entry
    @references = references
  end

  def parse(raw)
    raise Invalid.new(:invalid_splits, "splits must be a non-empty array") unless raw.is_a?(Array) && raw.any?

    raw.each_with_index.map { |part, index| parse_part(part, index + 1) }
  end

  private
    attr_reader :entry, :references

    def parse_part(part, position)
      part = attributes(part)
      raise Invalid.new(:invalid_splits, "each split must be an object", position:) unless part

      unless part[:tag_ids].nil? || (part[:tag_ids].is_a?(Array) && part[:tag_ids].all?(String))
        raise Invalid.new(:invalid_reference, "tag_ids must be an array of tag ids", position:)
      end
      # A non-scalar id would otherwise be dropped and the child stored without it.
      %i[category_id merchant_id].each do |key|
        next if part[key].nil? || part[key].is_a?(String)

        raise Invalid.new(:invalid_reference, "#{key} must be an id", position:)
      end

      ids = { category_id: part[:category_id], merchant_id: part[:merchant_id], tag_ids: part[:tag_ids] }
      kind, id = references.unknown(**ids).first
      raise Invalid.new(:unknown_reference, "Unknown #{kind}: #{id}", position:, kind:, id:) if kind

      {
        name: parse_name(part[:name]),
        amount: parse_amount(part[:amount], position),
        notes: parse_notes(part[:notes], position),
        excluded: parse_excluded(part),
        # Nothing is dropped here (unknown ids were rejected above); scope only
        # normalizes. Without a merchant_id the child keeps the parent's merchant.
        **references.scope(**ids)
      }
    end

    # Only the keys read below are used, so unpermitted request params are safe
    # to read here; the type checks stand in for permit, which would silently
    # drop a non-scalar id.
    def attributes(part)
      if part.respond_to?(:to_unsafe_h)
        part.to_unsafe_h
      elsif part.is_a?(Hash)
        part.with_indifferent_access
      end
    end

    # Optional, defaulting to the parent's name; Entry validates presence. A
    # non-string is treated as missing rather than stored as "[]" or "123".
    def parse_name(value)
      return entry.name unless value.is_a?(String)

      value.strip.presence || entry.name
    end

    def parse_notes(value, position)
      return nil if value.nil?
      raise Invalid.new(:invalid_notes, "notes must be a string", position:) unless value.is_a?(String)

      value.presence
    end

    def parse_amount(value, position)
      amount = decimal(value)
      raise Invalid.new(:invalid_amount, "each split requires a numeric amount", position:) if amount.nil?

      rounded = amount.round(AMOUNT_SCALE)
      # Checked after rounding: 999999999999999.99995 is under the limit as
      # sent and at it once rounded.
      raise Invalid.new(:amount_out_of_range, "split amount is out of range", position:) unless rounded.abs < AMOUNT_LIMIT

      rounded
    end

    def decimal(value)
      return nil unless value.is_a?(String) || value.is_a?(Numeric)

      amount = BigDecimal(value.to_s.strip, exception: false)
      amount if amount&.finite?
    rescue ArgumentError, TypeError
      nil
    end

    def parse_excluded(part)
      value = part[:excluded]

      # Left to the model's boolean cast, as permitted params were before; a
      # non-scalar is dropped, as permit dropped it.
      value unless value.is_a?(Array) || value.is_a?(Hash)
    end
end
