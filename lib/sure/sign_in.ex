defmodule Sure.SignIn do
  alias Sure.Repo

  @doc "Returns the user with this email and password, or nil."
  def user_with_email_and_password(email, password) do
    email = email |> String.trim() |> String.downcase()

    case Repo.rows!("select id::text, password_digest from users where lower(email) = $1", [email]) do
      [user] ->
        if Bcrypt.verify_pass(password, user.password_digest), do: %{id: user.id}

      [] ->
        # Takes as long as checking a real password, so the response time
        # doesn't reveal whether the email exists.
        Bcrypt.no_user_verify()
        nil
    end
  end

  def user(id) do
    "select id::text from users where id::text = $1"
    |> Repo.rows!([id])
    |> List.first()
  end
end
