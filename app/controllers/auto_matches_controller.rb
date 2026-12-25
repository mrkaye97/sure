class AutoMatchesController < ApplicationController
  layout "settings"

  # The toggle is family-wide and turning it off destroys every pending suggestion.
  before_action :require_admin!, only: :update_settings

  def index
    @family = Current.family
    scope = Transfer.pending
      .where(inflow_transaction_id: Current.family.transactions.select(:id))
      .where(outflow_transaction_id: Current.family.transactions.select(:id))
      .includes(inflow_transaction: [ { entry: :account }, :merchant ], outflow_transaction: [ { entry: :account }, :merchant ])
      .order(created_at: :desc)
    @pagy, @pending_transfers = pagy(scope, limit: safe_per_page)
  end

  def update_settings
    was_disabled = Current.family.auto_match_transfers_disabled?
    now_disabled = nil

    # One transaction, so a failed cleanup doesn't leave auto match off with
    # some suggestions still pending.
    Family.transaction do
      Current.family.update!(auto_match_settings_params)
      now_disabled = Current.family.auto_match_transfers_disabled?
      cleanup_pending_auto_matches! if !was_disabled && now_disabled
    end
    # Re-enabling should have an immediate effect rather than waiting for the
    # next scheduled sync -- run the (potentially slow, family-wide) match
    # scan in the background instead of blocking this request.
    AutoMatchTransfersJob.perform_later(Current.family) if was_disabled && !now_disabled

    respond_to do |format|
      format.html do
        flash[:notice] = "Auto match settings updated"
        redirect_to auto_matches_path
      end
    end
  end

  def bulk_update
    status = bulk_update_params[:status]
    transfer_ids = Array(bulk_update_params[:transfer_ids]).reject(&:blank?)

    unless %w[confirmed rejected].include?(status) && transfer_ids.present?
      redirect_to auto_matches_path, alert: "Select at least one suggestion to confirm or reject"
      return
    end

    transfers = Transfer.pending
      .where(id: transfer_ids)
      .where(inflow_transaction_id: Current.family.transactions.select(:id))
      .where(outflow_transaction_id: Current.family.transactions.select(:id))
      .includes(inflow_transaction: { entry: :account }, outflow_transaction: { entry: :account })

    updated_count = 0
    transfers.each do |transfer|
      begin
        # Reloads under a row lock, so a match a concurrent request already
        # confirmed or rejected is skipped instead of being resolved twice.
        transfer.with_lock do
          next unless transfer.pending?

          status == "confirmed" ? transfer.confirm! : transfer.reject!
          updated_count += 1
        end
      rescue ActiveRecord::RecordNotFound
        # Already rejected (destroyed) by a concurrent action; skip it and
        # keep going through the rest of the selection.
        next
      end
    end

    notice = status == "confirmed" ? (updated_count == 1 ? "Confirmed 1 transfer" : "Confirmed #{updated_count} transfers") : (updated_count == 1 ? "Rejected 1 transfer" : "Rejected #{updated_count} transfers")
    redirect_to auto_matches_path, notice: notice
  end

  private
    def auto_match_settings_params
      { auto_match_transfers_disabled: params[:auto_match_transfers_disabled] == "true" }
    end

    # Turning the toggle off stops future matching but previously suggested
    # pending matches would otherwise sit in the list (and on the
    # transaction rows) indefinitely. Destroy rather than reject!: reject!
    # writes a RejectedTransfer row that permanently excludes the pair from
    # future auto-matching (auto_match_transfers! runs with
    # include_rejected: false), which would surprise a user who re-enables
    # the toggle later expecting the same pairs to resurface.
    def cleanup_pending_auto_matches!
      family_transaction_ids = Current.family.transactions.select(:id)
      # Only clean up genuine auto-match suggestions -- both legs still
      # kind == "standard". A pending transfer imported with a kind already
      # set (Family::DataImporter) isn't an auto-match
      # suggestion, so the toggle leaves it in place.
      Transfer.pending
        .where(inflow_transaction_id: family_transaction_ids)
        .where(outflow_transaction_id: family_transaction_ids)
        .joins(:inflow_transaction, :outflow_transaction)
        .where(inflow_transaction: { kind: "standard" }, outflow_transaction: { kind: "standard" })
        .find_each(&:destroy!)
    end

    def bulk_update_params
      params.permit(:status, transfer_ids: [])
    end
end
