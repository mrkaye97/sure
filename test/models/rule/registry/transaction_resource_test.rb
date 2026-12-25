require "test_helper"

class Rule::Registry::TransactionResourceTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
  end

  test "get_filter! builds only the requested filter and reuses it" do
    rule = build_rule(action_type: "exclude_transaction")

    filter = rule.registry.get_filter!("transaction_merchant")

    assert_instance_of Rule::ConditionFilter::TransactionMerchant, filter
    assert_same filter, rule.registry.get_filter!("transaction_merchant")
    assert_raises(Rule::Registry::UnsupportedConditionError) { rule.registry.get_filter!("unknown") }
  end

  private
    def build_rule(action_type:)
      @family.rules.create!(
        name: "Transaction registry test",
        resource_type: "transaction",
        effective_date: 1.day.ago.to_date,
        actions: [ Rule::Action.new(action_type: action_type) ]
      )
    end
end
