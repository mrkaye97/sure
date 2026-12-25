class ImportsController < ApplicationController
  include SettingsHelper

  before_action :set_import, only: %i[show update publish destroy revert apply_template cancel]
  before_action :reject_guest_new_categories!, only: :publish


  def update
    account_id = params.dig(:import, :account_id)

    if account_id.present?
      account = accessible_accounts.find_by(id: account_id)
      unless account
        redirect_back_or_to import_path(@import), alert: "Account not found."
        return
      end

      @import.update!(account: account)
    end

    redirect_to import_path(@import), notice: "Account saved."
  end

  def publish
    return redirect_to import_path(@import) if @import.failed? && !@import.publishable?

    @import.publish_later

    redirect_to import_path(@import), notice: "Your import has started in the background."
  rescue Import::EnqueueFailedError
    redirect_to import_path(@import), alert: "The import couldn't be queued. Nothing was published — please try again."
  rescue Import::AlreadyClaimedError
    # Another publish got the row lock first; its job is the one
    # that will publish, so this request must not enqueue a second one.
    redirect_to import_path(@import), alert: "This import is already being processed. Check it again in a moment."
  rescue Import::MaxRowCountExceededError
    redirect_back_or_to import_path(@import), alert: "Your import exceeds the maximum row count of #{@import.max_row_count}."
  rescue Import::InvalidRowDataError => error
    redirect_to import_clean_path(@import, view: "errors"), alert: error.message
  end

  def cancel
    if @import.force_fail!
      redirect_to imports_path, notice: "Import marked as failed. You can try again from the import page."
    else
      redirect_to imports_path, alert: "This import can't be marked as failed right now — its job may still be running. Try again once it has been inactive for an hour."
    end
  end

  def index
    @pagy, @imports = pagy(Current.family.imports.where(type: Import::TYPES).ordered, limit: safe_per_page)
    @breadcrumbs = [
      [ "Home", root_path ],
      [ "Imports", imports_path ]
    ]
    respond_to do |format|
      format.html { render layout: "settings" }
    end
  end

  def new
    @pending_import = Current.family.imports.ordered.pending.first
  end

  def create
    file = import_params[:import_file]

    type = params.dig(:import, :type).to_s
    type = "TransactionImport" unless Import::TYPES.include?(type)

    account = accessible_accounts.find_by(id: params.dig(:import, :account_id))
    import = Current.family.imports.create!(
      type: type,
      account: account,
      date_format: Current.family.date_format,
    )

    if file.present?
      if file.size > Import::MAX_CSV_SIZE
        import.destroy
        redirect_to new_import_path, alert: "File is too large. Maximum size is #{Import::MAX_CSV_SIZE / 1.megabyte}MB."
        return
      end

      unless Import::ALLOWED_CSV_MIME_TYPES.include?(file.content_type)
        import.destroy
        redirect_to new_import_path, alert: "Invalid file type. Please upload a CSV file."
        return
      end

      # Stream reading is not fully applicable here as we store the raw string in the DB,
      # but we have validated size beforehand to prevent memory exhaustion from massive files.
      import.raw_file_str = file.read
      import.save!

      redirect_to import_configuration_path(import), notice: "CSV uploaded successfully."
    else
      redirect_to import_upload_path(import)
    end
  rescue ActionController::ParameterMissing
    redirect_to new_import_path, alert: "We didn't receive your file. Please try uploading it again."
  end

  def show
    if !@import.uploaded?
      redirect_to import_upload_path(@import), alert: "Please finalize your file upload."
    elsif !@import.publishable?
      next_path = @import.mapping_steps.empty? ? import_clean_path(@import) : import_confirm_path(@import)
      redirect_to next_path, alert: "Please finalize your mappings before proceeding."
    end
  end

  def revert
    @import.revert_later
    redirect_to imports_path, notice: "Import is reverting in the background."
  end

  def apply_template
    if @import.suggested_template
      @import.apply_template!(@import.suggested_template)
      redirect_to import_configuration_path(@import), notice: "Template applied."
    else
      redirect_to import_configuration_path(@import), alert: "No template found, please manually configure your import."
    end
  end

  def destroy
    @import.destroy

    redirect_to imports_path, notice: "Your import has been deleted."
  end

  private
    def set_import
      @import = Current.family.imports.includes(:account).find(params[:id])
    end

    def import_params
      params.require(:import).permit(:import_file)
    end

    # Categories are family-wide configuration, so a guest's import
    # must map every category to an existing one (or leave it empty).
    def reject_guest_new_categories!
      return unless Current.user.guest? && @import.creates_categories?

      deny_import_change("Guests can't create categories. Map them to existing ones or leave them empty.", fallback: import_confirm_path(@import))
    end

    def deny_import_change(alert, fallback:)
      respond_to do |format|
        format.html { redirect_back_or_to fallback, alert: alert }
        format.turbo_stream { head :forbidden }
        format.json { head :forbidden }
        format.any { head :forbidden }
      end
    end
end
