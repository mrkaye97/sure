defmodule SureWeb.PageNumber do
  def from_params(%{"page" => page}) when is_binary(page) do
    case Integer.parse(page) do
      {number, ""} when number in 1..100_000 -> number
      _ -> 1
    end
  end

  def from_params(_params), do: 1
end
