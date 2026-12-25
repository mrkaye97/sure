class Transactions::FiltersController < ApplicationController
  # Renders the transactions search filter menu, lazy-loaded into the filter
  # popover so the index doesn't pay for the account/category/merchant
  # lists on every request while the popover is closed.
  def show
    @q = search_params
    render layout: false if turbo_frame_request?
  end

  private
    def search_params
      cleaned_params = params.fetch(:q, {})
              .permit(
                :start_date, :end_date, :search, :amount,
                :amount_operator, :active_accounts_only, :budget_id,
                accounts: [], account_ids: [],
                categories: [], merchants: [], types: [], status: [], ai_status: [],
                reconcile_status: []
              )
              .to_h
              .compact_blank

      cleaned_params.delete(:amount_operator) unless cleaned_params[:amount].present?

      if cleaned_params[:ai_status]
        cleaned_params[:ai_status] &= Transaction::Search::AI_STATUSES
        cleaned_params.delete(:ai_status) if cleaned_params[:ai_status].empty?
      end

      cleaned_params
    end
end
