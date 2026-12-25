module TaxTreatable
  extend ActiveSupport::Concern

  TAX_TREATMENT_LABELS = {
    taxable: "Taxable",
    tax_deferred: "Tax-Deferred",
    tax_exempt: "Tax-Exempt",
    tax_advantaged: "Tax-Advantaged"
  }.freeze

  TAX_TREATMENT_DESCRIPTIONS = {
    taxable: "Gains taxed when realized",
    tax_deferred: "Contributions deductible, taxed on withdrawal",
    tax_exempt: "Contributions after-tax, gains not taxed",
    tax_advantaged: "Special tax benefits with conditions"
  }.freeze

  # Delegates tax treatment to the accountable (e.g. Investment)
  # Returns nil for account types that don't support tax treatment
  def tax_treatment
    return nil unless accountable.respond_to?(:tax_treatment)
    accountable.tax_treatment&.to_sym
  end

  def tax_treatment_label
    return nil unless tax_treatment
    TAX_TREATMENT_LABELS.fetch(tax_treatment.to_sym)
  end

  # Returns true if the account has tax advantages (deferred, exempt, or advantaged)
  def tax_advantaged?
    tax_treatment.in?(%i[tax_deferred tax_exempt tax_advantaged])
  end

  # Returns true if gains in this account are taxable
  def taxable?
    tax_treatment == :taxable || tax_treatment.nil?
  end
end
