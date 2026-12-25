class UsersController < ApplicationController
  before_action :set_user
  before_action :ensure_admin, only: :reset

  def resend_confirmation_email
    if @user.resend_confirmation_email
      redirect_to settings_profile_path, notice: "A new confirmation email is queued to be sent."
    else
      redirect_to settings_profile_path, alert: "No email change is currently pending!"
    end
  end

  def update
    @user = Current.user
    return if admin_family_change_requested? && !ensure_admin

    if email_changed?
      if @user.initiate_email_change(user_params[:email])
        if Rails.application.config.app_mode.self_hosted? && !Setting.require_email_confirmation
          handle_redirect("Your profile has been updated.")
        else
          redirect_to settings_profile_path, notice: "Please check your new email address for confirmation instructions."
        end
      else
        error_message = @user.errors.any? ? @user.errors.full_messages.to_sentence : "Failed to change email address."
        redirect_to settings_profile_path, alert: error_message
      end
    else
      # Lives in the preferences JSON, written under a row lock so concurrent
      # preference writes aren't lost, rather than through update below.
      @user.update_show_balance_updates(user_params[:show_balance_updates]) if user_params.key?(:show_balance_updates)
      if @user.update(user_params.except(:redirect_to, :delete_profile_image, :show_balance_updates))
        @user.profile_image.purge if should_purge_profile_image?

        respond_to do |format|
          format.html { handle_redirect("Your profile has been updated.") }
          format.json { head :ok }
        end
      else
        respond_to do |format|
          format.html { redirect_to settings_profile_path, alert: @user.errors.full_messages.to_sentence }
          format.json { render json: { errors: @user.errors.full_messages }, status: :unprocessable_entity }
        end
      end
    end
  end

  def reset
    FamilyResetJob.perform_later(Current.family)
    redirect_to settings_profile_path, notice: "Your account has been reset. Data will be deleted in the background in some time."
  end

  def destroy
    if @user.deactivate
      Current.session.destroy
      redirect_to root_path, notice: "Your account has been deleted."
    else
      redirect_to settings_profile_path, alert: @user.errors.full_messages.to_sentence
    end
  end

  def rule_prompt_settings
    @user.update!(rule_prompt_settings_params)
    redirect_back_or_to settings_profile_path
  end

  private
    def handle_redirect(notice)
      case user_params[:redirect_to]
      when "onboarding_preferences"
        redirect_to preferences_onboarding_path
      when "home"
        redirect_to root_path
      when "preferences"
        redirect_to settings_preferences_path, notice: notice
      when "tools", "goals"
        redirect_to tools_onboarding_path
      when "trial"
        redirect_to trial_onboarding_path
      when "appearance"
        redirect_to settings_appearance_path, notice: notice
      when "back"
        redirect_back_or_to settings_profile_path, notice: notice
      else
        redirect_to settings_profile_path, notice: notice
      end
    end

    def should_purge_profile_image?
      user_params[:delete_profile_image] == "1" &&
        user_params[:profile_image].blank?
    end

    def email_changed?
      user_params[:email].present? && user_params[:email] != @user.email
    end

    def rule_prompt_settings_params
      params.require(:user).permit(:rule_prompt_dismissed_at, :rule_prompts_disabled)
    end

    def user_params
      family_attrs = [ :name, :currency, :country, :date_format, :timezone, :month_start_day, :id ]
      if Current.user.admin?
        family_attrs.push(:investment_contributions_as_spending, :manual_reconciliation) # Needed for updating existing family
        family_attrs.push(:moniker)
        family_attrs << { enabled_currencies: [] }
      end

      params.require(:user).permit(
        :first_name, :last_name, :email, :profile_image, :redirect_to, :delete_profile_image, :onboarded_at,
        :show_sidebar, :default_period, :default_account_order, :theme, :set_onboarding_preferences_at, :set_onboarding_goals_at,
        :rule_prompts_disabled, :show_balance_updates,
        family_attributes: family_attrs,
        goals: []
      )
    end

    def set_user
      @user = Current.user
    end

    def admin_family_change_requested?
      family_attrs = params.dig(:user, :family_attributes)
      return false if family_attrs.blank?

      moniker_changed = family_attrs[:moniker].present? && family_attrs[:moniker] != Current.family.moniker
      enabled_currencies_changed = family_attrs.key?(:enabled_currencies)
      investment_contributions_as_spending_changed = family_attrs.key?(:investment_contributions_as_spending)
      manual_reconciliation_changed = family_attrs.key?(:manual_reconciliation)

      moniker_changed || enabled_currencies_changed ||
        investment_contributions_as_spending_changed || manual_reconciliation_changed
    end

    def ensure_admin
      return true if Current.user.admin?

      redirect_to settings_profile_path, alert: "You are not authorized to perform this action"
      false
    end
end
