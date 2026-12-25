module ImportsHelper
  def mapping_label(mapping_class)
    {
      "Import::AccountTypeMapping" => "Account Type",
      "Import::AccountMapping" => "Account",
      "Import::CategoryMapping" => "Category"
    }.fetch(mapping_class.name)
  end

  def import_col_label(key)
    {
      date: "Date",
      amount: "Amount",
      name: "Name",
      currency: "Currency",
      category: "Category",
      account: "Account",
      notes: "Notes",
      qty: "Quantity",
      ticker: "Ticker",
      exchange: "Exchange",
      price: "Price",
      entity_type: "Type"
    }[key]
  end

  def dry_run_resource(key)
    map = {
      transactions: DryRunResource.new(label: "Transactions", icon: "credit-card", text_class: "text-info", bg_class: "bg-info/10"),
      accounts: DryRunResource.new(label: "Accounts", icon: "layers", text_class: "text-warning", bg_class: "bg-warning/10"),
      categories: DryRunResource.new(label: "Categories", icon: "shapes", text_class: "text-info", bg_class: "bg-info/10")
    }

    map[key]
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
      %w[transaction_import trade_import account_import]
    end

    DryRunResource = Struct.new(:label, :icon, :text_class, :bg_class, keyword_init: true)
end
