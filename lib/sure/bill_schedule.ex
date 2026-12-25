defmodule Sure.BillSchedule do
  @moduledoc """
  When a bill is due. A schedule is a map with `:frequency` ("weekly", "monthly"
  or "yearly"), `:interval`, `:day` (of the month), `:weekday` (0 is Sunday),
  `:month`, and `:anchor`, a date that repeats every `interval` periods are
  counted from.
  """

  def due_dates(%{frequency: "weekly"} = schedule, from, until) do
    step = 7 * schedule.interval

    first =
      Date.add(
        schedule.anchor,
        Integer.mod(schedule.weekday - Date.day_of_week(schedule.anchor), 7)
      )

    from
    |> Date.add(Integer.mod(Date.diff(first, from), step))
    |> Date.range(until, step)
    |> Enum.to_list()
  end

  def due_dates(schedule, from, until) do
    for month_number <- month_number(from)..month_number(until)//1,
        in_schedule?(schedule, month_number),
        date = date_in_month(month_number, schedule.day),
        Date.compare(date, from) != :lt and Date.compare(date, until) != :gt,
        do: date
  end

  @doc "The latest due date up to today, or the next one for a bill that hasn't started."
  def current_due_date(schedule, today) do
    period = Date.add(today, -2 * days_between(schedule))
    List.last(due_dates(schedule, period, today)) || next_due_date(schedule, today)
  end

  def next_due_date(schedule, today) do
    hd(due_dates(schedule, Date.add(today, 1), Date.add(today, 2 * days_between(schedule) + 31)))
  end

  def days_between(schedule), do: floor(365.25 / times_per_year(schedule))

  def times_per_year(%{frequency: "weekly", interval: interval}), do: 365.25 / (7 * interval)
  def times_per_year(%{frequency: "monthly", interval: interval}), do: 12 / interval
  def times_per_year(%{frequency: "yearly", interval: interval}), do: 1 / interval

  defp in_schedule?(%{interval: 1, frequency: "monthly"}, _month_number), do: true

  defp in_schedule?(%{frequency: "monthly"} = schedule, month_number) do
    Integer.mod(month_number - month_number(schedule.anchor), schedule.interval) == 0
  end

  defp in_schedule?(%{frequency: "yearly"} = schedule, month_number) do
    rem(month_number, 12) + 1 == schedule.month and
      Integer.mod(div(month_number, 12) - schedule.anchor.year, schedule.interval) == 0
  end

  defp month_number(date), do: date.year * 12 + date.month - 1

  defp date_in_month(month_number, day) do
    first = Date.new!(div(month_number, 12), rem(month_number, 12) + 1, 1)
    %{first | day: min(day, Date.days_in_month(first))}
  end
end
