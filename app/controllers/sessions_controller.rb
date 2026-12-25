class SessionsController < ApplicationController
  before_action :set_session, only: :destroy
  skip_authentication only: %i[index new create]

  layout "auth"

  # Handle GET /sessions (usually from browser back button)
  def index
    redirect_to new_session_path
  end

  def new
    @email = params[:email]
    @password = params[:password]
  end

  def create
    user = User.authenticate_by_email(email: params[:email], password: params[:password])

    if user.nil?
      flash.now[:alert] = "Invalid email or password."
      render :new, status: :unprocessable_entity
    elsif !user.active?
      flash.now[:alert] = "This account has been deactivated. Please contact an administrator."
      render :new, status: :unprocessable_entity
    elsif (@session = create_session_for(user, password_fingerprint: user.password_fingerprint))
      redirect_to root_path
    else
      redirect_to new_session_path, alert: "This account has been deactivated. Please contact an administrator."
    end
  end

  def destroy
    @session.destroy
    redirect_to new_session_path, notice: "You have signed out successfully."
  end

  private
    def set_session
      @session = Current.user.sessions.find(params[:id])
    end
end
