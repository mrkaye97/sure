class UI::AccountPage < ApplicationComponent
  attr_reader :account, :chart_view, :chart_period, :as_of, :reconciliation_indicator

  renders_one :activity_feed, ->(feed_data:, pagy:, search:, compact: false, group_by_date: true, running_balances: {}, q: {}) { UI::Account::ActivityFeed.new(feed_data: feed_data, pagy: pagy, search: search, compact: compact, group_by_date: group_by_date, running_balances: running_balances, q: q) }

  # `as_of` is the page's one reference date, captured by the controller.
  def initialize(account:, chart_view: nil, chart_period: nil, as_of: Date.current, active_tab: nil,
                 reconciliation_indicator: nil, chart_card_requested: true)
    @account = account
    @chart_card_requested = chart_card_requested
    @chart_view = chart_view
    @chart_period = chart_period
    @as_of = as_of
    @active_tab = active_tab
    @reconciliation_indicator = reconciliation_indicator
  end

  def id
    dom_id(account, :container)
  end

  def broadcast_channel
    account
  end

  def broadcast_refresh!
    Turbo::StreamsChannel.broadcast_replace_to(broadcast_channel, target: id, renderable: self, layout: false)
  end

  def title
    account.name
  end

  def active_tab
    tabs.find { |tab| tab == @active_tab&.to_sym } || tabs.first
  end

  def tabs
    case account.accountable_type
    when "Investment"
      [ :activity, :holdings ]
    when "CreditCard"
      [ :activity, :overview ]
    else
      [ :activity ]
    end
  end

  # The activity feed's filters. The feed follows a range dragged on the
  # chart, so the chart needs them to carry through a period pick.
  def activity_filters
    activity_feed? ? activity_feed.q : {}
  end

  def tab_content_for(tab)
    case tab
    when :activity
      activity_feed
    when :overview
      # Accountable is responsible for implementing the partial in the correct
      # folder. The tab shows date-sensitive figures and takes the page's one
      # reference date.
      render "#{accountable_view_folder}/tabs/#{tab}", account: account, as_of: as_of
    when :holdings
      # Accountable is responsible for implementing the partial in the correct folder
      render "#{accountable_view_folder}/tabs/#{tab}", account: account
    end
  end

  private
    # The app/views folder an accountable's own tab partials live in.
    #
    # Not `accountable_type.downcase.pluralize`, which reads a two-word class
    # name as one word: "CreditCard" became `creditcards/tabs/overview` and
    # there is no such folder. The accountable names its own folder, and a
    # multi-word one is underscored.
    def accountable_view_folder
      account.accountable_type.underscore.pluralize
    end
end
