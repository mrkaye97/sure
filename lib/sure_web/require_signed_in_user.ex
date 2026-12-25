defmodule SureWeb.RequireSignedInUser do
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    user_id = session["user_id"]

    if user_id && Sure.SignIn.active_user(user_id) do
      {:cont, socket}
    else
      {:halt, redirect(socket, to: "/sign-in")}
    end
  end
end
