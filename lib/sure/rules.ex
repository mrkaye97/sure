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
  All rules in order. `actions` maps an action type to its value.
  """
  def list do
    conditions =
      """
      select id::text, rule_id::text, parent_id::text, condition_type as type, operator, value
      from rule_conditions
      order by created_at, id
      """
      |> Repo.rows!()
      |> Enum.group_by(&(&1.rule_id || &1.parent_id))

    actions =
      "select rule_id::text, action_type, value from rule_actions"
      |> Repo.rows!()
      |> Enum.group_by(& &1.rule_id)

    for rule <-
          Repo.rows!(
            "select id::text, name, active, position, effective_date from rules order by position, created_at, id"
          ) do
      Map.merge(rule, %{
        groups: conditions |> Map.get(rule.id, []) |> Enum.flat_map(&groups(&1, conditions)),
        actions: actions |> Map.get(rule.id, []) |> Map.new(&{&1.action_type, &1.value})
      })
    end
  end

  defp groups(%{type: "compound", id: id, operator: "or"}, conditions),
    do: [Map.get(conditions, id, [])]

  defp groups(%{type: "compound", id: id}, conditions),
    do: conditions |> Map.get(id, []) |> Enum.map(&[&1])

  defp groups(condition, _conditions), do: [[condition]]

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
            insert into rules (id, family_id, name, active, resource_type, position, created_at, updated_at)
            select coalesce($1::text::uuid, gen_random_uuid()), id, $2, true, 'transaction', 0, now(), now()
            from families
            on conflict (id) do update set name = excluded.name, updated_at = now()
            returning id::text
            """,
            [rule.id, rule.name]
          )

        delete_conditions_and_actions(id)
        Enum.each(rule.groups, &insert_group(id, &1))

        for {type, value} <- rule.actions do
          Repo.query!(
            """
            insert into rule_actions (rule_id, action_type, value, created_at, updated_at)
            values ($1::text::uuid, $2, $3, now(), now())
            """,
            [id, type, value]
          )
        end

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
    Repo.transact(fn ->
      delete_conditions_and_actions(id)
      Repo.query!("delete from rule_runs where rule_id = $1::text::uuid", [id])
      Repo.query!("delete from rules where id = $1::text::uuid", [id])
      {:ok, nil}
    end)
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

  defp insert_group(rule_id, [condition]), do: insert_condition(rule_id, nil, condition)

  defp insert_group(rule_id, conditions) do
    parent_id = insert_condition(rule_id, nil, %{type: "compound", operator: "or", value: nil})
    Enum.each(conditions, &insert_condition(nil, parent_id, &1))
  end

  defp insert_condition(rule_id, parent_id, condition) do
    [%{id: id}] =
      Repo.rows!(
        """
        insert into rule_conditions (rule_id, parent_id, condition_type, operator, value, created_at, updated_at)
        values ($1::text::uuid, $2::text::uuid, $3, $4, $5, clock_timestamp(), clock_timestamp())
        returning id::text
        """,
        [rule_id, parent_id, condition.type, condition.operator, condition.value]
      )

    id
  end

  defp delete_conditions_and_actions(rule_id) do
    Repo.query!(
      """
      delete from rule_conditions
      where parent_id in (select id from rule_conditions where rule_id = $1::text::uuid)
      """,
      [rule_id]
    )

    Repo.query!("delete from rule_conditions where rule_id = $1::text::uuid", [rule_id])
    Repo.query!("delete from rule_actions where rule_id = $1::text::uuid", [rule_id])
  end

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
    {conditions, params} = RuleConditions.to_sql(rule.groups, 3)

    """
    select t.id::text
    from entries e
    join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
    join accounts a on a.id = e.account_id
    where a.status in ('draft', 'active')
      and not exists (select 1 from entries part where part.parent_entry_id = e.id)
      and ($1::text[] is null or t.id = any($1::text[]::uuid[]))
      and ($2::date is null or e.date >= $2)
      and #{conditions}
    """
    |> Repo.rows!([transaction_ids, rule.effective_date | params])
    |> MapSet.new(& &1.id)
  end

  defp field("set_transaction_category"), do: "category_id"
  defp field("bayes_categorize"), do: "category_id"
  defp field("set_transaction_name"), do: "name"
  defp field("exclude_transaction"), do: "excluded"
  defp field("set_investment_activity_label"), do: "investment_activity_label"
  defp field("fill_similar_merchants"), do: "merchant_id"

  defp apply_action(_type, _value, []), do: 0

  defp apply_action("set_transaction_category", category_id, ids),
    do:
      AutomaticFieldChanges.set_field(
        "transactions",
        "category_id",
        "uuid",
        "rule",
        Enum.map(ids, &{&1, category_id})
      )

  defp apply_action("set_investment_activity_label", label, ids),
    do:
      AutomaticFieldChanges.set_field(
        "transactions",
        "investment_activity_label",
        "text",
        "rule",
        Enum.map(ids, &{&1, label})
      )

  defp apply_action("set_transaction_name", name, ids),
    do:
      AutomaticFieldChanges.set_field(
        "entries",
        "name",
        "text",
        "rule",
        Enum.map(ids, &{&1, name})
      )

  defp apply_action("exclude_transaction", _, ids),
    do:
      AutomaticFieldChanges.set_field(
        "entries",
        "excluded",
        "boolean",
        "rule",
        Enum.map(ids, &{&1, "true"})
      )

  defp apply_action("fill_similar_merchants", _, ids) do
    unknown =
      Repo.rows!(
        """
        select t.id::text, e.name
        from transactions t
        join entries e on e.entryable_id = t.id and e.entryable_type = 'Transaction'
        where t.id = any($1::text[]::uuid[])
          and t.merchant_id is null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and not coalesce(t.locked_attributes, '{}') ? 'merchant_id'
        """,
        [ids]
      )

    if unknown == [] do
      0
    else
      index =
        """
        select e.name, t.merchant_id::text
        from transactions t
        join entries e on e.entryable_id = t.id and e.entryable_type = 'Transaction'
        where t.merchant_id is not null
          and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
          and not #{recently_set_by_sql("similar", "merchant_id")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples])
        |> Enum.map(&{&1.name, &1.merchant_id})
        |> MerchantMatcher.index()

      found =
        for transaction <- unknown,
            id = MerchantMatcher.find(index, transaction.name),
            do: {transaction.id, id}

      AutomaticFieldChanges.set_field("transactions", "merchant_id", "uuid", "similar", found)
    end
  end

  defp apply_action("bayes_categorize", _, ids) do
    uncategorized =
      Repo.rows!(
        """
        select t.id::text, e.amount, #{classifier_text_sql()} as text
        from transactions t
        join entries e on e.entryable_id = t.id and e.entryable_type = 'Transaction'
        left join merchants m on m.id = t.merchant_id
        where t.id = any($1::text[]::uuid[])
          and t.category_id is null
          and not e.excluded
          and t.kind not in ('funds_movement', 'cc_payment')
          and not coalesce(t.locked_attributes, '{}') ? 'category_id'
        """,
        [ids]
      )

    if uncategorized == [] do
      0
    else
      model =
        """
        select t.category_id::text, e.amount, #{classifier_text_sql()} as text
        from transactions t
        join entries e on e.entryable_id = t.id and e.entryable_type = 'Transaction'
        left join merchants m on m.id = t.merchant_id
        where t.category_id is not null and not #{recently_set_by_sql("bayes", "category_id")}
        order by t.created_at desc, t.id desc
        limit $1
        """
        |> Repo.rows!([@maximum_examples])
        |> CategoryClassifier.train()

      found =
        for transaction <- uncategorized,
            category_id = CategoryClassifier.classify(model, transaction.text, transaction.amount),
            do: {transaction.id, category_id}

      AutomaticFieldChanges.set_field("transactions", "category_id", "uuid", "bayes", found)
    end
  end

  defp classifier_text_sql, do: "concat_ws(' ', e.name, e.notes, m.name)"

  # The classifier and the matcher don't learn from their own recent results. An
  # older result that nobody corrected counts as right.
  defp recently_set_by_sql(source, field) do
    """
    (not coalesce(t.locked_attributes, '{}') ? '#{field}'
     and exists (
       select 1 from data_enrichments de
       where de.enrichable_type = 'Transaction'
         and de.enrichable_id = t.id
         and de.attribute_name = '#{field}'
         and de.source = '#{source}'
         and de.value = to_jsonb(t.#{field}::text)
         and de.metadata ->> 'superseded' is distinct from 'true'
         and de.updated_at > now() - interval '#{@days_before_own_labels_count} days'
         and not exists (
           select 1 from data_enrichments later
           where later.enrichable_type = de.enrichable_type
             and later.enrichable_id = de.enrichable_id
             and later.attribute_name = de.attribute_name
             and later.updated_at > de.updated_at
         )
     ))
    """
  end
end
