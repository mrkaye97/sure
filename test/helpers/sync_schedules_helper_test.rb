require "test_helper"

class SyncSchedulesHelperTest < ActionView::TestCase
  class RecordingMenu
    attr_reader :items

    def initialize
      @items = []
    end

    def with_item(**options)
      @items << options
    end
  end

  setup do
    @menu = RecordingMenu.new
  end

  teardown { Current.session = nil }
end
