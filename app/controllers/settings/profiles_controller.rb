class Settings::ProfilesController < ApplicationController
  layout "settings"

  def show
    @user = Current.user
    @breadcrumbs = [
      [ "Home", root_path ],
      [ "Profile Info", nil ]
    ]
  end
end
