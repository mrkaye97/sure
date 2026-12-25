require "test_helper"

class CurrentTest < ActiveSupport::TestCase
  test "family returns user family" do
    user = users(:family_admin)
    Current.session = user.sessions.create!
    assert_equal user.family, Current.family
  end

  test "account_share_version is constant without a user" do
    assert_equal "0-", Current.account_share_version
  end
end
