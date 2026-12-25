require "test_helper"

class Admin::SystemHealthControllerTest < ActionDispatch::IntegrationTest
  test "super admin can view the system health page" do
    sign_in users(:sure_support_staff)
    SidekiqHealth.any_instance.stubs(:healthy?).returns(true)
    SidekiqHealth.any_instance.stubs(:processes_count).returns(1)
    SidekiqHealth.any_instance.stubs(:last_heartbeat_at).returns(Time.current)
    SidekiqHealth.any_instance.stubs(:max_queue_latency).returns(0.0)
    SidekiqHealth.any_instance.stubs(:enqueued_count).returns(0)
    SidekiqHealth.any_instance.stubs(:retry_count).returns(0)
    SidekiqHealth.any_instance.stubs(:failed_count).returns(0)
    SidekiqHealth.any_instance.stubs(:processed_count).returns(42)
    SidekiqHealth.any_instance.stubs(:queue_breakdown).returns([ [ "default", 0, 0.0 ] ])

    get admin_system_health_url

    assert_response :success
    assert_match(/Sidekiq status/, response.body)
    assert_match(/Healthy/, response.body)
    # Nothing in the queue table takes focus, so on a narrow screen the scroll
    # area has to be a named tab stop of its own for a keyboard to scroll it.
    assert_select "[role='region'][aria-label='Queues']"
  end

  test "renders degraded state with reason when Sidekiq is unhealthy" do
    sign_in users(:sure_support_staff)
    SidekiqHealth.any_instance.stubs(:healthy?).returns(false)
    SidekiqHealth.any_instance.stubs(:reason).returns(:no_worker_processes)
    SidekiqHealth.any_instance.stubs(:processes_count).returns(0)
    SidekiqHealth.any_instance.stubs(:last_heartbeat_at).returns(nil)
    SidekiqHealth.any_instance.stubs(:max_queue_latency).returns(0.0)
    SidekiqHealth.any_instance.stubs(:enqueued_count).returns(7)
    SidekiqHealth.any_instance.stubs(:retry_count).returns(0)
    SidekiqHealth.any_instance.stubs(:failed_count).returns(0)
    SidekiqHealth.any_instance.stubs(:processed_count).returns(0)
    SidekiqHealth.any_instance.stubs(:queue_breakdown).returns([])

    get admin_system_health_url

    assert_response :success
    assert_match(/Degraded/, response.body)
    assert_match(/No Sidekiq worker process is connected/, response.body)
  end

  test "non super admin is redirected away" do
    sign_in users(:family_admin)

    get admin_system_health_url

    assert_redirected_to root_path
  end

  test "unauthenticated user is redirected to sign in" do
    get admin_system_health_url

    assert_redirected_to new_session_path
  end

  test "configuration tab does not expose configured mailer or storage values" do
    sign_in users(:sure_support_staff)
    stub_healthy_sidekiq
    ApplicationMailer.stubs(:perform_deliveries).returns(true)
    ApplicationMailer.stubs(:delivery_method).returns(:smtp)
    ApplicationMailer.stubs(:smtp_settings).returns({
      address: "smtp.private.test", port: 587, user_name: "private-user", password: "private-password"
    })
    ApplicationMailer.stubs(:default).returns({ from: "Sure <private-sender@private.test>" })
    ApplicationMailer.stubs(:default_url_options).returns({ host: "private-domain.test" })
    Rails.application.config.active_storage.stubs(:service).returns(:generic_s3)
    Rails.application.config.active_storage.stubs(:service_configurations).returns({
      generic_s3: {
        service: "S3", region: "private-region", bucket: "private-bucket", endpoint: "https://private-endpoint.test",
        access_key_id: "private-access-key", secret_access_key: "private-secret"
      }
    })

    get admin_system_health_url(tab: "configuration")

    assert_response :success
    assert_select "[data-testid='configuration-smtp'] span", text: "Configured"
    assert_select "[data-testid='configuration-storage'] span", text: "Configured"
    assert_no_match(/private-|smtp.private.test/, response.body)
  end

  test "optional services are at the bottom with neutral absent statuses and collapsed guidance" do
    sign_in users(:sure_support_staff)
    stub_healthy_sidekiq
    get admin_system_health_url(tab: "configuration")

    assert_response :success
    assert_select "[data-testid='configuration-health'] > :last-child[data-testid='optional-services']" do
      assert_select "h2", text: "Optional services"
      assert_select "details:not([open])", count: 5
      %w[Sentry Skylight Stripe PostHog Logtail].each do |name|
        assert_select "summary span", text: name
      end
      assert_select "input, form, button", count: 0
    end
  end

  test "provider settings links belong only to the two provider cards in self hosted mode" do
    sign_in users(:sure_support_staff)
    stub_healthy_sidekiq
    Rails.application.config.stubs(:app_mode).returns("self_hosted".inquiry)
    ClimateControl.modify("EXCHANGE_RATE_PROVIDER" => "private-invalid-provider") do
      get admin_system_health_url(tab: "configuration")
    end
    %w[securities exchange_rates].each do |key|
      assert_select "[data-testid='configuration-#{key}'] a[href=?]", settings_hosting_path, count: 1
    end
    assert_select "[data-testid='configuration-health'] a[href=?]", settings_hosting_path, count: 2
    assert_select "[data-testid='configuration-exchange_rates']" do
      assert_select "span", text: "Not configured"
      assert_select "li", text: /Automatic rate lookups fail/
    end
    assert_no_match(/private-invalid-provider/, response.body)
    Rails.application.config.stubs(:app_mode).returns("managed".inquiry)
    get admin_system_health_url(tab: "configuration")
    assert_select "[data-testid='configuration-health'] a[href=?]", settings_hosting_path, count: 0
  end

  test "configuration tab preserves super admin authorization" do
    ConfigurationHealth.expects(:new).never
    get admin_system_health_url(tab: "configuration")
    assert_redirected_to new_session_path

    sign_in users(:family_admin)
    get admin_system_health_url(tab: "configuration")
    assert_redirected_to root_path
  end

  private
    def worker_snapshot(overrides = {})
      WorkerAiHealth::Snapshot.new(
        **{
          process_identity: "worker:1",
          hostname: "worker",
          pid: 1,
          checked_at: Time.current,
          effective_provider: :openai,
          llm_model: "gpt-4.1",
          llm_endpoint: "https://api.openai.com/v1",
          llm_request_timeout: 60,
          function_calling_status: :supported,
          vector_store_adapter: nil,
          embedding_model: nil,
          embedding_endpoint: nil,
          embedding_dimensions: nil,
          llm_status: :passing,
          vector_store_status: :not_configured,
          failure_codes: []
        }.merge(overrides)
      )
    end

    def credentialed_url(scheme:, host:, port:, user:, password:, path: nil, query: nil)
      URI::Generic.build(
        scheme: scheme,
        userinfo: "#{user}:#{password}",
        host: host,
        port: port,
        path: path,
        query: query
      ).to_s
    end

    def probe_result(status, failure_code: nil, http_status: nil)
      AiHealth::Probe::Result.new(
        status: status,
        checked_at: status.in?([ :passing, :failing ]) ? Time.current : nil,
        failure_code: failure_code,
        http_status: http_status
      )
    end

    def with_ai_environment(overrides = {}, &block)
      ClimateControl.modify(AI_ENVIRONMENT.merge(overrides), &block)
    end

    def stub_healthy_sidekiq
      SidekiqHealth.any_instance.stubs(:healthy?).returns(true)
      SidekiqHealth.any_instance.stubs(:processes_count).returns(1)
      SidekiqHealth.any_instance.stubs(:last_heartbeat_at).returns(Time.current)
      SidekiqHealth.any_instance.stubs(:max_queue_latency).returns(0.0)
      SidekiqHealth.any_instance.stubs(:enqueued_count).returns(0)
      SidekiqHealth.any_instance.stubs(:retry_count).returns(0)
      SidekiqHealth.any_instance.stubs(:failed_count).returns(0)
      SidekiqHealth.any_instance.stubs(:processed_count).returns(42)
      SidekiqHealth.any_instance.stubs(:queue_breakdown).returns([ [ "default", 0, 0.0 ] ])
    end
end
