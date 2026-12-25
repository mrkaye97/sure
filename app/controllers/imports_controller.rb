class ImportsController < ApplicationController
  include SettingsHelper

  before_action :set_import, only: %i[show update publish destroy revert apply_template cancel]
  before_action :reject_guest_family_config_import!, except: %i[index new show]
  before_action :reject_guest_new_categories_or_tags!, only: :publish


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
    # A failed import can stop being publishable, for example when a Monarch
    # destination gained trades. The import page then sends it back to the
    # step that needs a new choice.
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

    if file.present? && sure_import_request?
      create_sure_import(file)
      return
    end

    # This type requires a file; without one (e.g. a dropped multipart part) don't fall through to a bogus TransactionImport.
    if file.blank? && sure_import_request?
      redirect_to new_import_path, alert: "We didn't receive your file. Please try uploading it again."
      return
    end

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
      import.preset_for_uploaded_csv
      import.save!

      redirect_to import_configuration_path(import), notice: "CSV uploaded successfully."
    else
      redirect_to import_upload_path(import)
    end
  rescue ActionController::ParameterMissing
    redirect_to new_import_path, alert: "We didn't receive your file. Please try uploading it again."
  end

  def show
    unless @import.requires_csv_workflow?
      if !@import.uploaded?
        redirect_to import_upload_path(@import), alert: "Please finalize your file upload."
      elsif @import.is_a?(MonarchImport) && (@import.pending? || @import.failed?) && !@import.publishable?
        redirect_to import_configuration_path(@import), alert: (@import.failed? && @import.error.presence) || "Please finalize your mappings before proceeding."
      end
      return
    end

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

    def reject_guest_family_config_import!
      type = @import ? @import.type : params.dig(:import, :type).to_s
      require_non_guest! if Import::FAMILY_CONFIG_TYPES.include?(type)
    end

    # Categories and tags are family-wide configuration, so a guest's import
    # must map every category and tag to an existing one (or leave it empty).
    def reject_guest_new_categories_or_tags!
      return unless Current.user.guest? && @import.creates_categories_or_tags?

      deny_import_change("Guests can't create categories or tags. Map them to existing ones or leave them empty.", fallback: import_confirm_path(@import))
    end

    def deny_import_change(alert, fallback:)
      respond_to do |format|
        format.html { redirect_back_or_to fallback, alert: alert }
        format.turbo_stream { head :forbidden }
        format.json { head :forbidden }
        format.any { head :forbidden }
      end
    end

    def sure_import_request?
      params.dig(:import, :type) == "SureImport"
    end

    def create_sure_import(file)
      if file.size > SureImport.max_ndjson_size
        redirect_to new_import_path, alert: "File is too large. Maximum size is #{SureImport.max_ndjson_size / 1.megabyte}MB."
        return
      end

      ext = File.extname(file.original_filename.to_s).downcase
      unless ext.in?(%w[.ndjson .json])
        redirect_to new_import_path, alert: "Invalid file type or format. Please upload a valid .ndjson or .json export file."
        return
      end

      content = file.read
      file.rewind
      unless SureImport.valid_ndjson_first_line?(content)
        redirect_to new_import_path, alert: "Invalid file type or format. Please upload a valid .ndjson or .json export file."
        return
      end

      import = Current.family.imports.create!(type: "SureImport")
      import.ndjson_file.attach(
        io: StringIO.new(content),
        filename: file.original_filename,
        content_type: file.content_type
      )
      import.sync_ndjson_rows_count!

      redirect_to import_path(import), notice: "NDJSON file uploaded successfully."
    end
end
