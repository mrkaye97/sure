defmodule SureWeb.LineChart do
  use Phoenix.Component

  @doc """
  Draws one or more lines as SVG. Each line's points are `%{label, value, text}`
  and are placed left to right by index, so a shorter line stops early.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :lines, :list, required: true, doc: "maps with :points and :class, main line first"

  attr :x_labels, :list,
    default: nil,
    doc: "`{index, text}` pairs, instead of the first, middle and last label of the main line"

  attr :limit, :any, default: nil, doc: "an amount to mark with a dashed line"
  attr :includes_zero, :boolean, default: false
  attr :class, :string, default: "h-40"

  def line_chart(assigns) do
    values = for line <- assigns.lines, point <- line.points, do: Decimal.to_float(point.value)
    values = if assigns.includes_zero, do: [0.0 | values], else: values
    limit = assigns.limit && Decimal.to_float(assigns.limit)
    values = if limit, do: [limit | values], else: values
    {lowest, highest} = Enum.min_max(values, fn -> {0.0, 0.0} end)
    axis_amounts = axis_amounts(lowest, highest)
    {low, high} = Enum.min_max(axis_amounts)

    last_index =
      assigns.lines
      |> Enum.map(&length(&1.points))
      |> Enum.max(fn -> 0 end)
      |> Kernel.-(1)
      |> max(1)

    x = &Float.round(&1 / last_index * 100, 3)
    y = &Float.round(100 - (&1 - low) / (high - low) * 100, 3)

    lines =
      for line <- assigns.lines do
        points =
          for {point, index} <- Enum.with_index(line.points) do
            %{
              x: x.(index),
              y: y.(Decimal.to_float(point.value)),
              label: point.label,
              text: point.text
            }
          end

        Map.put(line, :points, points)
      end

    assigns =
      assign(assigns,
        lines: lines,
        main_line: hd(lines),
        hover_points: JSON.encode!(Enum.map(lines, & &1.points)),
        limit_y: limit && y.(limit),
        y_labels: Enum.map(axis_amounts, &{y.(&1), axis_label(&1)}),
        x_labels:
          for {index, text} <- assigns.x_labels || date_labels(hd(assigns.lines).points) do
            {x.(index), text}
          end
      )

    ~H"""
    <figure id={@id} phx-hook=".ShowPointUnderPointer" data-lines={@hover_points}>
      <figcaption class="sr-only">{@label}</figcaption>
      <div class="mt-2 mr-14 text-xs text-muted" aria-hidden="true">
        <div data-plot class={["relative", @class]}>
          <svg
            viewBox="0 0 100 100"
            preserveAspectRatio="none"
            class="block size-full overflow-visible"
          >
            <line
              :for={{y, _text} <- @y_labels}
              x2="100"
              y1={y}
              y2={y}
              class="stroke-line"
              vector-effect="non-scaling-stroke"
            />
            <polygon
              :if={@main_line.points != []}
              points={"0,100 #{svg_points(@main_line)} #{List.last(@main_line.points).x},100"}
              class={["fill-current opacity-10", @main_line.class]}
            />
            <line
              :if={@limit_y}
              x2="100"
              y1={@limit_y}
              y2={@limit_y}
              class="stroke-muted"
              stroke-dasharray="4 3"
              vector-effect="non-scaling-stroke"
            />
            <polyline
              :for={line <- Enum.reverse(@lines)}
              points={svg_points(line)}
              class={["fill-none stroke-current", line.class]}
              stroke-width="2.5"
              stroke-linejoin="round"
              vector-effect="non-scaling-stroke"
            />
            <line
              data-pointer-line
              y1="0"
              y2="100"
              class="stroke-faint"
              vector-effect="non-scaling-stroke"
              visibility="hidden"
            />
          </svg>
          <span
            :if={@main_line.points != []}
            class={["absolute -m-1 size-2 rounded-full bg-current", @main_line.class]}
            style={"left: #{List.last(@main_line.points).x}%; top: #{List.last(@main_line.points).y}%"}
          ></span>
          <span
            :for={{y, text} <- @y_labels}
            class="absolute left-full ml-2.5 -translate-y-1/2"
            style={"top: #{y}%"}
          >{text}</span>
        </div>
        <div class="relative mt-1.5 h-5">
          <span
            :for={{x, text} <- @x_labels}
            class={[
              "absolute whitespace-nowrap",
              x > 0 && x < 100 && "-translate-x-1/2",
              x == 100 && "-translate-x-full"
            ]}
            style={"left: #{x}%"}
          >{text}</span>
        </div>
      </div>
      <p data-pointer-text class="h-5 text-muted" aria-live="off"></p>
    </figure>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ShowPointUnderPointer">
      export default {
        mounted() {
          this.el.addEventListener("pointermove", event => {
            const {left, width} = this.el.querySelector("[data-plot]").getBoundingClientRect()
            const x = (event.clientX - left) / width * 100
            const nearestPoints = JSON.parse(this.el.dataset.lines)
              .map(points => points.find((point, index) =>
                index === points.length - 1 ? x <= point.x + 2 : x < (point.x + points[index + 1].x) / 2))
              .filter(Boolean)
            this.show(nearestPoints)
          })
          this.el.addEventListener("pointerleave", () => this.show([]))
        },
        show(points) {
          const line = this.el.querySelector("[data-pointer-line]")
          line.setAttribute("visibility", points.length ? "visible" : "hidden")
          if (points.length) {
            line.setAttribute("x1", points[0].x)
            line.setAttribute("x2", points[0].x)
          }
          this.el.querySelector("[data-pointer-text]").textContent =
            points.map(point => `${point.label}: ${point.text}`).join("  ·  ")
        }
      }
    </script>
    """
  end

  defp svg_points(line), do: Enum.map_join(line.points, " ", &"#{&1.x},#{&1.y}")

  defp date_labels(points) do
    last = length(points) - 1

    for index <- Enum.uniq([0, div(last, 2), last]), point = Enum.at(points, index) do
      {index, point.label}
    end
  end

  # Evenly spaced round amounts that reach from `lowest` or below to `highest` or above.
  defp axis_amounts(lowest, highest) do
    smallest_step = max(highest - lowest, 1.0) / 4
    power_of_ten = 10 ** floor(:math.log10(smallest_step))
    step = Enum.find([1, 2, 2.5, 5, 10], &(&1 * power_of_ten >= smallest_step)) * power_of_ten

    first = floor(lowest / step)
    last = max(ceil(highest / step), first + 1)
    Enum.map(first..last, &(&1 * step / 1))
  end

  defp axis_label(amount) do
    {divisor, suffix} =
      cond do
        abs(amount) >= 1_000_000 -> {1_000_000, "M"}
        abs(amount) >= 1_000 -> {1_000, "K"}
        true -> {1, ""}
      end

    sign = if amount < 0, do: "−", else: ""
    number = :erlang.float_to_binary(abs(amount) / divisor, [:compact, decimals: 2])
    "#{sign}$#{String.replace_suffix(number, ".0", "")}#{suffix}"
  end
end
