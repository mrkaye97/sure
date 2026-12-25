class Settings::HostingsController < ApplicationController
  PAGE_CACHE_RANGE_ERRORS = {
    page_cache_days: "Days to keep cached pages must be a whole number",
    page_cache_max_mb: "Max cache size must be a whole number of megabytes",
    page_cache_cooldown_minutes: "Minutes between rebuilds must be a whole number"
  }.freeze

  layout "settings"

  guard_feature unless: -> { self_hosted? }

  before_action :ensure_admin, only: [ :update, :clear_cache ]
  before_action :ensure_instance_settings_manager, only: [ :update ]
  before_action :ensure_super_admin_for_onboarding, only: :update
  before_action :ensure_super_admin, only: :reset_market_data

  def show
    @breadcrumbs = [
      [ "Home", root_path ],
      [ "Self-Hosting", nil ]
    ]

    @yahoo_finance_health_status = Provider::Registry.get_provider(:yahoo_finance).health_status
  end

  def update
    if hosting_params.key?(:onboarding_state)
      onboarding_state = hosting_params[:onboarding_state].to_s
      Setting.onboarding_state = onboarding_state
    end

    if hosting_params.key?(:require_email_confirmation)
      Setting.require_email_confirmation = hosting_params[:require_email_confirmation]
    end

    if hosting_params.key?(:brand_fetch_client_id)
      Setting.brand_fetch_client_id = hosting_params[:brand_fetch_client_id]
    end

    if hosting_params.key?(:brand_fetch_high_res_logos)
      Setting.brand_fetch_high_res_logos = hosting_params[:brand_fetch_high_res_logos] == "1"
    end

    if hosting_params.key?(:syncs_include_pending)
      Setting.syncs_include_pending = hosting_params[:syncs_include_pending] == "1"
    end

    if hosting_params.key?(:plaid_transactions_refresh_mode)
      mode = hosting_params[:plaid_transactions_refresh_mode].to_s.strip.downcase
      unless Setting::PLAID_TRANSACTIONS_REFRESH_MODES.include?(mode)
        flash[:alert] = "Invalid Plaid transaction refresh mode."
        return redirect_to settings_hosting_path
      end

      Setting.plaid_transactions_refresh_mode = mode
    end

    sync_settings_changed = false

    if hosting_params.key?(:auto_sync_enabled)
      Setting.auto_sync_enabled = hosting_params[:auto_sync_enabled] == "1"
      sync_settings_changed = true
    end

    if hosting_params.key?(:auto_sync_time)
      time_value = hosting_params[:auto_sync_time]
      unless Setting.valid_auto_sync_time?(time_value)
        flash[:alert] = "Invalid sync time format. Please use HH:MM format (e.g., 02:30)."
        return redirect_to settings_hosting_path
      end

      Setting.auto_sync_time = time_value
      Setting.auto_sync_timezone = current_user_timezone
      sync_settings_changed = true
    end

    if sync_settings_changed
      sync_auto_sync_scheduler!
    end

    market_data_sync_settings_changed = false

    if hosting_params.key?(:market_data_sync_enabled)
      Setting.market_data_sync_enabled = hosting_params[:market_data_sync_enabled] == "1"
      market_data_sync_settings_changed = true
    end

    if hosting_params.key?(:market_data_sync_time)
      time_value = hosting_params[:market_data_sync_time]
      unless Setting.valid_auto_sync_time?(time_value)
        flash[:alert] = "Invalid sync time format. Please use HH:MM format (e.g., 02:30)."
        return redirect_to settings_hosting_path
      end

      Setting.market_data_sync_time = time_value
      Setting.market_data_sync_timezone = current_user_timezone
      market_data_sync_settings_changed = true
    end

    if market_data_sync_settings_changed
      sync_market_data_scheduler!
    end

    Setting::PAGE_CACHE_SETTINGS.each do |key, (range, _default)|
      next unless hosting_params.key?(key) && Setting.page_cache_env_value(key).nil?

      raw = hosting_params[key].to_s.strip
      value = raw.presence && (Integer(raw, 10) rescue nil)
      if raw.present? && !range.cover?(value)
        raise Setting::ValidationError, "#{PAGE_CACHE_RANGE_ERRORS.fetch(key.to_sym)} from #{range.min} to #{range.max}."
      end
      Setting.public_send("#{key}=", value)
    end

    redirect_to settings_hosting_path, notice: "Settings updated"
  rescue Setting::ValidationError => error
    flash.now[:alert] = error.message
    render :show, status: :unprocessable_entity
  end

  def clear_cache
    DataCacheClearJob.perform_later(Current.family)
    redirect_to settings_hosting_path, notice: "Data cache has been cleared. This may take a few moments to complete."
  end

  def reset_market_data
    case MarketDataResetJob.enqueue_once
    when :queued then redirect_to settings_hosting_path, notice: "Market data reset queued. Rates and prices will be re-imported, then all accounts will sync."
    when :already_queued then redirect_to settings_hosting_path, notice: "A market data reset is already queued or running."
    else redirect_to settings_hosting_path, alert: "The market data reset could not be queued. Nothing was deleted; please try again."
    end
  end

  private
    # Strong parameters for the self-hosting settings form.
    def hosting_params
      return ActionController::Parameters.new unless params.key?(:setting)
      params.require(:setting).permit(:onboarding_state, :require_email_confirmation, :brand_fetch_client_id, :brand_fetch_high_res_logos, :syncs_include_pending, :plaid_transactions_refresh_mode, :auto_sync_enabled, :auto_sync_time, :market_data_sync_enabled, :market_data_sync_time, :page_cache_days, :page_cache_max_mb, :page_cache_cooldown_minutes)
    end

    def ensure_admin
      redirect_to settings_hosting_path, alert: "You are not authorized to perform this action" unless Current.user.admin?
    end

    # Everything under params[:setting] is stored in the global Setting and
    # applies to every family.
    def ensure_instance_settings_manager
      return unless params.key?(:setting)
      redirect_to settings_hosting_path, alert: "You are not authorized to perform this action" unless Current.user.manages_instance_settings?
    end

    def ensure_super_admin
      redirect_to settings_hosting_path, alert: "You are not authorized to perform this action" unless Current.user.super_admin?
    end

    def ensure_super_admin_for_onboarding
      return unless hosting_params.key?(:onboarding_state)
      redirect_to settings_hosting_path, alert: "You are not authorized to perform this action" unless Current.user.super_admin?
    end

    def sync_auto_sync_scheduler!
      AutoSyncScheduler.sync!
    rescue StandardError => error
      Rails.logger.error("[AutoSyncScheduler] Failed to sync scheduler: #{error.message}")
      Rails.logger.error(error.backtrace.join("\n"))
      flash[:alert] = "Settings saved, but failed to update the sync schedule. Please try again or check the server logs."
    end

    def sync_market_data_scheduler!
      MarketDataScheduler.sync!
    rescue StandardError => error
      Rails.logger.error("[MarketDataScheduler] Failed to sync scheduler: #{error.message}")
      Rails.logger.error(error.backtrace.join("\n"))
      MarketDataScheduler.capture_sync_failure(error, source: self.class.name, user: Current.user)
      flash[:alert] = "Settings saved, but failed to update the sync schedule. Please try again or check the server logs."
    end

    def current_user_timezone
      Current.family&.timezone.presence || "UTC"
    end
end
