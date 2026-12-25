class PasswordMailer < ApplicationMailer
  def password_reset
    @user = params[:user]
    @subject = "#{product_name}: Reset your password"
    @cta = "Reset your password"

    mail to: @user.email, subject: @subject
  end
end
