class TransactionAttachmentsController < ApplicationController
  before_action :set_transaction
  before_action :set_attachment, only: [ :show, :destroy ]

  def show
    disposition = params[:disposition] == "attachment" ? "attachment" : "inline"
    redirect_to rails_blob_url(@attachment, disposition: disposition)
  end

  def create
    files = Array.wrap(params[:attachments] || params[:attachment]).compact_blank
    Transaction::AttachmentUpload.new(@transaction).call(files, deduplicate: false)
    message = files.one? ? "Attachment uploaded successfully" : "#{files.size} attachments uploaded successfully"
    respond_to do |format|
      format.html { redirect_back_or_to transaction_path(@transaction), notice: message }
      format.turbo_stream { flash.now[:notice] = message }
    end
  rescue Transaction::AttachmentUpload::Invalid => e
    message = e.is_a?(Transaction::AttachmentUpload::InvalidFile) ? "Failed to upload attachment: #{e.message}" : e.message
    respond_to do |format|
      format.html { redirect_back_or_to transaction_path(@transaction), alert: message }
      format.turbo_stream { flash.now[:alert] = message }
    end
  rescue => e
    log_attachment_failure(e)
    respond_to do |format|
      format.html { redirect_back_or_to transaction_path(@transaction), alert: "Failed to upload attachment. Please try again or contact support." }
      format.turbo_stream { flash.now[:alert] = "Failed to upload attachment. Please try again or contact support." }
    end
  end

  def destroy
    @transaction.purge_attachment(@attachment)
    message = "Attachment deleted successfully"
    respond_to do |format|
      format.html { redirect_back_or_to transaction_path(@transaction), notice: message }
      format.turbo_stream { flash.now[:notice] = message }
    end
  rescue => e
    log_attachment_failure(e)
    respond_to do |format|
      format.html { redirect_back_or_to transaction_path(@transaction), alert: "Failed to delete attachment. Please try again or contact support." }
      format.turbo_stream { flash.now[:alert] = "Failed to delete attachment. Please try again or contact support." }
    end
  end

  private

    def log_attachment_failure(error)
      logger.error "Transaction attachment #{action_name} failed: #{error.class}\n#{Rails.backtrace_cleaner.clean(error.backtrace).join("\n")}"
    end

    def set_transaction
      @transaction = Current.family.transactions
                       .joins(entry: :account)
                       .merge(Account.accessible_by(Current.user))
                       .find(params[:transaction_id])
    end

    def set_attachment
      @attachment = @transaction.attachments.find(params[:id])
    end
end
