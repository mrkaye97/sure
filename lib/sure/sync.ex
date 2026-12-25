defmodule Sure.Sync do
  @moduledoc """
  Gets new transactions, holdings and prices, then recalculates everything that
  depends on them. Runs on a schedule and when someone asks for it.
  """

  use Oban.Worker,
    queue: :sync,
    max_attempts: 1,
    unique: [period: :infinity, states: [:available, :scheduled, :executing]]

  alias Sure.{AccountHistory, Banks, Bills, MarketPrices, Repo, Rules, Today, Transfers}

  require Logger

  @seconds_banks_need 300

  @doc """
  Only one app may sync with Plaid at a time, because each app keeps its own
  position in the bank's list of changes. That's why syncing is off by default.
  """
  def enabled?, do: Application.get_env(:sure, :sync_enabled, false)

  @doc """
  Syncs now, and again a few minutes later with whatever the banks answered in the
  meantime.
  """
  def start, do: %{ask_banks: true} |> new() |> Oban.insert()

  @doc "Whether a sync is running or waiting, and when the last one started."
  def status do
    [status] =
      Repo.rows!("""
      select coalesce(bool_or(state in ('available', 'executing')), false) as running,
             max(attempted_at) filter (where state in ('completed', 'discarded')) as last_started_at
      from oban_jobs
      where worker = 'Sure.Sync'
      """)

    status
  end

  @impl true
  def perform(%{args: args}) do
    if enabled?() do
      if args["ask_banks"] do
        ask_banks_for_new_transactions()
        {:ok, _} = %{} |> new(schedule_in: @seconds_banks_need) |> Oban.insert()
      end

      case run() do
        [] -> :ok
        failures -> {:error, failures}
      end
    else
      {:cancel, "Syncing is turned off"}
    end
  end

  @impl true
  def timeout(_job), do: :timer.minutes(15)

  @doc "Returns the banks that failed, with the reason. The others are saved."
  def run do
    today = Today.date()

    failures =
      for bank <- Banks.list(), {:error, reason} <- [sync_bank(bank, today)] do
        Logger.error("Could not sync #{bank.name}: #{reason}")
        {bank.name, reason}
      end

    MarketPrices.update(today)

    for %{id: id} <- Repo.rows!("select id::text from accounts") do
      AccountHistory.recalculate_and_store(id, today)
    end

    {:ok, _} = Transfers.link_matching()
    Rules.run()
    {:ok, _} = Bills.update(today)
    failures
  end

  defp ask_banks_for_new_transactions do
    for bank <- Banks.list(), {:error, reason} <- [Banks.request_new_transactions(bank.id)] do
      Logger.warning("Could not ask #{bank.name} for new transactions: #{reason}")
    end
  end

  # An unexpected answer from one bank must not stop the others.
  defp sync_bank(bank, today) do
    Banks.sync(bank.id, today)
  rescue
    error -> {:error, Exception.format(:error, error, __STACKTRACE__)}
  end
end
