defmodule Sure.MerchantMatcher do
  @moduledoc """
  Finds the merchant that nearly identical transaction names agree on. Names are
  compared by their words and by their three-letter sequences, and rare ones
  count for more.
  """

  @minimum_similarity 0.9
  @minimum_matches 2
  @maximum_share_of_names 0.2

  @doc "Prepares a list of `{name, merchant_name}` for `find/2`."
  def index(named_merchants) do
    features = Enum.map(named_merchants, fn {name, _} -> features(name) end)
    name_count = length(features)
    maximum_names = max(floor(name_count * @maximum_share_of_names), 50)

    rarity =
      features
      |> Enum.flat_map(&Map.keys/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_, count} -> count <= maximum_names end)
      |> Map.new(fn {feature, count} ->
        {feature, :math.log((name_count + 1) / (count + 1)) + 1}
      end)

    names_by_feature =
      for {{{_, merchant_name}, features}, position} <-
            named_merchants |> Enum.zip(features) |> Enum.with_index(),
          reduce: %{} do
        names ->
          features
          |> weigh(rarity)
          |> Enum.reduce(names, fn {feature, weight}, names ->
            Map.update(
              names,
              feature,
              [{position, merchant_name, weight}],
              &[{position, merchant_name, weight} | &1]
            )
          end)
      end

    %{rarity: rarity, names_by_feature: names_by_feature}
  end

  def find(index, name) do
    similarities =
      for {feature, weight} <- weigh(features(name), index.rarity),
          {position, merchant_name, other_weight} <- Map.get(index.names_by_feature, feature, []),
          reduce: %{} do
        similarities ->
          Map.update(
            similarities,
            {position, merchant_name},
            weight * other_weight / 2,
            &(&1 + weight * other_weight / 2)
          )
      end

    matches =
      for {{_, merchant_name}, similarity} <- similarities,
          similarity >= @minimum_similarity,
          do: merchant_name

    if length(matches) >= @minimum_matches and length(Enum.uniq(matches)) == 1, do: hd(matches)
  end

  # Words that contain a letter and at least two digits are usually reference
  # codes, so they're left out.
  defp features(name) do
    words =
      ~r/[\p{L}\p{N}]+/u
      |> Regex.scan(String.downcase(name))
      |> List.flatten()
      |> Enum.filter(&(&1 =~ ~r/\p{L}/u and not (&1 =~ ~r/\p{N}.*\p{N}/u)))

    sequences =
      " #{Enum.join(words, " ")} " |> String.graphemes() |> Enum.chunk_every(3, 1, :discard)

    Enum.frequencies(Enum.map(words, &{:word, &1}) ++ Enum.map(sequences, &{:sequence, &1}))
  end

  defp weigh(features, rarity) do
    weights =
      for {feature, count} <- features,
          rarity[feature],
          do: {feature, (1 + :math.log(count)) * rarity[feature]}

    lengths =
      weights
      |> Enum.group_by(fn {{kind, _}, _} -> kind end, &elem(&1, 1))
      |> Map.new(fn {kind, own} -> {kind, :math.sqrt(Enum.sum_by(own, &(&1 * &1)))} end)

    for {{kind, _} = feature, weight} <- weights, do: {feature, weight / lengths[kind]}
  end
end
