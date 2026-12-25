defmodule Sure.Release do
  @moduledoc "Called before a release starts, where mix isn't available."

  def migrate do
    Application.load(:sure)
    {:ok, _, _} = Ecto.Migrator.with_repo(Sure.Repo, &Ecto.Migrator.run(&1, :up, all: true))
  end
end
