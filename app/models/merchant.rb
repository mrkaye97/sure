class Merchant < ApplicationRecord
  TYPES = %w[FamilyMerchant ProviderMerchant].freeze

  NO_MERCHANT_NAME = "No merchant"

  # Stable filter value for the synthetic "No merchant" option.
  # Using an opaque sentinel (rather than the display name) means a real
  # merchant can never collide with it.
  NO_MERCHANT_FILTER_VALUE = "__no_merchant__"

  has_many :transactions, dependent: :nullify
  has_many :recurring_transactions, dependent: :destroy

  # Declared here rather than on FamilyMerchant so lists mixing both types can preload it.
  has_one_attached :logo, dependent: :purge_later do |attachable|
    attachable.variant :small, resize_to_fill: [ 128, 128 ], convert: :webp, saver: { quality: 80 }, preprocessed: true
  end

  validates :name, presence: true
  validates :name, exclusion: { in: [ NO_MERCHANT_FILTER_VALUE ] }
  validates :type, inclusion: { in: TYPES }

  scope :alphabetically, -> { order(:name) }

  class << self
    def no_merchant
      new(name: NO_MERCHANT_NAME)
    end

    def no_merchant_name
      NO_MERCHANT_NAME
    end
  end

  # The value the transactions-filter checkbox submits for this merchant: the
  # persisted name for a real merchant, or the stable sentinel for the
  # synthetic "No merchant" pseudo-merchant returned by .no_merchant.
  def filter_value
    persisted? ? name : NO_MERCHANT_FILTER_VALUE
  end
end
