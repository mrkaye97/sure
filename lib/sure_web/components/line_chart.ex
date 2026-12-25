defmodule SureWeb.LineChart do
  use Phoenix.Component

  @doc """
  Draws one or more lines as SVG. Each line's points are `%{label, value, text}`
  and are placed left to right by index, so a shorter line stops early.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :lines, :list, required: true, doc: "maps with :points and :class, main line first"
  attr :includes_zero, :boolean, default: false
  attr :class, :string, default: "h-40"

  def line_chart(assigns) do
    values = for line <- assigns.lines, point <- line.points, do: Decimal.to_float(point.value)
    values = if assigns.includes_zero, do: [0.0 | values], else: values
    {low, high} = Enum.min_max(values, fn -> {0.0, 0.0} end)

    last_index =
      assigns.lines
      |> Enum.map(&length(&1.points))
      |> Enum.max(fn -> 0 end)
      |> Kernel.-(1)
      |> max(1)

    range = if high == low, do: 1.0, else: high - low

    lines =
      for line <- assigns.lines do
        points =
          for {point, index} <- Enum.with_index(line.points) do
            %{
              x: Float.round(index / last_index * 100, 3),
              y: Float.round(97 - (Decimal.to_float(point.value) - low) / range * 94, 3),
              label: point.label,
              text: point.text
            }
          end

        Map.put(line, :points, points)
      end

    assigns =
      assign(assigns, lines: lines, hover_points: JSON.encode!(Enum.map(lines, & &1.points)))

    ~H"""
    <figure id={@id} phx-hook=".ShowPointUnderPointer" data-lines={@hover_points} class="relative">
      <figcaption class="sr-only">{@label}</figcaption>
      <svg
        viewBox="0 0 100 100"
        preserveAspectRatio="none"
        class={["block w-full", @class]}
        aria-hidden="true"
      >
        <polyline
          :for={line <- Enum.reverse(@lines)}
          points={Enum.map_join(line.points, " ", &"#{&1.x},#{&1.y}")}
          class={["fill-none", line.class]}
          stroke-width="1.5"
          vector-effect="non-scaling-stroke"
        />
        <line
          data-pointer-line
          y1="0"
          y2="100"
          class="stroke-line"
          vector-effect="non-scaling-stroke"
          visibility="hidden"
        />
      </svg>
      <p data-pointer-text class="h-5 text-muted" aria-live="off"></p>
    </figure>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ShowPointUnderPointer">
      export default {
        mounted() {
          this.el.addEventListener("pointermove", event => {
            const {left, width} = this.el.getBoundingClientRect()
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
end
