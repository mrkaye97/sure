defmodule Sure.RailsEncryption do
  @moduledoc """
  Reads and writes columns encrypted by Rails (Active Record encryption): emails
  and Plaid access tokens.
  """

  @key_derivation_rounds 65_536

  def encrypt(text) do
    initialization_vector = :crypto.strong_rand_bytes(12)

    {encrypted, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(), initialization_vector, text, "", true)

    Jason.encode!(%{
      p: Base.encode64(encrypted),
      h: %{iv: Base.encode64(initialization_vector), at: Base.encode64(tag)}
    })
  end

  def decrypt(stored) do
    %{"p" => encrypted, "h" => %{"iv" => initialization_vector, "at" => tag}} =
      Jason.decode!(stored)

    case :crypto.crypto_one_time_aead(
           :aes_256_gcm,
           key(),
           Base.decode64!(initialization_vector),
           Base.decode64!(encrypted),
           "",
           Base.decode64!(tag),
           false
         ) do
      :error -> raise "The stored value was encrypted with different keys"
      text -> text
    end
  end

  defp key do
    [password: password, salt: salt] = Application.fetch_env!(:sure, :rails_encryption)
    :crypto.pbkdf2_hmac(:sha256, password, salt, @key_derivation_rounds, 32)
  end
end
