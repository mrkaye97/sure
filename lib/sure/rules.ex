defmodule Sure.Rules do
  @moduledoc """
  Rules change transactions that match their conditions. They run in order. The
  first rule that matches a transaction decides a field, and later rules leave
  that field alone. Fields a person has edited are never changed.
  """

  alias Sure.{AutomaticFieldChanges, CategoryClassifier, MerchantMatcher, Repo, RuleConditions}

  @activity_labels [
    "Buy",
    "Sell",
    "Sweep In",
    "Sweep Out",
    "Dividend",
    "Reinvestment",
    "Interest",
    "Fee",
    "Transfer",
    "Contribution",
    "Withdrawal",
    "Exchange",
    "Other"
  ]
  @maximum_examples 5000
  @days_before_own_labels_count 90

  def activity_labels, do: @activity_labels

  @doc """
  All rules in order. `groups` is explained in `Sure.RuleConditions`. `actions`
  maps an action type to its value.
  """
  def list do
    for rule <-
          Repo.rows!("""
          select id::text, name, active, position, conditions as groups, actions
          from rules
          order by position, created_at, id
          """) do
      %{rule | groups: Enum.map(rule.groups, fn group -> Enum.map(group, &condition/1) end)}
    end
  end

  defp condition(%{"type" => type, "operator" => operator, "value" => value}),
    do: %{type: type, operator: operator, value: value}

  def get(id), do: Enum.find(list(), &(&1.id == id))

  @doc """
  Creates a rule, or replaces the one with `rule.id`. The position is the rule's
  place in the list, starting at 1.
  """
  def save(rule) do
    with :ok <- validate(rule) do
      Repo.transact(fn ->
        [%{id: id}] =
          Repo.rows!(
            """
            insert into rules (id, name, active, position, conditions, actions, created_at, updated_at)
            values (coalesce($1::text::uuid, gen_random_uuid()), $2, true, 0, $3, $4, now(), now())
            on conflict (id) do update
            set name = excluded.name, conditions = excluded.conditions, actions = excluded.actions,
                updated_at = now()
            returning id::text
            """,
            [rule.id, rule.name, rule.groups, rule.actions]
          )

        move(id, rule.position)
        {:ok, id}
      end)
    end
  end

  def set_active(id, active) do
    Repo.query!("update rules set active = $2, updated_at = now() where id = $1::text::uuid", [
      id,
      active
    ])
  end

  def delete(id) do
    Repo.query!("delete from rules where id = $1::text::uuid", [id])
  end

  defp validate(rule) do
    conditions = List.flatten(rule.groups)

    cond do
      conditions == [] -> {:error, "Add a condition."}
      rule.actions == %{} -> {:error, "Choose at least one change."}
      true -> Enum.find_value(conditions, :ok, &condition_error/1)
    end
  end

  defp condition_error(%{operator: operator}) when operator in ["is_null", "is_not_null"], do: nil

  defp condition_error(%{value: value} = condition) do
    cond do
      value in [nil, ""] ->
        {:error, "Give every condition a value."}

      condition.type == "transaction_amount" and Decimal.parse(value) |> valid_number?() == false ->
        {:error, "“#{value}” isn't a number."}

      condition.operator == "matches_regex" and
          match?({:error, _}, Repo.query("select '' ~* $1::text", [value])) ->
        {:error, "“#{value}” isn't a valid regular expression."}

      true ->
        nil
    end
  end

  defp valid_number?({%Decimal{coef: coefficient}, ""}) when is_integer(coefficient), do: true
  defp valid_number?(_), do: false

  defp move(id, position) do
    Repo.query!(
      """
      with others as (
        select id, row_number() over (order by position, created_at, id) as place
        from rules where id <> $1::text::uuid
      ),
      places as (
        select id, case when place >= $2 then place + 1 else place end as place from others
        union all
        select $1::text::uuid, least($2::bigint, (select count(*) + 1 from others))
      )
      update rules set position = places.place, updated_at = now()
      from places
      where places.id = rules.id and rules.position <> places.place
      """,
      [id, position]
    )
  end

  @doc "A changed rule makes every transaction count as changed."
  def run_on_changed_transactions do
    changed =
      Repo.rows!("""
      select id::text from transactions
      where rules_checked_at is null or rules_checked_at < (select max(updated_at) from rules)
      """)

    if changed == [], do: %{}, else: changed |> Enum.map(& &1.id) |> run()
  end

  @doc """
  Runs all active rules, on the given transactions or on all of them. Returns how
  many changes each rule made, keyed by rule id.
  """
  def run(transaction_ids \\ nil) do
    {:ok, changes} =
      Repo.transact(
        fn ->
          Repo.query!("select pg_advisory_xact_lock(hashtext('run rules'))")

          {changes, _} =
            list()
            |> Enum.filter(& &1.active)
            |> Enum.map_reduce(%{}, fn rule, decided ->
              matching_ids = matching_transaction_ids(rule, transaction_ids)

              Enum.reduce(rule.actions, {{rule.id, 0}, decided}, fn {type, value},
                                                                    {{id, count}, decided} ->
                field = field(type)

                undecided_ids =
                  MapSet.difference(matching_ids, Map.get(decided, field, MapSet.new()))

                changed = apply_action(type, value, MapSet.to_list(undecided_ids))

                decided =
                  if type in ["fill_similar_merchants", "bayes_categorize"],
                    do: decided,
                    else:
                      Map.update(decided, field, matching_ids, &MapSet.union(&1, matching_ids))

                {{id, count + changed}, decided}
              end)
            end)

          Repo.query!(
            "update transactions set rules_checked_at = now() where $1::text[] is null or id = any($1::text[]::uuid[])",
            [transaction_ids]
          )

          {:ok, Map.new(changes)}
        end,
        timeout: :timer.minutes(2)
      )

    changes
  end

  def matching_transaction_ids(rule, transaction_ids \\ nil) do
    {conditions, params} = RuleConditions.to_sql(rule.groups, 2)

    """
    select t.id::text
    from transactions t
    join accounts a on a.id = t.account_id
    where a.status = 'active'
      and not exists (select 1 from transactions part where part.split_from_id = t.id)
      and ($1::text[] is null or t.id = any($1::text[]::uuid[]))
      and #{conditions}
    """
    |> Repo.rows!([transaction_ids | params])
    |> MapSet.new(& &1.id)
  end

  defp field("set_transaction_category"), do: "category_id"
  defp field("bayes_categorize"), do: "category_id"
  defp field("set_transaction_name"), do: "name"
  defp field("exclude_transaction"), do: "excluded"
  defp field("set_investment_activity_label"), do: "investment_activity_label"
  defp field("fill_similar_merchants"), do: "merchant_name"

  defp apply_action(_type, _value, []), do: 0

  defp apply_action("set_transaction_category", category_id, ids),
    do:
      AutomaticFieldChanges.set_field(
        "category_id",
        "uuid",
        "rule",
        Enum.map(ids, &{&1, category_id})
      )

  defp apply_action("set_investment_activity_label", label, ids),
    do:
      AutomaticFieldChanges.set_field(
        "investment_activity_label",
        "investment_activity",
        "rule",
        Enum.map(ids, &{&1, label})
      )

  defp apply_action("set_transaction_name", name, ids),
    do:
      AutomaticFieldChanges.set_field(
        "name",
        "text",
        "rule",
        Enum.map(ids, &{&1, name})
      )

  defp apply_action("exclude_transaction", _, ids),
    do:
      AutomaticFieldChanges.set_field(
        "excluded",
        "boolean",
        "rule",
        Enum.map(ids, &{&1, "true"})
      )

  defp apply_action("fill_similar_merchants", _, ids) do
    unknown =
      Repo.rows!(
        """
        select t.id::text, t.name
        from transactions t
        where t.id = any($1::text[]::uuid[])
          and t.merchant_name is null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and 'merchant_name' <> all(t.edited_fields)
        """,
        [ids]
      )

    if unknown == [] do
      0
    else
      index =
        """
        select t.name, t.merchant_name
        from transactions t
        where t.merchant_name is not null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and not #{recently_set_by_sql("similar", "merchant_name_set_by", "merchant_name")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples])
        |> Enum.map(&{&1.name, &1.merchant_name})
        |> MerchantMatcher.index()

      found =
        for transaction <- unknown,
            merchant_name = MerchantMatcher.find(index, transaction.name),
            do: {transaction.id, merchant_name}

      AutomaticFieldChanges.set_field("merchant_name", "text", "similar", found)
    end
  end

  defp apply_action("bayes_categorize", _, ids) do
    uncategorized =
      Repo.rows!(
        """
        select t.id::text, t.amount, #{classifier_text_sql()} as text
        from transactions t
        where t.id = any($1::text[]::uuid[])
          and t.category_id is null
          and not t.excluded
          and t.kind not in ('funds_movement', 'cc_payment')
          and 'category_id' <> all(t.edited_fields)
        """,
        [ids]
      )

    if uncategorized == [] do
      0
    else
      model =
        """
        select t.category_id::text, t.amount, #{classifier_text_sql()} as text
        from transactions t
        where t.category_id is not null and not #{recently_set_by_sql("bayes", "category_set_by", "category_id")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples])
        |> CategoryClassifier.train()

      found =
        for transaction <- uncategorized,
            category_id = CategoryClassifier.classify(model, transaction.text, transaction.amount),
            do: {transaction.id, category_id}

      AutomaticFieldChanges.set_field("category_id", "uuid", "bayes", found)
    end
  end

  defp classifier_text_sql, do: "concat_ws(' ', t.name, t.notes, t.merchant_name)"

  # The classifier and the matcher don't learn from their own recent results. An
  # older result that nobody corrected counts as right.
  defp recently_set_by_sql(source, set_by_column, field) do
    """
    (t.#{set_by_column} is not distinct from '#{source}'
     and '#{field}' <> all(t.edited_fields)
     and t.created_at > now() - interval '#{@days_before_own_labels_count} days')
    """
  end
end
