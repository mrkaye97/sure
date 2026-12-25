defmodule Sure.RuleConditions do
  @moduledoc """
  Turns a rule's conditions into SQL. Conditions are a list of groups. A
  transaction matches when every group has at least one condition that's true.
  """

  @text_fields %{"transaction_name" => "e.name", "transaction_notes" => "e.notes"}
  @text_operators ~w(like not_like starts_with ends_with = != matches_regex is_null is_not_null)
  @number_operators ~w(= != > >= < <=)

  def operators(type) when is_map_key(@text_fields, type), do: @text_operators
  def operators("transaction_amount"), do: @number_operators
  def operators("transaction_type"), do: ["="]
  def operators("transaction_account"), do: ["=", "!="]

  def types do
    ~w(transaction_name transaction_amount transaction_type transaction_account transaction_notes)
  end

  @doc "Returns `{sql, params}`. The first parameter's number is `first_parameter`."
  def to_sql(groups, first_parameter) do
    {group_sql, params} =
      Enum.map_reduce(groups, [], fn group, params ->
        {conditions, params} =
          Enum.map_reduce(group, params, fn condition, params ->
            {condition_sql(condition, "$#{first_parameter + length(params)}"),
             params ++ [param(condition)]}
          end)

        {"(" <> Enum.join(conditions, " or ") <> ")", params}
      end)

    {Enum.join(["true" | group_sql], " and "), params}
  end

  defp param(%{type: "transaction_amount", value: value}), do: Decimal.new(value)
  defp param(%{operator: "matches_regex", value: value}), do: value
  defp param(%{value: value}), do: value |> to_string() |> String.split() |> Enum.join(" ")

  # Every condition uses its parameter, because Postgres rejects unused ones.
  defp condition_sql(%{type: type, operator: operator}, parameter)
       when is_map_key(@text_fields, type) do
    field = @text_fields[type]
    text = "lower(btrim(regexp_replace(#{field}, '[[:space:]]+', ' ', 'g')))"
    value = "lower(#{parameter}::text)"

    case operator do
      "like" -> "position(#{value} in #{text}) > 0"
      "not_like" -> "coalesce(position(#{value} in #{text}), 0) = 0"
      "starts_with" -> "starts_with(#{text}, #{value})"
      "ends_with" -> "right(#{text}, length(#{value})) = #{value}"
      "=" -> "#{text} = #{value}"
      "!=" -> "#{text} is distinct from #{value}"
      "matches_regex" -> "#{field} ~* #{parameter}::text"
      "is_null" -> "(#{parameter}::text is not null and #{field} is null)"
      "is_not_null" -> "(#{parameter}::text is not null and #{field} is not null)"
    end
  end

  defp condition_sql(%{type: "transaction_amount", operator: operator}, parameter)
       when operator in @number_operators do
    "abs(e.amount) #{operator} #{parameter}::numeric"
  end

  defp condition_sql(%{type: "transaction_type"}, parameter) do
    """
    case when t.kind in ('funds_movement', 'cc_payment', 'investment_contribution') then 'transfer'
         when e.amount < 0 then 'income'
         else 'expense' end = #{parameter}::text
    """
  end

  defp condition_sql(%{type: "transaction_account", operator: operator}, parameter)
       when operator in ["=", "!="] do
    "e.account_id::text #{operator} #{parameter}::text"
  end
end
