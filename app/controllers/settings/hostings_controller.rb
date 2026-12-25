class Settings::HostingsController < ApplicationController
  layout "settings"

  guard_feature unless: -> { self_hosted? }

  before_action :ensure_admin, only: [ :update, :clear_cache ]
  before_action :ensure_instance_settings_manager, only: [ :update ]
  before_action :ensure_super_admin_for_onboarding, only: :update
  before_action :ensure_super_admin, only: :reset_market_data

  def show
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.self_hosting"), nil ]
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

    if hosting_params.key?(:invite_only_default_family_id)
      value = hosting_params[:invite_only_default_family_id].presence
      Setting.invite_only_default_family_id = value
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
        flash[:alert] = t(".invalid_plaid_refresh_mode")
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
        flash[:alert] = t(".invalid_sync_time")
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
        flash[:alert] = t(".invalid_sync_time")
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
        raise Setting::ValidationError, t(".invalid_#{key}", minimum: range.min, maximum: range.max)
      end
      Setting.public_send("#{key}=", value)
    end

    redirect_to settings_hosting_path, notice: t(".success")
  rescue Setting::ValidationError => error
    flash.now[:alert] = error.message
    render :show, status: :unprocessable_entity
  end

  def clear_cache
    DataCacheClearJob.perform_later(Current.family)
    redirect_to settings_hosting_path, notice: t(".cache_cleared")
  end

  def reset_market_data
    case MarketDataResetJob.enqueue_once
    when :queued then redirect_to settings_hosting_path, notice: t(".market_data_reset")
    when :already_queued then redirect_to settings_hosting_path, notice: t(".market_data_reset_already_queued")
    else redirect_to settings_hosting_path, alert: t(".market_data_reset_failed")
    end
  end

  private
    # Strong parameters for the self-hosting settings form.
    def hosting_params
      return ActionController::Parameters.new unless params.key?(:setting)
      params.require(:setting).permit(:onboarding_state, :require_email_confirmation, :invite_only_default_family_id, :brand_fetch_client_id, :brand_fetch_high_res_logos, :syncs_include_pending, :plaid_transactions_refresh_mode, :auto_sync_enabled, :auto_sync_time, :market_data_sync_enabled, :market_data_sync_time, :page_cache_days, :page_cache_max_mb, :page_cache_cooldown_minutes)
    end

    def ensure_admin
      redirect_to settings_hosting_path, alert: t(".not_authorized") unless Current.user.admin?
    end

    # Everything under params[:setting] is stored in the global Setting and
    # applies to every family.
    def ensure_instance_settings_manager
      return unless params.key?(:setting)
      redirect_to settings_hosting_path, alert: t(".not_authorized") unless Current.user.manages_instance_settings?
    end

    def ensure_super_admin
      redirect_to settings_hosting_path, alert: t("settings.hostings.not_authorized") unless Current.user.super_admin?
    end

    def ensure_super_admin_for_onboarding
      onboarding_params = %i[onboarding_state invite_only_default_family_id]
      return unless onboarding_params.any? { |p| hosting_params.key?(p) }
      redirect_to settings_hosting_path, alert: t(".not_authorized") unless Current.user.super_admin?
    end

    def sync_auto_sync_scheduler!
      AutoSyncScheduler.sync!
    rescue StandardError => error
      Rails.logger.error("[AutoSyncScheduler] Failed to sync scheduler: #{error.message}")
      Rails.logger.error(error.backtrace.join("\n"))
      flash[:alert] = t(".scheduler_sync_failed")
    end

    def sync_market_data_scheduler!
      MarketDataScheduler.sync!
    rescue StandardError => error
      Rails.logger.error("[MarketDataScheduler] Failed to sync scheduler: #{error.message}")
      Rails.logger.error(error.backtrace.join("\n"))
      MarketDataScheduler.capture_sync_failure(error, source: self.class.name, user: Current.user)
      flash[:alert] = t(".scheduler_sync_failed")
    end

    def current_user_timezone
      Current.family&.timezone.presence || "UTC"
    end
end
