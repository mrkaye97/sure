class PropertiesController < ApplicationController
  include AccountableResource, StreamExtensions

  before_action :set_property, only: [ :balances, :address, :update_balances, :update_address ]
  before_action :require_property_write_permission!, only: [ :update_balances, :update_address ]

  helper_method :purchase_value

  def new
    @account = Current.family.accounts.build(accountable: Property.new)
  end

  def create

    @account = Current.family.accounts.create!(
      property_params.merge(
        balance: 0,
        status: "draft",
        owner: Current.user,
        currency: property_params[:currency].presence || Current.family.currency
      )
    )
    @account.accountable.lock_saved_attributes!
    @account.auto_share_with_family! if Current.family.share_all_by_default?

    redirect_to balances_property_path(@account)
  end

  def update
    if @account.update(property_params)
      @account.accountable.lock_saved_attributes!
      @success_message = "Property details updated successfully."

      if @account.active?
        render :edit
      else
        redirect_to balances_property_path(@account)
      end
    else
      @error_message = "Unable to update property details."
      render :edit, status: :unprocessable_entity
    end
  end

  def edit
  end

  def balances
  end

  def update_balances
    if balance_params[:currency].present? && !known_currency?(balance_params[:currency])
      return render_balances_error(t(".invalid_currency"))
    end

    if @account.draft? && !purchase_value.valid_date?
      return render_balances_error(t(".invalid_purchase_date"))
    end

    result = nil
    Account.transaction do
      @account.update!(currency: balance_params[:currency]) if balance_params[:currency].present?
      result = if @account.draft?
        purchase_value.save(balance_params[:balance].to_d)
      else
        @account.set_current_balance(balance_params[:balance].to_d)
      end
      raise ActiveRecord::Rollback unless result.success?
    end

    if result&.success?
      @success_message = "Balance updated successfully."

      if @account.active?
        render :balances
      else
        redirect_to address_property_path(@account)
      end
    else
      render_balances_error(result&.error)
    end
  end

  def address
    @property = @account.property
    @property.address ||= Address.new
  end

  def update_address
    if @account.property.update(address_params)
      if @account.draft?
        @account.activate!

        # The property setup wizard (create → balances → address) is multi-step,
        # so the original `?return_to=` only survives in the session (captured by
        # StoreLocation), not as a threaded form param. Honor it on completion so
        # flows that start elsewhere land back where they
        # started instead of on the account page. Sanitized + consumed: the
        # turbo_stream branch below isn't covered by Rails' redirect host-guard,
        # so an unsafe value must not reach stream_redirect_to.
        return_path = safe_return_to(session.delete(:return_to)) || account_path(@account)

        respond_to do |format|
          format.html { redirect_to return_path }
          format.turbo_stream { stream_redirect_to return_path }
        end
      else
        @success_message = "Address updated successfully."
        render :address
      end
    else
      @error_message = "Unable to update address. Please check the required fields."
      render :address, status: :unprocessable_entity
    end
  end

  private
    def balance_params
      params.require(:account).permit(:balance, :currency, :purchase_date)
    end

    def purchase_value
      @purchase_value ||= Property::PurchaseValue.new(
        @account, date: (balance_params[:purchase_date] if params[:account].is_a?(ActionController::Parameters))
      )
    end

    # Re-renders the value step with what the user typed, not the saved value.
    # A currency the app doesn't know is left out, since the form can't render it.
    def render_balances_error(message)
      submitted = balance_params.slice(:balance, :currency).compact_blank
      submitted.delete(:currency) unless known_currency?(submitted[:currency])
      @account.assign_attributes(submitted)
      @submitted_balance = submitted.key?(:balance)
      @error_message = message
      render :balances, status: :unprocessable_entity
    end

    def known_currency?(code)
      Money::Currency.all.key?(code.to_s.downcase)
    end

    def address_params
      params.require(:property)
            .permit(address_attributes: [ :line1, :line2, :locality, :region, :country, :postal_code ])
    end

    def property_params
      params.require(:account)
            .permit(
              :name,
              :currency,
              :accountable_type,
              :institution_name,
              :institution_domain,
              :notes,
              accountable_attributes: [ :id, :subtype, :year_built, :area_unit, :area_value, :cost_tag_id ]
            )
    end

    def set_property
      @account = accessible_accounts.find(params[:id])
      @property = @account.property
    end

    def require_property_write_permission!
      require_account_permission!(@account)
    end
end
