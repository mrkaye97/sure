require "test_helper"

class Transaction::CategoryProvenanceTest < ActiveSupport::TestCase
  setup do
    @transaction = transactions(:one)
    @food = categories(:food_and_drink)
    @income = categories(:income)
  end

  test "current when a bayes enrichment matches the current category" do
    @transaction.enrich_attribute(:category_id, @income.id, source: "bayes")

    provenance = @transaction.reload.category_provenance

    assert provenance.current?
    assert_equal "bayes", provenance.source
  end

  test "history when the category returns to a superseded bayes claim" do
    @transaction.enrich_attribute(:category_id, @income.id, source: "bayes")
    @transaction.update!(category: @food)
    @transaction.update!(category: @income)

    provenance = @transaction.reload.category_provenance

    assert provenance.history?
    assert_equal "bayes", provenance.source
    assert_equal @income.id, provenance.category_id
  end

  test "returns nil when there are no enrichments" do
    assert_nil @transaction.category_provenance
  end

  test "returns nil when only a rule-sourced enrichment exists" do
    @transaction.enrich_attribute(:category_id, @income.id, source: "rule")

    assert_nil @transaction.reload.category_provenance
  end

  test "memoizes a nil result instead of re-running the lookup" do
    Transaction::CategoryProvenance.expects(:for).with(@transaction).once.returns(nil)

    assert_nil @transaction.category_provenance
    assert_nil @transaction.category_provenance
  end
end
