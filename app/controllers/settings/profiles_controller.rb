class Settings::ProfilesController < ApplicationController
  layout "settings"

  def show
    @user = Current.user
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.profile"), nil ]
    ]
  end
end
