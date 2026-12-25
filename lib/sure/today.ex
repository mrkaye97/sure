defmodule Sure.Today do
  @doc "Today's date in the family's time zone."
  def date do
    [%{today: today}] =
      Sure.Repo.rows!("select (now() at time zone timezone)::date as today from families")

    today
  end
end
