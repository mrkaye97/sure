class DataEnrichment < ApplicationRecord
  belongs_to :enrichable, polymorphic: true

  # sorted
  enum :source, {
    ai: "ai",
    bayes: "bayes",
    plaid: "plaid",
    recurring_bill: "recurring_bill",
    rule: "rule",
    similar: "similar",
    synth: "synth",
  }

  # Removes a key from these enrichments' metadata, such as the flag marking a
  # lock as the source's own (Family#unlock_own_locks,
  # Transaction.drop_automatic_category_claims!). Returns how many rows changed.
  def self.drop_metadata_flag!(flag)
    update_all([ "metadata = metadata - ?", flag ])
  end
end
