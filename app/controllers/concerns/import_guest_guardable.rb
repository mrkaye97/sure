# The import wizard's steps change an import before it is published. Guests
# may only change their own kind of import, and only before publishing. No one
# may change an import whose configuration is locked.
module ImportGuestGuardable
  extend ActiveSupport::Concern

  private
    def require_import_editable!
      return require_non_guest! unless @import.editable_by?(Current.user)

      redirect_to import_path(@import), alert: "This import's data is already in Sure, so its files and choices can't change. Try again to finish it, or delete it to start over." if @import.configuration_locked?
    end
end
