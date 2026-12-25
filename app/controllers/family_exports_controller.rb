class FamilyExportsController < ApplicationController
  include StreamExtensions

  before_action :require_admin
  before_action :set_export, only: [ :download, :destroy, :cancel ]

  def new
    # Modal view for initiating export
  end

  def create
    @export = Current.family.family_exports.create!
    FamilyDataExportJob.perform_later(@export)

    respond_to do |format|
      format.html { redirect_to family_exports_path, notice: "Export started. You'll be able to download it shortly." }
      format.turbo_stream {
        stream_redirect_to family_exports_path, notice: "Export started. You'll be able to download it shortly."
      }
    end
  end

  def index
    @pagy, @exports = pagy(Current.family.family_exports.ordered, limit: safe_per_page)
    @breadcrumbs = [
      [ "Home", root_path ],
      [ "Exports", family_exports_path ]
    ]

    respond_to do |format|
      format.html { render layout: "settings" }
      format.turbo_stream { redirect_to family_exports_path }
    end
  end

  def download
    if @export.downloadable?
      redirect_to @export.export_file, allow_other_host: true
    else
      redirect_to family_exports_path, alert: "Export not ready for download"
    end
  end

  def destroy
    @export.destroy
    redirect_to family_exports_path, notice: "Export deleted successfully"
  end

  def cancel
    if @export.force_fail!
      redirect_to family_exports_path, notice: "Export marked as failed. You can create a new export right away."
    else
      redirect_to family_exports_path, alert: "This export can't be marked as failed right now — its job may still be running. Try again once it has been inactive for an hour."
    end
  end

  private

    def set_export
      @export = Current.family.family_exports.find(params[:id])
    end

    def require_admin
      unless Current.user.admin?
        redirect_to root_path, alert: "Access denied"
      end
    end
end
