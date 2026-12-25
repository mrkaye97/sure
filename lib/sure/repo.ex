defmodule Sure.Repo do
  use Ecto.Repo, otp_app: :sure, adapter: Ecto.Adapters.Postgres

  @doc "Runs a SQL query and returns each row as a map keyed by column name."
  def rows!(sql, params \\ []) do
    %{columns: columns, rows: rows} = query!(sql, params)
    keys = Enum.map(columns, &String.to_atom/1)
    Enum.map(rows, fn row -> keys |> Enum.zip(row) |> Map.new() end)
  end
end
