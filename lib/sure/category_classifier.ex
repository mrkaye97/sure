defmodule Sure.CategoryClassifier do
  @moduledoc """
  A naive Bayes classifier that learns categories from transactions that already
  have one. It uses single words, pairs of words, the amount and its direction.

  An example has a `text`, an `amount` and a `category_id`.
  """

  @minimum_examples 20
  @minimum_category_examples 5
  @minimum_confidence 0.7
  @variance_weight 2.0
  @minimum_variance 0.001
  @maximum_deviation 3.0

  def train(examples) do
    categories =
      examples
      |> Enum.group_by(& &1.category_id)
      |> Map.new(fn {category_id, own} ->
        token_counts = own |> Enum.flat_map(&tokens(&1.text)) |> Enum.frequencies()

        {category_id,
         %{
           example_count: length(own),
           token_counts: token_counts,
           token_total: token_counts |> Map.values() |> Enum.sum(),
           amounts: amount_statistics(own)
         }}
      end)

    %{
      example_count: length(examples),
      categories: categories,
      vocabulary:
        for(
          {_, category} <- categories,
          {token, _} <- category.token_counts,
          into: MapSet.new(),
          do: token
        ),
      amounts: amount_statistics(examples)
    }
  end

  @doc "The most likely category, or nil when there's too little evidence for one."
  def classify(model, text, amount) do
    known_tokens = text |> tokens() |> Enum.filter(&(&1 in model.vocabulary))

    if known_tokens != [] and model.example_count >= @minimum_examples and
         map_size(model.categories) > 1 do
      scores =
        for {category_id, category} <- model.categories do
          {category_id,
           words_score(known_tokens, category, model) + amount_score(amount, category, model)}
        end

      {category_id, highest} = Enum.max_by(scores, &elem(&1, 1))
      confidence = 1 / Enum.sum(for {_, score} <- scores, do: :math.exp(score - highest))

      if confidence >= @minimum_confidence and
           model.categories[category_id].example_count >= @minimum_category_examples,
         do: category_id
    end
  end

  defp tokens(text) do
    words = ~r/[a-z0-9]+/ |> Regex.scan(String.downcase(text)) |> List.flatten()

    words ++
      Enum.map(Enum.zip(words, Enum.drop(words, 1)), fn {first, second} ->
        "#{first} #{second}"
      end)
  end

  defp words_score(tokens, category, model) do
    denominator = category.token_total + MapSet.size(model.vocabulary)

    Enum.sum_by(tokens, fn token ->
      :math.log((Map.get(category.token_counts, token, 0) + 1) / denominator)
    end)
  end

  # Compares the size of the amount, on a logarithmic scale, with the category's
  # usual amounts in the same direction. Categories with few examples lean on the
  # variance of all transactions.
  defp amount_score(amount, category, model) do
    direction = direction(amount)

    case model.amounts[direction] do
      nil ->
        0.0

      all ->
        own = category.amounts[direction] || %{count: 0}

        direction_score =
          :math.log((own.count + 1) / (category.example_count + map_size(model.amounts)))

        if own.count == 0 or all.count < 2 do
          direction_score
        else
          variance =
            (own.count * own.variance + @variance_weight * max(all.variance, @minimum_variance)) /
              (own.count + @variance_weight)

          variance = max(variance, @minimum_variance)

          deviation =
            ((size(amount) - own.mean) / :math.sqrt(variance))
            |> max(-@maximum_deviation)
            |> min(@maximum_deviation)

          direction_score - 0.5 * :math.log(2 * :math.pi() * variance) - 0.5 * deviation ** 2
        end
    end
  end

  defp amount_statistics(examples) do
    examples
    |> Enum.group_by(&direction(&1.amount), &size(&1.amount))
    |> Map.new(fn {direction, sizes} ->
      count = length(sizes)
      mean = Enum.sum(sizes) / count
      variance = max(Enum.sum_by(sizes, &(&1 * &1)) / count - mean * mean, 0.0)
      {direction, %{count: count, mean: mean, variance: variance}}
    end)
  end

  defp direction(amount), do: if(Decimal.negative?(amount), do: :in, else: :out)

  defp size(amount),
    do: amount |> Decimal.abs() |> Decimal.to_float() |> max(0.01) |> :math.log10()
end
