module ImportsHelper
  def mapping_label(mapping_class)
    {
      "Import::AccountTypeMapping" => "Account Type",
      "Import::AccountMapping" => "Account",
      "Import::CategoryMapping" => "Category",
      "Import::TagMapping" => "Tag"
    }.fetch(mapping_class.name)
  end

  def import_col_label(key)
    {
      date: "Date",
      amount: "Amount",
      name: "Name",
      currency: "Currency",
      category: "Category",
      tags: "Tags",
      account: "Account",
      notes: "Notes",
      qty: "Quantity",
      ticker: "Ticker",
      exchange: "Exchange",
      price: "Price",
      entity_type: "Type",
      category_parent: "Parent category",
      category_color: "Color",
      category_icon: "Lucide icon",
      merchant_color: "Color",
      merchant_website: "Website URL"
    }[key]
  end

  def dry_run_resource(key)
    map = {
      transactions: DryRunResource.new(label: "Transactions", icon: "credit-card", text_class: "text-info", bg_class: "bg-info/10"),
      balances: DryRunResource.new(label: "Balances", icon: "line-chart", text_class: "text-secondary", bg_class: "bg-container-inset"),
      accounts: DryRunResource.new(label: "Accounts", icon: "layers", text_class: "text-warning", bg_class: "bg-warning/10"),
      categories: DryRunResource.new(label: "Categories", icon: "shapes", text_class: "text-info", bg_class: "bg-info/10"),
      tags: DryRunResource.new(label: "Tags", icon: "tags", text_class: "text-info", bg_class: "bg-info/10"),
      rules: DryRunResource.new(label: "Rules", icon: "workflow", text_class: "text-success", bg_class: "bg-success/10"),
      merchants: DryRunResource.new(label: "Merchants", icon: "store", text_class: "text-warning", bg_class: "bg-warning/10"),
      recurring_transactions: DryRunResource.new(label: "Recurring Transactions", icon: "repeat-2", text_class: "text-secondary", bg_class: "bg-container-inset"),
      transfers: DryRunResource.new(label: "Transfers", icon: "repeat", text_class: "text-secondary", bg_class: "bg-container-inset"),
      rejected_transfers: DryRunResource.new(label: "Rejected Transfers", icon: "ban", text_class: "text-destructive", bg_class: "bg-destructive/10"),
      trades: DryRunResource.new(label: "Trades", icon: "arrow-left-right", text_class: "text-success", bg_class: "bg-success/10"),
      holdings: DryRunResource.new(label: "Holdings", icon: "briefcase-business", text_class: "text-secondary", bg_class: "bg-container-inset"),
      valuations: DryRunResource.new(label: "Valuations", icon: "trending-up", text_class: "text-info", bg_class: "bg-info/10"),
      budgets: DryRunResource.new(label: "Budgets", icon: "wallet", text_class: "text-info", bg_class: "bg-info/10"),
      budget_categories: DryRunResource.new(label: "Budget Categories", icon: "pie-chart", text_class: "text-success", bg_class: "bg-success/10")
    }

    map[key]
  end

  def import_verification_view(import)
    ImportVerificationView.new(import.verification_payload)
  end

  def permitted_import_configuration_path(import)
    if permitted_import_types.include?(import.type.underscore)
      "import/configurations/#{import.type.underscore}"
    else
      raise "Unknown import type: #{import.type}"
    end
  end

  def cell_class(row, field)
    base = "bg-container text-sm focus:ring-gray-900 theme-dark:focus:ring-gray-100 focus:border-solid w-full max-w-full disabled:text-subdued"

    row.valid? # populate errors

    border = row.errors.key?(field) ? "border-destructive" : "border-transparent"

    [ base, border ].join(" ")
  end

  def cell_is_valid?(row, field)
    row.valid? # populate errors
    !row.errors.key?(field)
  end

  private
    def permitted_import_types
      %w[transaction_import trade_import account_import mint_import actual_import ynab_import category_import rule_import merchant_import]
    end

    DryRunResource = Struct.new(:label, :icon, :text_class, :bg_class, keyword_init: true)

    ImportVerificationView = Struct.new(:payload) do
      def status
        readback.fetch("status", "not_verified").to_s
      end

      def checked_total
        checked_counts.values.sum(&:to_i)
      end

      def checked_counts
        hash_value(readback["checked_counts"])
      end

      def mismatches
        hash_value(readback["mismatches"])
      end

      def mismatches_count
        mismatches.size
      end

      def mismatches_preview
        mismatches.first(3)
      end

      def mismatches?
        mismatches.any?
      end

      private
        def readback
          hash_value(payload_hash["readback"])
        end

        def payload_hash
          hash_value(payload)
        end

        def hash_value(value)
          return {} unless value.respond_to?(:to_h)

          value.to_h.deep_stringify_keys
        end
    end
end
