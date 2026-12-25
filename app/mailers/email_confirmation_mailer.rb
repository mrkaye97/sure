class EmailConfirmationMailer < ApplicationMailer
  def confirmation_email
    @user = params[:user]
    @subject = "#{product_name}: Confirm your email change"
    @cta = "Confirm email change"
    @confirmation_url = new_email_confirmation_url(token: @user.generate_token_for(:email_confirmation))

    mail to: @user.unconfirmed_email, subject: @subject
  end
end
