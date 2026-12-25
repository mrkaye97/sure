require "test_helper"

class AccountableSparklinesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "should get show for depository" do
    get accountable_sparkline_url("depository")
    assert_response :success
  end

  test "show does not trigger auto-sync" do
    Sync.destroy_all
    Family.any_instance.expects(:sync_later).never

    get accountable_sparkline_url("depository")

    assert_response :success
  end

  test "show renders an empty series without a trend" do
    empty_series = Series.new(
      start_date: 1.day.ago.to_date,
      end_date: Date.current,
      interval: "1 day",
      values: []
    )
    Rails.cache.clear
    Balance::ChartSeriesBuilder.any_instance.expects(:balance_series).returns(empty_series)

    get accountable_sparkline_url("depository")

    assert_response :success
    assert_select "p.font-mono", count: 0
  end

  test "group sparkline only includes accounts the user can access" do
    member = users(:family_member)
    sign_in member
    Rails.cache.clear

    requested_account_ids = nil
    Balance::ChartSeriesBuilder.expects(:new).with do |args|
      requested_account_ids = args[:account_ids]
    end.returns(stub(balance_series: empty_series))

    get accountable_sparkline_url("depository")

    assert_response :success
    assert_includes requested_account_ids, accounts(:depository).id
    assert_not_includes requested_account_ids, accounts(:connected).id
    assert_equal member.accessible_accounts.visible.where(accountable_type: "Depository").pluck(:id).sort,
                 requested_account_ids.sort
  end

  test "group sparkline cache is not shared between users with different access" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)

    get accountable_sparkline_url("depository")
    assert_response :success

    sign_in users(:family_member)

    requested_account_ids = nil
    Balance::ChartSeriesBuilder.expects(:new).with do |args|
      requested_account_ids = args[:account_ids]
    end.returns(stub(balance_series: empty_series))

    get accountable_sparkline_url("depository")

    assert_response :success
    assert_not_nil requested_account_ids, "member must not be served the admin's cached series"
    assert_not_includes requested_account_ids, accounts(:connected).id
  end

  test "group sparkline cache is invalidated when account ownership moves without a share change" do
    member = users(:family_member)
    sign_in member
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)

    get accountable_sparkline_url("depository")
    assert_response :success

    # Same write as User#reassign_owned_accounts!: no share row and no account
    # timestamp changes, but the member now owns (and can see) the account.
    Account.where(id: accounts(:connected).id).update_all(owner_id: member.id)

    requested_account_ids = nil
    Balance::ChartSeriesBuilder.expects(:new).with do |args|
      requested_account_ids = args[:account_ids]
    end.returns(stub(balance_series: empty_series))

    get accountable_sparkline_url("depository")

    assert_response :success
    assert_includes requested_account_ids, accounts(:connected).id
  end

  test "sparkline skips accounts excluded from reports" do
    accounts(:connected).update!(exclude_from_reports: true)

    account_ids = sparkline_account_ids("depository")

    assert_includes account_ids, accounts(:depository).id
    assert_not_includes account_ids, accounts(:connected).id
  end

  private
    def empty_series
      Series.new(start_date: 1.day.ago.to_date, end_date: Date.current, interval: "1 day", values: [])
    end

    def sparkline_account_ids(accountable_key, clear_cache: true)
      Rails.cache.clear if clear_cache
      account_ids = nil
      builder = mock("chart_series_builder")
      builder.stubs(:balance_series).returns(empty_series)
      Balance::ChartSeriesBuilder.expects(:new).with { |args| account_ids = args[:account_ids]; true }.returns(builder)

      get accountable_sparkline_url(accountable_key)

      assert_response :success
      account_ids
    end
end
