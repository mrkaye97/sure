defmodule Sure.Repo.Migrations.MergeSmallTables do
  use Ecto.Migration

  def up do
    move_plaid_accounts_to_accounts()
    move_merchants_to_transactions()
    move_conditions_and_actions_to_rules()
  end

  defp move_plaid_accounts_to_accounts do
    execute("""
    alter table accounts
      add column plaid_item_id uuid references plaid_items,
      add column plaid_id text,
      add column mask text,
      add unique (plaid_item_id, plaid_id),
      add check (num_nonnulls(plaid_item_id, plaid_id) in (0, 2))
    """)

    execute("""
    update accounts a
    set plaid_item_id = p.plaid_item_id, plaid_id = p.plaid_id, mask = p.mask
    from plaid_accounts p
    where p.id = a.plaid_account_id
    """)

    execute("alter table accounts drop column plaid_account_id")
    execute("drop table plaid_accounts")
  end

  defp move_merchants_to_transactions do
    execute("alter table transactions add column merchant_name text")
    execute("alter table transactions rename column merchant_set_by to merchant_name_set_by")

    execute("""
    update transactions t set merchant_name = m.name
    from merchants m where m.id = t.merchant_id
    """)

    execute("alter table transactions drop column merchant_id")
    execute("drop table merchants")
  end

  # `conditions` is a list of groups. A transaction matches a rule when every group
  # has at least one condition that's true.
  defp move_conditions_and_actions_to_rules do
    execute("""
    alter table rules
      add column conditions jsonb not null default '[]',
      add column actions jsonb not null default '{}'
    """)

    execute("""
    with conditions as (
      select id, rule_id, parent_id, condition_type, operator, created_at,
             jsonb_build_object('type', condition_type, 'operator', operator, 'value', value) as condition
      from rule_conditions
    ),
    groups as (
      select rule_id, created_at, id, jsonb_build_array(condition) as conditions
      from conditions
      where rule_id is not null and condition_type <> 'compound'
      union all
      select parent.rule_id, parent.created_at, parent.id,
             jsonb_agg(child.condition order by child.created_at, child.id)
      from conditions parent
      join conditions child on child.parent_id = parent.id
      where parent.operator = 'or'
      group by parent.rule_id, parent.created_at, parent.id
      union all
      select parent.rule_id, parent.created_at, child.id, jsonb_build_array(child.condition)
      from conditions parent
      join conditions child on child.parent_id = parent.id
      where parent.operator = 'and'
    )
    update rules set conditions = grouped.conditions
    from (
      select rule_id, jsonb_agg(conditions order by created_at, id) as conditions
      from groups group by rule_id
    ) grouped
    where grouped.rule_id = rules.id
    """)

    execute("""
    update rules set actions = grouped.actions
    from (
      select rule_id, jsonb_object_agg(action_type, value) as actions
      from rule_actions group by rule_id
    ) grouped
    where grouped.rule_id = rules.id
    """)

    execute("drop table rule_conditions, rule_actions")
    execute("drop type rule_condition_type, rule_condition_operator, rule_action_type")
  end
end
