defmodule SureWeb.SessionController do
  use SureWeb, :controller

  def new(conn, _params), do: render(conn, :new, email: "", error: nil)

  def create(conn, %{"email" => email, "password" => password}) do
    case Sure.SignIn.user_with_email_and_password(email, password) do
      nil ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new, email: email, error: "Invalid email or password.")

      user ->
        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> put_session(:user_id, user.id)
        |> put_session(:live_socket_id, live_socket_id(user.id))
        |> redirect(to: ~p"/")
    end
  end

  def delete(conn, _params) do
    if user_id = get_session(conn, :user_id) do
      SureWeb.Endpoint.broadcast(live_socket_id(user_id), "disconnect", %{})
    end

    conn
    |> configure_session(drop: true)
    |> redirect(to: ~p"/sign-in")
  end

  defp live_socket_id(user_id), do: "user:#{user_id}"
end
