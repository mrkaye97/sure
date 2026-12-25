class ApplicationMailer < ActionMailer::Base
  default from: email_address_with_name(
    ENV.fetch("EMAIL_SENDER", "sender@sure.local"),
    "#{Rails.configuration.x.brand_name} #{Rails.configuration.x.product_name}"
  )
  layout "mailer"

  before_action :assign_branding

  helper_method :product_name, :brand_name

  class << self
    def smtp_configured?
      return false unless perform_deliveries && delivery_method == :smtp

      settings = smtp_settings.symbolize_keys
      settings[:address].present? &&
        (settings[:port].nil? || (1..65_535).cover?(Integer(settings[:port], exception: false))) &&
        sender_configured? &&
        default_url_options[:host].present? &&
        # Unauthenticated relays are fine; half a credential pair is not.
        settings[:user_name].present? == settings[:password].present?
    end

    private
      def sender_configured?
        sender = Mail::Address.new(default[:from].to_s)
        sender.local.present? && sender.domain.present? && sender.address != "sender@sure.local"
      rescue Mail::Field::ParseError
        false
      end
  end

  private
    def assign_branding
      @product_name = product_name
      @brand_name = brand_name
    end

    def product_name
      Rails.configuration.x.product_name
    end

    def brand_name
      Rails.configuration.x.brand_name
    end
end
