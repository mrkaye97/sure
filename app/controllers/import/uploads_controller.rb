class Import::UploadsController < ApplicationController
  include ImportGuestGuardable

  layout "imports"

  before_action :set_import
  before_action :require_import_editable!, only: :update

  def show
  end

  def sample_csv
    template = @import.csv_template if @import.respond_to?(:csv_template)

    unless template
      redirect_to import_upload_path(@import), alert: "A sample CSV is not available for this import type."
      return
    end

    send_data template.to_csv,
      filename: "#{@import.type.underscore.split('_').first}_sample.csv",
      type: "text/csv",
      disposition: "attachment"
  end

  def update
    if @import.is_a?(QifImport)
      handle_qif_upload
    elsif @import.is_a?(SureImport)
      update_sure_import_upload
    elsif @import.is_a?(MonarchImport)
      update_monarch_import_upload
    elsif csv_valid?(csv_str)
      @import.account = import_account_id.present? ? accessible_accounts.find(import_account_id) : nil
      @import.assign_attributes(raw_file_str: csv_str, col_sep: upload_params[:col_sep])
      @import.preset_for_uploaded_csv
      @import.save!(validate: false)

      redirect_to import_configuration_path(@import, template_hint: true), notice: "CSV uploaded successfully."
    else
      flash.now[:alert] = "Must be valid CSV with headers and at least one row of data"

      render :show, status: :unprocessable_entity
    end
  end

  private

    def update_sure_import_upload
      uploaded = upload_params[:ndjson_file]
      unless uploaded.present?
        flash.now[:alert] = "Must be valid NDJSON with at least one record"
        render :show, status: :unprocessable_entity
        return
      end

      if uploaded.size > SureImport.max_ndjson_size
        flash.now[:alert] = "File is too large. Maximum size is #{SureImport.max_ndjson_size / 1.megabyte}MB."
        render :show, status: :unprocessable_entity
        return
      end

      content = uploaded.read
      uploaded.rewind

      if ndjson_valid?(content)
        uploaded.rewind
        @import.ndjson_file.attach(uploaded)
        @import.sync_ndjson_rows_count!
        redirect_to import_path(@import), notice: "NDJSON file uploaded successfully."
      else
        flash.now[:alert] = "Must be valid NDJSON with at least one record"

        render :show, status: :unprocessable_entity
      end
    end

    def update_monarch_import_upload
      files = params.fetch(:import, {}).permit(:balances_file, :transactions_file)
      balances, transactions = files[:balances_file], files[:transactions_file]

      error = if balances.blank?
        "Choose the Monarch balances export."
      elsif [ balances, transactions ].compact.any? { |file| file.size > Import::MAX_CSV_SIZE }
        "File is too large. Maximum size is #{Import::MAX_CSV_SIZE / 1.megabyte}MB."
      elsif [ balances, transactions ].compact.any? { |file| !Import::ALLOWED_CSV_MIME_TYPES.include?(file.content_type) }
        "Invalid file type. Please upload a CSV file."
      end

      unless error
        begin
          @import.attach_exports!(balances_csv: balances.read, transactions_csv: transactions&.read)
          redirect_to import_configuration_path(@import), notice: "Monarch exports uploaded."
          return
        rescue MonarchImport::Exports::Error => e
          error = e.message
        end
      end

      flash.now[:alert] = error
      render :show, status: :unprocessable_entity
    end

    def set_import
      @import = Current.family.imports.find(params[:import_id])
    end

    def handle_qif_upload
      unless QifParser.valid?(csv_str)
        flash.now[:alert] = "Must be a valid QIF file"
        render :show, status: :unprocessable_entity and return
      end

      normalized_qif = QifParser.normalize_encoding(csv_str)

      unless import_account_id.present? || QifParser.parse_accounts(normalized_qif).any?
        flash.now[:alert] = "Please select an account for the QIF import"
        render :show, status: :unprocessable_entity and return
      end

      ActiveRecord::Base.transaction do
        @import.account = accessible_accounts.find(import_account_id) if import_account_id.present?
        @import.raw_file_str = normalized_qif
        @import.save!(validate: false)
        @import.generate_rows_from_csv
        @import.sync_mappings
      end

      redirect_to import_qif_category_selection_path(@import), notice: "QIF file uploaded successfully."
    end

    def csv_str
      @csv_str ||= upload_params[:import_file]&.read || upload_params[:raw_file_str]
    end

    def csv_valid?(str)
      begin
        csv = Import.parse_csv_str(str, col_sep: upload_params[:col_sep])
        return false if csv.headers.empty?
        return false if csv.count == 0
        true
      rescue CSV::MalformedCSVError
        false
      end
    end

    def ndjson_valid?(str)
      return false if str.blank?

      # Check at least first line is valid NDJSON
      first_line = str.lines.first&.strip
      return false if first_line.blank?

      begin
        record = JSON.parse(first_line)
        record.key?("type") && record.key?("data")
      rescue JSON::ParserError
        false
      end
    end

    def upload_params
      params.require(:import).permit(:raw_file_str, :import_file, :ndjson_file, :col_sep)
    end

    def import_account_id
      params.require(:import).permit(:account_id)[:account_id]
    end
end
