class Category < ApplicationRecord
  has_many :transactions, dependent: :nullify, class_name: "Transaction"
  has_many :import_mappings, as: :mappable, dependent: :destroy, class_name: "Import::Mapping"

  belongs_to :family

  has_many :budget_categories, dependent: :destroy
  has_many :subcategories,
         -> { order(:name) },
         class_name: "Category",
         foreign_key: :parent_id,
         dependent: :nullify
  belongs_to :parent, class_name: "Category", optional: true

  # Set by .uncategorized so #filter_value can identify the synthetic instance
  # without a name comparison. Not a DB column.
  attr_writer :synthetic_uncategorized

  # Stable filter value for the synthetic "Uncategorized" option.
  # Using an opaque sentinel (rather than the display name) means a real
  # category can never collide with it.
  UNCATEGORIZED_FILTER_VALUE = "__uncategorized__"

  validates :name, :color, :lucide_icon, :family, presence: true
  validates :color, format: { with: /\A#[0-9A-Fa-f]{6}\z/ }
  validates :name, uniqueness: { scope: :family_id }
  validates :name, exclusion: { in: [ UNCATEGORIZED_FILTER_VALUE ] }

  validate :category_level_limit
  validate :parent_in_same_family

  before_save :inherit_color_from_parent
  after_update :propagate_color_to_subcategories, if: :saved_change_to_color?

  # prepend: runs before dependent: :nullify's own before_destroy, so the
  # reassignment (which touches entries to bust report caches) still sees the
  # transactions; nullify then runs as the safety net.
  before_destroy :reassign_transactions_to_nothing, prepend: true

  scope :alphabetically, -> { order(:name) }
  scope :recently_used, -> { where.not(last_used_at: nil).order(last_used_at: :desc) }
  scope :alphabetically_by_hierarchy, -> {
    left_joins(:parent)
      .order(Arel.sql("COALESCE(parents_categories.name, categories.name)"))
      .order(Arel.sql("parents_categories.name IS NOT NULL"))
      .order(:name, :id)
  }
  scope :roots, -> { where(parent_id: nil) }
  scope :fees, -> { where(name: FEES_NAME) }
  # Legacy scopes - classification removed; these now return all categories
  scope :incomes, -> { all }
  scope :expenses, -> { all }

  COLORS = %w[#e99537 #4da568 #6471eb #db5a54 #df4e92 #c44fe9 #eb5429 #61c9ea #805dee #6ad28a]

  UNCATEGORIZED_COLOR = "#737373"
  OTHER_INVESTMENTS_COLOR = "#e99537"
  TRANSFER_COLOR = "#444CE7"
  PAYMENT_COLOR = "#db5a54"
  TRADE_COLOR = "#e99537"

  ICON_KEYWORDS = {
    /income|salary|paycheck|wage|earning/                          => "circle-dollar-sign",
    /groceries|grocery|supermarket/                                => "shopping-bag",
    /food|dining|restaurant|meal|lunch|dinner|breakfast/           => "utensils",
    /coffee|cafe|café/                                             => "coffee",
    /shopping|retail/                                              => "shopping-cart",
    /transport|transit|commute|subway|metro/                       => "bus",
    /parking/                                                      => "circle-parking",
    /car|auto|vehicle/                                             => "car",
    /gas|fuel|petrol/                                              => "fuel",
    /flight|airline/                                               => "plane",
    /travel|trip|vacation|holiday/                                 => "plane",
    /hotel|lodging|accommodation/                                  => "hotel",
    /movie|cinema|film|theater|theatre/                            => "film",
    /music|concert/                                                => "music",
    /game|gaming/                                                  => "gamepad-2",
    /entertainment|leisure/                                        => "drama",
    /sport|fitness|gym|workout|exercise/                           => "dumbbell",
    /pharmacy|drug|medicine|pill|medication|dental|dentist/        => "pill",
    /health|medical|clinic|doctor|physician/                       => "stethoscope",
    /personal care|beauty|salon|spa|hair/                          => "scissors",
    /mortgage|rent/                                                => "home",
    /home|house|apartment|housing/                                 => "home",
    /improvement|renovation|remodel/                               => "hammer",
    /repair|maintenance/                                           => "wrench",
    /electric|power|energy/                                        => "zap",
    /water|sewage/                                                 => "waves",
    /internet|cable|broadband|subscription|streaming/              => "wifi",
    /utilities|utility/                                            => "lightbulb",
    /phone|telephone/                                              => "phone",
    /mobile|cell/                                                  => "smartphone",
    /insurance/                                                    => "shield",
    /gift|present/                                                 => "gift",
    /donat|charity|nonprofit/                                      => "hand-helping",
    /tax|irs|revenue/                                              => "landmark",
    /loan|debt|credit card/                                        => "credit-card",
    /service|professional/                                         => "briefcase",
    /fee|charge/                                                   => "receipt",
    /bank|banking/                                                 => "landmark",
    /saving/                                                       => "piggy-bank",
    /invest|stock|fund|portfolio/                                  => "trending-up",
    /pet|dog|cat|animal|vet/                                       => "paw-print",
    /education|school|university|college|tuition/                  => "graduation-cap",
    /book|reading|library/                                         => "book",
    /child|kid|baby|infant|daycare/                                => "baby",
    /cloth|apparel|fashion|wear/                                   => "shirt",
    /ticket/                                                       => "ticket"
  }.freeze

  UNCATEGORIZED_NAME = "Uncategorized"
  OTHER_INVESTMENTS_NAME = "Other Investments"
  INVESTMENT_CONTRIBUTIONS_NAME = "Investment Contributions"
  FEES_NAME = "Fees"

  class Group
    attr_reader :category, :subcategories

    delegate :name, :color, to: :category

    # NOTE: if `categories` is a filtered/partial collection, any child whose
    # parent isn't included is silently dropped (it's grouped under its
    # parent_id, but that parent never appears in `roots`). Every current
    # call site passes the full family category list, so this is latent
    # today — pass a filtered scope with care.
    def self.for(categories)
      categories_by_parent_id = categories.to_a.group_by(&:parent_id)

      roots = categories_by_parent_id[nil].to_a.sort_by { |category| category.name.downcase }

      roots.map do |category|
        subcategories = categories_by_parent_id[category.id].to_a.sort_by { |sub| sub.name.downcase }
        new(category, subcategories)
      end
    end

    # Builds [label, id] pairs for plain HTML <select> elements, ordered
    # parent-then-children with children visually indented. Native <select>
    # options can't render icons, so we use a unicode arrow prefix (regular
    # leading spaces collapse in <option> text).
    #
    # Pass indent: false when the result is used as a display-label lookup
    # rather than rendered as actual <select> options (e.g. Rule::Action and
    # Rule::Condition#value_display), so the cosmetic arrow doesn't leak into
    # plain-text summaries.
    def self.select_options(categories, indent: true)
      self.for(categories).flat_map do |group|
        [ [ group.category.name, group.category.id ] ] +
          group.subcategories.map { |sub| [ indent ? "↳ #{sub.name}" : sub.name, sub.id ] }
      end
    end

    def initialize(category, subcategories = nil)
      @category = category
      @subcategories = subcategories || []
    end
  end

  class << self
    def ids_with_transactions(family:, category_ids:)
      category_ids = Array(category_ids).compact
      return {} if category_ids.empty?

      family.transactions
            .where(category_id: category_ids)
            .distinct
            .pluck(:category_id)
            .index_with(true)
    end

    # Categories a family has manually assigned recently — a shortcut above the
    # alphabetical list, not a replacement for it. See Transaction#record_category_usage!
    # for where last_used_at is touched (only on a real human pick via one of the
    # manual assignment controllers, not rule/import auto-assignment).
    def recently_used_for(family:, excluding: [], limit: 4)
      family.categories
            .recently_used
            .excluding(Array(excluding).compact)
            .limit(limit)
    end

    def suggested_icon(name)
      name_down = name.to_s.downcase

      ICON_KEYWORDS.each do |pattern, icon|
        return icon if name_down.match?(pattern)
      end

      "shapes"
    end

    def icon_codes
      %w[
        ambulance apple award baby badge-dollar-sign banknote barcode bar-chart-3 bath
        battery bed-single beer bike bluetooth bone book book-open briefcase building bus
        cake calculator calendar-heart calendar-range camera car cat chart-line
        circle-dollar-sign circle-parking coffee coins compass cookie cooking-pot
        credit-card dices dog drama drill droplet drum dumbbell film flame flower flower-2
        fuel gamepad-2 gem gift glasses globe graduation-cap hammer hand-heart
        hand-helping heart-handshake handshake headphones heart heart-pulse home hotel
        house ice-cream-cone key landmark laptop leaf lightbulb luggage mail map-pin
        martini mic monitor moon music package palette party-popper paw-print pen pencil
        percent phone pie-chart piggy-bank pill pizza plane plug popcorn power printer
        puzzle receipt receipt-text ribbon scale scissors settings shield shield-plus
        shirt shopping-bag shopping-basket shopping-cart smartphone sparkles sprout
        stethoscope store sun tablet-smartphone tag target tent thermometer ticket train
        trees tree-palm trending-up trophy truck tv umbrella undo-2 unplug users utensils
        video wallet wallet-cards waves wifi wine wrench zap
      ]
    end

    def bootstrap!
      default_categories.each do |name, color, icon|
        find_or_create_by!(name: name) do |category|
          category.color = color
          category.lucide_icon = icon
        end
      end
    end

    def uncategorized
      new(
        name: UNCATEGORIZED_NAME,
        color: UNCATEGORIZED_COLOR,
        lucide_icon: "circle-dashed"
      ).tap { |category| category.synthetic_uncategorized = true }
    end

    def other_investments
      new(
        name: OTHER_INVESTMENTS_NAME,
        color: OTHER_INVESTMENTS_COLOR,
        lucide_icon: "trending-up"
      )
    end

    # Helper to get the name for uncategorized
    def uncategorized_name
      UNCATEGORIZED_NAME
    end

    # Helper to get the name for other investments
    def other_investments_name
      OTHER_INVESTMENTS_NAME
    end

    # Helper to get the name for investment contributions
    def investment_contributions_name
      INVESTMENT_CONTRIBUTIONS_NAME
    end

    private
      def default_categories
        [
          [ "Income",                "#22c55e", "circle-dollar-sign" ],
          [ "Food & Drink",        "#f97316", "utensils" ],
          [ "Groceries",             "#407706", "shopping-bag" ],
          [ "Shopping",              "#3b82f6", "shopping-cart" ],
          [ "Transportation",        "#0ea5e9", "bus" ],
          [ "Travel",                "#2563eb", "plane" ],
          [ "Entertainment",         "#a855f7", "drama" ],
          [ "Healthcare",            "#4da568", "pill" ],
          [ "Personal Care",         "#14b8a6", "scissors" ],
          [ "Home Improvement",      "#d97706", "hammer" ],
          [ "Mortgage / Rent",         "#b45309", "home" ],
          [ "Utilities",             "#eab308", "lightbulb" ],
          [ "Subscriptions",         "#6366f1", "wifi" ],
          [ "Insurance",             "#0284c7", "shield" ],
          [ "Sports & Fitness",    "#10b981", "dumbbell" ],
          [ "Gifts & Donations",   "#61c9ea", "hand-helping" ],
          [ "Taxes",                 "#dc2626", "landmark" ],
          [ "Loan Payments",         "#e11d48", "credit-card" ],
          [ "Services",              "#7c3aed", "briefcase" ],
          [ "Fees",                  "#6b7280", "receipt" ],
          [ "Savings & Investments", "#059669", "piggy-bank" ],
          [ investment_contributions_name,                       "#0d9488", "trending-up" ]
        ]
      end
  end

  def inherit_color_from_parent
    self.color = parent.color if subcategory? && parent
  end

  def replace_and_destroy!(replacement)
    transaction do
      Transaction.reassign_category!(transactions, replacement&.id)
      destroy!
    end
  end

  def parent?
    if association(:subcategories).loaded?
      subcategories.any?
    else
      subcategories.exists?
    end
  end

  def subcategory?
    parent_id.present? && parent.present?
  end

  def name_with_parent
    return name unless subcategory?

    parent_name = parent&.name
    parent_name.present? ? "#{parent_name} > #{name}" : name
  end

  def display_name
    name
  end

  def display_name_with_parent
    subcategory? ? "#{parent.display_name} > #{display_name}" : display_name
  end

  # Predicate: is this the synthetic "Uncategorized" category?
  def uncategorized?
    !persisted? && name == UNCATEGORIZED_NAME
  end

  # The value the transactions-filter checkbox submits for this category: the
  # persisted name for a real category, or the stable sentinel for the
  # synthetic "Uncategorized" pseudo-category returned by .uncategorized.
  def filter_value
    @synthetic_uncategorized ? UNCATEGORIZED_FILTER_VALUE : name
  end

  # Predicate: is this the synthetic "Other Investments" category?
  def other_investments?
    !persisted? && name == OTHER_INVESTMENTS_NAME
  end

  # Predicate: is this any synthetic (non-persisted) category?
  def synthetic?
    uncategorized? || other_investments?
  end

  private
    def propagate_color_to_subcategories
      subcategories.update_all(color: color, updated_at: Time.current)
    end

    def reassign_transactions_to_nothing
      Transaction.reassign_category!(transactions, nil)
    end

    def category_level_limit
      if (subcategory? && parent&.subcategory?) || (parent? && subcategory?)
        errors.add(:parent, "can't have more than 2 levels of subcategories")
      end
    end

    def parent_in_same_family
      return if parent.nil? || parent.family_id == family_id

      errors.add(:parent, :invalid)
    end

    def monetizable_currency
      family.currency
    end
end
