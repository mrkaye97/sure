class PlaidItem::WebhookProcessor
  def initialize(webhook_body)
    parsed = JSON.parse(webhook_body)
    @webhook_type = parsed["webhook_type"]
    @webhook_code = parsed["webhook_code"]
    @item_id = parsed["item_id"]
    @error = parsed["error"]
  end

  def process
    unless plaid_item
      handle_missing_item
      return
    end

    case [ webhook_type, webhook_code ]
    when [ "TRANSACTIONS", "SYNC_UPDATES_AVAILABLE" ]
      plaid_item.sync_later
    when [ "INVESTMENTS_TRANSACTIONS", "DEFAULT_UPDATE" ]
      plaid_item.sync_later
    when [ "HOLDINGS", "DEFAULT_UPDATE" ]
      plaid_item.sync_later
    when [ "ITEM", "ERROR" ]
      if error["error_code"] == "ITEM_LOGIN_REQUIRED"
        plaid_item.update!(status: :requires_update)
      end
    else
      Rails.logger.warn("Unhandled Plaid webhook type: #{webhook_type}:#{webhook_code}")
    end
  rescue => e
    # To always ensure we return a 200 to Plaid (to keep endpoint healthy), log all errors instead of raising
    Rails.logger.error("Error processing Plaid webhook #{webhook_type}:#{webhook_code} for item #{item_id}: #{e.class}: #{e.message}")
  end

  private
    attr_reader :webhook_type, :webhook_code, :item_id, :error

    def plaid_item
      @plaid_item ||= PlaidItem.find_by(plaid_id: item_id)
    end

    def handle_missing_item
      return if plaid_item.present?

      # If we cannot find an item in our DB, that means we've reached an invalid data state where
      # the Plaid Item (upstream) still exists (and is being billed), but doesn't exist internally.
      #
      # Since we don't have the item which has the access token, there is nothing we can do programmatically
      # here, so we just need to log it and manually handle it.
      Rails.logger.error("Received a Plaid webhook for item #{item_id}, which is not in the database. Remove it at Plaid by hand.")
    end
end
