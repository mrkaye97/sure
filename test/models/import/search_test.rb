require "test_helper"

class Import::SearchTest < ActiveSupport::TestCase
  setup do
    @scope = families(:dylan_family).imports
  end

  test "returns the whole scope when no filter is set" do
    assert_equal @scope.ids.sort, Import::Search.new(@scope).imports_scope.ids.sort
  end
end
