if ENV["COVERAGE"] == "true"
  require "simplecov"
  SimpleCov.start "rails" do
    enable_coverage :branch
  end
end

require_relative "../config/environment"

ENV["RAILS_ENV"] ||= "test"

# Set Plaid to sandbox mode for tests
ENV["PLAID_ENV"] = "sandbox"
ENV["PLAID_CLIENT_ID"] ||= "test_client_id"
ENV["PLAID_SECRET"] ||= "test_secret"

# Fixes Segfaults on M1 Macs when running tests in parallel (temporary workaround)
ENV["PGGSSENCMODE"] = "disable"

require "rails/test_help"
require "minitest/mock"
require "minitest/autorun"
require "mocha/minitest"
require "aasm/minitest"
require "webmock/minitest"
require Rails.root.join("test/support/sql_query_capture").to_s

# Provider code rescues the error VCR raises for an unstubbed request, but not
# WebMock's, so tests with no exchange rate stored depend on VCR being hooked in.
VCR.configure { |config| config.hook_into :webmock }

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors) unless ENV["DISABLE_PARALLELIZATION"] == "true"

    # https://github.com/simplecov-ruby/simplecov/issues/718#issuecomment-538201587
    if ENV["COVERAGE"] == "true"
      parallelize_setup do |worker|
        SimpleCov.command_name "#{SimpleCov.command_name}-#{worker}"
      end

      parallelize_teardown do |worker|
        SimpleCov.result
      end
    end

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # rails-settings-cached keeps an in-memory cache that survives the per-test
    # transaction rollback, so a Setting.* value written in one test leaks into
    # later tests and causes order-dependent failures (e.g. Settings::Hostings
    # reading a stale "" where nil is expected). Reset the cache before every
    # test so each starts from the rolled-back DB state.
    setup { Setting.clear_cache }

    include SqlQueryCapture

    # Add more helper methods to be used by all tests here...
    def sign_in(user)
      post sessions_path, params: { email: user.email, password: user_password_test }
      Current.session = user.sessions.order(:created_at).last
    end

    def with_env_overrides(overrides = {}, &block)
      ClimateControl.modify(**overrides, &block)
    end

    def user_password_test
      "Maybetestpassword817983172!"
    end
  end
end
