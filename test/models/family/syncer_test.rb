require "test_helper"

class Family::SyncerTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  setup do
    @family = families(:dylan_family)
  end

  test "applies rules in one ordered run per family after sync" do
    syncer = Family::Syncer.new(@family)

    assert_enqueued_with(job: ApplyRulesJob, args: [ @family, { warm_reports: true } ]) do
      syncer.perform_post_sync
    end
    assert_no_enqueued_jobs(only: RuleJob)
  end

  # Issue #2925: merchants whose website arrived before Brandfetch was
  # configured get their logo on the next sync.
  test "backfills provider merchant logos after sync" do
    @family.expects(:backfill_provider_merchant_logos).once

    Family::Syncer.new(@family).perform_post_sync
  end

  test "a logo backfill failure does not stop rules from being applied" do
    ProviderMerchant.stubs(:backfill_logos).raises(StandardError, "boom")

    assert_enqueued_with(job: ApplyRulesJob, args: [ @family, { warm_reports: true } ]) do
      Family::Syncer.new(@family).perform_post_sync
    end
  end

  private
    def syncable_item_associations
      Family.reflect_on_all_associations(:has_many).select do |association|
        association.name.to_s.end_with?("_items") &&
          association.klass.included_modules.include?(Syncable)
      rescue NameError
        false
      end
    end
end
