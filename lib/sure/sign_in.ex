defmodule Sure.SignIn do
  alias Sure.{RailsEncryption, Repo}

  @doc "Returns the active user with this email and password, or nil."
  def user_with_email_and_password(email, password) do
    email = email |> String.trim() |> String.downcase()

    users =
      Repo.rows!("""
      select id::text, email, password_digest
      from users
      where active and password_digest is not null
      """)

    case Enum.find(users, &(plain_email(&1.email) == email)) do
      %{} = user ->
        if Bcrypt.verify_pass(password, user.password_digest), do: %{id: user.id}

      nil ->
        # Takes as long as checking a real password, so the response time
        # doesn't reveal whether the email exists.
        Bcrypt.no_user_verify()
        nil
    end
  end

  # Rails stored emails encrypted once encryption keys were set.
  defp plain_email("{" <> _ = encrypted), do: RailsEncryption.decrypt(encrypted)
  defp plain_email(email), do: email

  def active_user(id) do
    "select id::text from users where id::text = $1 and active"
    |> Repo.rows!([id])
    |> List.first()
  end
end
