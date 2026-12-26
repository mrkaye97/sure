defmodule Sure.TokenEncryption do
  @moduledoc "Encrypts Plaid access tokens with a key made from `SECRET_KEY_BASE`."

  @salt "plaid access token"

  def encrypt(token), do: Plug.Crypto.encrypt(secret_key_base(), @salt, token)

  def decrypt(encrypted) do
    # Without a max age, Plug.Crypto refuses anything encrypted more than a day ago.
    case Plug.Crypto.decrypt(secret_key_base(), @salt, encrypted, max_age: :infinity) do
      {:ok, token} -> token
      {:error, _} -> raise "The access token was encrypted with a different SECRET_KEY_BASE"
    end
  end

  defp secret_key_base,
    do: Application.fetch_env!(:sure, SureWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)
end
