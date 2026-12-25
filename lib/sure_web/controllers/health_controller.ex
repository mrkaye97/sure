defmodule SureWeb.HealthController do
  use SureWeb, :controller

  def show(conn, _params) do
    Sure.Repo.query!("select 1")
    text(conn, "OK")
  end
end
