defmodule SureWeb.Format do
  @doc "Formats as $1,234.56, or $1,235 with `decimals: 0`."
  def money(amount, opts \\ []) do
    sign = if Decimal.negative?(amount), do: "−", else: ""
    sign <> "$" <> number(Decimal.abs(amount), Keyword.get(opts, :decimals, 2))
  end

  @doc "Always shows a sign, for changes and for money in or out."
  def signed_money(amount) do
    if Decimal.positive?(amount), do: "+" <> money(amount), else: money(amount)
  end

  def quantity(quantity),
    do: quantity |> Decimal.round(4) |> Decimal.normalize() |> Decimal.to_string(:normal)

  def percent(_part, %Decimal{coef: 0}), do: "–"

  def percent(part, whole) do
    "#{part |> Decimal.div(Decimal.abs(whole)) |> Decimal.mult(100) |> Decimal.round(1)}%"
  end

  def short_date(date), do: Calendar.strftime(date, "%b %-d, %Y")
  def month(date), do: Calendar.strftime(date, "%B %Y")

  def account_type("Depository"), do: "Cash"
  def account_type("Investment"), do: "Investments"
  def account_type("CreditCard"), do: "Credit cards"

  def days_to_go(1), do: "1 day to go"
  def days_to_go(days), do: "#{days} days to go"

  def percent_of(_amount, %Decimal{coef: 0}), do: 0

  def percent_of(amount, whole),
    do: amount |> Decimal.div(whole) |> Decimal.mult(100) |> Decimal.round(1)

  defp number(amount, decimals) do
    {whole, fraction} =
      case amount |> Decimal.round(decimals) |> Decimal.to_string(:normal) |> String.split(".") do
        [whole, fraction] -> {whole, "." <> fraction}
        [whole] -> {whole, ""}
      end

    String.replace(whole, ~r/\B(?=(\d{3})+$)/, ",") <> fraction
  end
end
