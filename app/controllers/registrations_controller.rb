class RegistrationsController < ApplicationController
  skip_authentication

  layout "auth"

  before_action :ensure_signup_open, if: :self_hosted?

  def new
    @user = User.new
  end

  def create
    @user = User.new(user_params)
    @user.family = Family.new

    if sign_up!
      redirect_to root_path, notice: "You have signed up successfully."
    else
      render :new, status: :unprocessable_entity, alert: "There was a problem signing up."
    end
  end

  private
    def user_params
      params.require(:user).permit(:email, :password, :password_confirmation)
    end

    def sign_up!
      ActiveRecord::Base.transaction do
        User.lock_first_user_role!
        @user.role = User.role_for_new_family_creator

        raise ActiveRecord::Rollback unless @user.save

        @session = create_session_for(@user)
        raise ActiveRecord::Rollback unless @session

        true
      end
    end

    def ensure_signup_open
      return unless Setting.onboarding_state == "closed"

      redirect_to new_session_path, alert: "Signups are currently closed."
    end
end
