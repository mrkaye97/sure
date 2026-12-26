defmodule Sure.Repo.Migrations.RebuildSchema do
  use Ecto.Migration

  @old_tables ~w(
    account_providers accounts balances budget_categories budgets categories data_enrichments
    entries families holdings imports merchants plaid_accounts plaid_items rejected_transfers
    retirement_plan_accounts retirement_plan_streams retirement_plans rule_actions
    rule_conditions rules securities security_prices security_splits settings trades
    transactions transfers users valuations
  )

  # Each of these would lose data, so the migration stops when it finds one.
  @unsupported_rows [
    {"more than one family", "select from families offset 1"},
    {"more than one active user", "select from users where active offset 1"},
    {"a bank that is being deleted", "select from plaid_items where scheduled_for_deletion"},
    {"an account of another type",
     "select from accounts where accountable_type not in ('Depository', 'Investment', 'CreditCard')"},
    {"an account linked to something other than Plaid",
     "select from account_providers where provider_type <> 'PlaidAccount'"},
    {"an entry from something other than Plaid", "select from entries where source <> 'plaid'"},
    {"a merchant from something other than Plaid",
     "select from merchants where type <> 'ProviderMerchant' or source <> 'plaid'"},
    {"an amount that isn't in US dollars",
     """
     select from entries where currency <> 'USD'
     union all select from accounts where currency <> 'USD'
     union all select from balances where currency <> 'USD'
     union all select from holdings where currency <> 'USD'
     union all select from security_prices where currency <> 'USD'
     """}
  ]

  def up do
    for {problem, query} <- @unsupported_rows do
      execute("""
      do $$ begin
        if exists (#{query}) then raise exception 'Found #{String.replace(problem, "'", "''")}'; end if;
      end $$
      """)
    end

    execute("create schema old")
    for table <- @old_tables, do: execute("alter table #{table} set schema old")
    execute("drop type account_status")

    create_types()
    create_and_fill_tables()
    create_indexes()

    execute("drop schema old cascade")
    execute("drop extension if exists pgcrypto")
  end

  defp create_types do
    execute("create type account_type as enum ('Depository', 'Investment', 'CreditCard')")
    execute("create type account_classification as enum ('asset', 'liability')")
    execute("create type account_status as enum ('draft', 'active', 'disabled')")
    execute("create type bank_status as enum ('good', 'requires_update')")
    execute("create type entry_type as enum ('Transaction', 'Trade', 'Valuation')")

    execute("""
    create type transaction_kind as enum (
      'standard', 'one_time', 'funds_movement', 'cc_payment', 'investment_contribution'
    )
    """)

    execute("""
    create type investment_activity as enum (
      'Buy', 'Sell', 'Sweep In', 'Sweep Out', 'Dividend', 'Reinvestment', 'Interest', 'Fee',
      'Transfer', 'Contribution', 'Withdrawal', 'Exchange', 'Other'
    )
    """)

    execute(
      "create type valuation_kind as enum ('opening_anchor', 'current_anchor', 'reconciliation')"
    )

    execute("create type cost_basis_source as enum ('calculated', 'provider')")
    execute("create type enriched_record_type as enum ('Entry', 'Transaction')")
    execute("create type enrichment_source as enum ('plaid', 'rule', 'similar', 'bayes')")

    execute("""
    create type rule_condition_type as enum (
      'compound', 'transaction_name', 'transaction_amount', 'transaction_type',
      'transaction_account', 'transaction_notes'
    )
    """)

    execute("""
    create type rule_condition_operator as enum (
      'and', 'or', 'like', 'not_like', 'starts_with', 'ends_with', 'matches_regex', 'is_null',
      'is_not_null', '=', '!=', '>', '>=', '<', '<='
    )
    """)

    execute("""
    create type rule_action_type as enum (
      'set_transaction_category', 'set_transaction_name', 'set_investment_activity_label',
      'exclude_transaction', 'fill_similar_merchants', 'bayes_categorize'
    )
    """)

    execute("create type retirement_mode as enum ('traditional', 'fire')")
    execute("create type retirement_stream_kind as enum ('expense', 'income', 'one_off')")
    execute("create type retirement_stream_source as enum ('manual', 'seeded_living_costs')")
  end

  defp create_and_fill_tables do
    execute("""
    create table users (
      id uuid primary key default gen_random_uuid(),
      email text not null unique,
      password_digest text not null,
      timezone text not null,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into users (id, email, password_digest, timezone, created_at, updated_at)
    select u.id, u.email, u.password_digest, f.timezone,
           u.created_at at time zone 'UTC', u.updated_at at time zone 'UTC'
    from old.users u
    join old.families f on f.id = u.family_id
    where u.active
    """)

    execute("""
    create table plaid_items (
      id uuid primary key default gen_random_uuid(),
      plaid_id text not null unique,
      name text,
      access_token text not null,
      status bank_status not null default 'good',
      next_cursor text,
      investments_updated_at text,
      available_products text[] not null default '{}',
      billed_products text[] not null default '{}',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into plaid_items (
      id, plaid_id, name, access_token, status, next_cursor, investments_updated_at,
      available_products, billed_products, created_at, updated_at
    )
    select id, plaid_id, name, access_token, status::text::bank_status, next_cursor,
           investments_updated_at, coalesce(available_products, '{}'), coalesce(billed_products, '{}'),
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.plaid_items
    """)

    execute("""
    create table plaid_accounts (
      id uuid primary key default gen_random_uuid(),
      plaid_item_id uuid not null references plaid_items,
      plaid_id text not null,
      name text not null,
      mask text,
      plaid_type text not null,
      plaid_subtype text,
      current_balance numeric,
      available_balance numeric,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      unique (plaid_item_id, plaid_id)
    )
    """)

    execute("""
    insert into plaid_accounts (
      id, plaid_item_id, plaid_id, name, mask, plaid_type, plaid_subtype, current_balance,
      available_balance, created_at, updated_at
    )
    select id, plaid_item_id, plaid_id, name, mask, plaid_type, plaid_subtype, current_balance,
           available_balance, created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.plaid_accounts
    """)

    execute("""
    create table accounts (
      id uuid primary key default gen_random_uuid(),
      plaid_account_id uuid unique references plaid_accounts,
      name text not null,
      institution_name text,
      type account_type not null,
      subtype text,
      classification account_classification not null generated always as (
        case when type = 'CreditCard' then 'liability'::account_classification
             else 'asset'::account_classification end
      ) stored,
      status account_status not null default 'active',
      disabled_at timestamptz,
      balance numeric not null default 0,
      cash_balance numeric not null default 0,
      history_valid_until date,
      exclude_from_reports boolean not null default false,
      enable_category_matcher boolean not null default true,
      apr float8,
      intro_apr_expires_on date,
      minimum_payment numeric,
      statement_close_day integer check (statement_close_day between 1 and 31),
      due_day integer check (due_day between 1 and 31),
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into accounts (
      id, plaid_account_id, name, institution_name, type, subtype, status, disabled_at, balance,
      cash_balance, history_valid_until, exclude_from_reports, enable_category_matcher, apr,
      intro_apr_expires_on, minimum_payment, statement_close_day, due_day, created_at, updated_at
    )
    select a.id, coalesce(ap.provider_id, a.plaid_account_id), a.name, a.institution_name,
           a.accountable_type::text::account_type, a.subtype, a.status::text::account_status,
           a.disabled_at at time zone 'UTC', coalesce(a.balance, 0), coalesce(a.cash_balance, 0),
           a.history_valid_until, a.exclude_from_reports, a.enable_category_matcher, a.apr,
           a.intro_apr_expires_on, a.minimum_payment, a.statement_close_day, a.due_day,
           a.created_at at time zone 'UTC', a.updated_at at time zone 'UTC'
    from old.accounts a
    left join old.account_providers ap on ap.account_id = a.id
    """)

    execute("""
    create table balances (
      account_id uuid not null references accounts on delete cascade,
      date date not null,
      balance numeric not null,
      cash_balance numeric not null default 0,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (account_id, date)
    )
    """)

    execute("""
    insert into balances (account_id, date, balance, cash_balance, created_at, updated_at)
    select account_id, date, balance, coalesce(cash_balance, 0),
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.balances
    """)

    execute("""
    create table securities (
      id uuid primary key default gen_random_uuid(),
      ticker text not null,
      exchange_operating_mic text,
      name text,
      offline boolean not null default false,
      failed_fetch_at timestamptz,
      prices_fetched_at timestamptz,
      first_provider_price_on date,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into securities (
      id, ticker, exchange_operating_mic, name, offline, failed_fetch_at, prices_fetched_at,
      first_provider_price_on, created_at, updated_at
    )
    select id, ticker, exchange_operating_mic, name, offline, failed_fetch_at at time zone 'UTC',
           prices_fetched_at at time zone 'UTC', first_provider_price_on,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.securities
    """)

    execute("""
    create table security_prices (
      security_id uuid not null references securities,
      date date not null,
      price numeric not null,
      provisional boolean not null default false,
      carried_forward boolean not null default false,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (security_id, date)
    )
    """)

    execute("""
    insert into security_prices (
      security_id, date, price, provisional, carried_forward, created_at, updated_at
    )
    select security_id, date, price, provisional, carried_forward,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.security_prices
    """)

    execute("""
    create table security_splits (
      security_id uuid not null references securities on delete cascade,
      ex_date date not null,
      numerator integer not null check (numerator > 0),
      denominator integer not null check (denominator > 0),
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (security_id, ex_date),
      check (numerator <> denominator)
    )
    """)

    execute("""
    insert into security_splits (security_id, ex_date, numerator, denominator, created_at, updated_at)
    select security_id, ex_date, numerator, denominator,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.security_splits
    """)

    execute("""
    create table holdings (
      account_id uuid not null references accounts on delete cascade,
      security_id uuid not null references securities,
      date date not null,
      qty numeric not null,
      price numeric not null,
      amount numeric not null,
      cost_basis numeric,
      cost_basis_source cost_basis_source,
      reported_by_bank boolean not null default false,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (account_id, security_id, date)
    )
    """)

    execute("""
    insert into holdings (
      account_id, security_id, date, qty, price, amount, cost_basis, cost_basis_source,
      reported_by_bank, created_at, updated_at
    )
    select account_id, security_id, date, qty, price, amount, cost_basis,
           cost_basis_source::text::cost_basis_source, account_provider_id is not null,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.holdings
    """)

    execute("""
    create table categories (
      id uuid primary key default gen_random_uuid(),
      parent_id uuid references categories,
      name text not null unique,
      color text not null default '#6172F3',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into categories (id, parent_id, name, color, created_at, updated_at)
    select id, parent_id, name, color, created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.categories
    """)

    execute("""
    create table merchants (
      id uuid primary key default gen_random_uuid(),
      plaid_id text unique,
      name text not null unique,
      website_url text,
      logo_url text,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into merchants (id, plaid_id, name, website_url, logo_url, created_at, updated_at)
    select id, provider_merchant_id, name, website_url, logo_url,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.merchants
    """)

    execute("""
    create table imports (
      id uuid primary key default gen_random_uuid(),
      account_id uuid not null references accounts on delete cascade,
      rows_count integer not null default 0,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    # Imports into deleted accounts have no transactions left.
    execute("""
    insert into imports (id, account_id, rows_count, created_at, updated_at)
    select i.id, i.account_id, i.rows_count,
           i.created_at at time zone 'UTC', i.updated_at at time zone 'UTC'
    from old.imports i
    join accounts a on a.id = i.account_id
    """)

    execute("""
    create table entries (
      id uuid primary key default gen_random_uuid(),
      account_id uuid not null references accounts on delete cascade,
      entryable_type entry_type not null,
      entryable_id uuid not null unique,
      parent_entry_id uuid references entries on delete cascade,
      import_id uuid references imports,
      external_id text,
      date date not null,
      amount numeric not null,
      name text not null,
      notes text,
      excluded boolean not null default false,
      user_modified boolean not null default false,
      import_locked boolean not null default false,
      locked_attributes jsonb not null default '{}',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      unique (account_id, external_id)
    )
    """)

    execute("""
    insert into entries (
      id, account_id, entryable_type, entryable_id, parent_entry_id, import_id, external_id, date,
      amount, name, notes, excluded, user_modified, import_locked, locked_attributes, created_at,
      updated_at
    )
    select id, account_id, entryable_type::text::entry_type, entryable_id, parent_entry_id,
           import_id, coalesce(external_id, plaid_id), date, amount, name, notes, excluded,
           user_modified, import_locked, coalesce(locked_attributes, '{}'),
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.entries
    """)

    execute("""
    create table transactions (
      id uuid primary key default gen_random_uuid(),
      category_id uuid references categories on delete set null,
      merchant_id uuid references merchants,
      kind transaction_kind not null default 'standard',
      investment_activity_label investment_activity,
      extra jsonb not null default '{}',
      locked_attributes jsonb not null default '{}',
      rules_checked_at timestamptz,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into transactions (
      id, category_id, merchant_id, kind, investment_activity_label, extra, locked_attributes,
      rules_checked_at, created_at, updated_at
    )
    select id, category_id, merchant_id, kind::text::transaction_kind,
           nullif(investment_activity_label, '')::text::investment_activity, extra,
           coalesce(locked_attributes, '{}'), rules_checked_at at time zone 'UTC',
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.transactions
    """)

    execute("""
    create table trades (
      id uuid primary key default gen_random_uuid(),
      security_id uuid not null references securities,
      qty numeric not null,
      price numeric not null,
      fee numeric not null default 0,
      investment_activity_label investment_activity,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into trades (id, security_id, qty, price, fee, investment_activity_label, created_at, updated_at)
    select id, security_id, qty, price, fee,
           nullif(investment_activity_label, '')::text::investment_activity,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.trades
    """)

    execute("""
    create table valuations (
      id uuid primary key default gen_random_uuid(),
      kind valuation_kind not null default 'reconciliation',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into valuations (id, kind, created_at, updated_at)
    select id, kind::text::valuation_kind, created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.valuations
    """)

    execute("""
    create table transfers (
      id uuid primary key default gen_random_uuid(),
      inflow_transaction_id uuid not null unique references transactions on delete cascade,
      outflow_transaction_id uuid not null unique references transactions on delete cascade,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into transfers (id, inflow_transaction_id, outflow_transaction_id, created_at, updated_at)
    select id, inflow_transaction_id, outflow_transaction_id,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.transfers
    """)

    execute("""
    create table rejected_transfers (
      inflow_transaction_id uuid not null references transactions on delete cascade,
      outflow_transaction_id uuid not null references transactions on delete cascade,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (inflow_transaction_id, outflow_transaction_id)
    )
    """)

    execute("""
    insert into rejected_transfers (inflow_transaction_id, outflow_transaction_id, created_at, updated_at)
    select inflow_transaction_id, outflow_transaction_id,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.rejected_transfers
    """)

    execute("""
    create table data_enrichments (
      enrichable_type enriched_record_type not null,
      enrichable_id uuid not null,
      source enrichment_source not null,
      attribute_name text not null,
      value jsonb,
      metadata jsonb not null default '{}',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (enrichable_id, source, attribute_name)
    )
    """)

    execute("""
    insert into data_enrichments (
      enrichable_type, enrichable_id, source, attribute_name, value, metadata, created_at, updated_at
    )
    select enrichable_type::text::enriched_record_type, enrichable_id, source::text::enrichment_source,
           attribute_name, value, coalesce(metadata, '{}'),
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.data_enrichments
    """)

    execute("""
    create table budgets (
      id uuid primary key default gen_random_uuid(),
      month date not null unique check (extract(day from month) = 1),
      expected_income numeric,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into budgets (id, month, expected_income, created_at, updated_at)
    select id, start_date, expected_income, created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.budgets
    where budgeted_spending is not null
    """)

    execute("""
    create table budget_categories (
      budget_id uuid not null references budgets on delete cascade,
      category_id uuid not null references categories,
      budgeted_spending numeric not null,
      rollover_enabled boolean not null default false,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (budget_id, category_id)
    )
    """)

    execute("""
    insert into budget_categories (
      budget_id, category_id, budgeted_spending, rollover_enabled, created_at, updated_at
    )
    select bc.budget_id, bc.category_id, bc.budgeted_spending, bc.rollover_enabled,
           bc.created_at at time zone 'UTC', bc.updated_at at time zone 'UTC'
    from old.budget_categories bc
    join budgets b on b.id = bc.budget_id
    """)

    execute("""
    create table rules (
      id uuid primary key default gen_random_uuid(),
      name text,
      active boolean not null default false,
      position integer not null default 0,
      effective_date date,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into rules (id, name, active, position, effective_date, created_at, updated_at)
    select id, name, active, position, effective_date,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.rules
    """)

    execute("""
    create table rule_conditions (
      id uuid primary key default gen_random_uuid(),
      rule_id uuid references rules,
      parent_id uuid references rule_conditions,
      condition_type rule_condition_type not null,
      operator rule_condition_operator not null,
      value text,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      check (num_nonnulls(rule_id, parent_id) = 1)
    )
    """)

    execute("""
    insert into rule_conditions (
      id, rule_id, parent_id, condition_type, operator, value, created_at, updated_at
    )
    select id, rule_id, parent_id, condition_type::text::rule_condition_type,
           operator::text::rule_condition_operator, value,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.rule_conditions
    """)

    execute("""
    create table rule_actions (
      id uuid primary key default gen_random_uuid(),
      rule_id uuid not null references rules,
      action_type rule_action_type not null,
      value text,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into rule_actions (id, rule_id, action_type, value, created_at, updated_at)
    select id, rule_id, action_type::text::rule_action_type, value,
           created_at at time zone 'UTC', updated_at at time zone 'UTC'
    from old.rule_actions
    """)

    execute("""
    create table retirement_plans (
      id uuid primary key default gen_random_uuid(),
      user_id uuid not null unique references users on delete cascade,
      mode retirement_mode not null default 'traditional',
      birth_year integer check (birth_year between 1900 and 2100),
      retirement_date date,
      end_age integer not null default 90 check (end_age between 50 and 120),
      safe_withdrawal_rate float8 not null default 0.04
        check (safe_withdrawal_rate > 0 and safe_withdrawal_rate <= 1),
      expected_annual_return float8 not null default 0.05
        check (expected_annual_return > -1 and expected_annual_return <= 1),
      return_volatility float8 not null default 0.12 check (return_volatility between 0 and 1),
      inflation_rate float8 not null default 0.03 check (inflation_rate > -1 and inflation_rate <= 1),
      savings_rate float8 check (savings_rate between 0 and 1),
      success_target float8 not null default 0.9 check (success_target > 0 and success_target <= 1),
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
    """)

    execute("""
    insert into retirement_plans (
      id, user_id, mode, birth_year, retirement_date, end_age, safe_withdrawal_rate,
      expected_annual_return, return_volatility, inflation_rate, savings_rate, success_target,
      created_at, updated_at
    )
    select p.id, p.user_id, p.mode::text::retirement_mode, p.birth_year, p.retirement_date, p.end_age,
           p.safe_withdrawal_rate, p.expected_annual_return, p.return_volatility, p.inflation_rate,
           p.savings_rate, p.success_target,
           p.created_at at time zone 'UTC', p.updated_at at time zone 'UTC'
    from old.retirement_plans p
    join users u on u.id = p.user_id
    """)

    execute("""
    create table retirement_plan_accounts (
      retirement_plan_id uuid not null references retirement_plans on delete cascade,
      account_id uuid not null references accounts on delete cascade,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (retirement_plan_id, account_id)
    )
    """)

    execute("""
    insert into retirement_plan_accounts (retirement_plan_id, account_id, created_at, updated_at)
    select pa.retirement_plan_id, pa.account_id,
           pa.created_at at time zone 'UTC', pa.updated_at at time zone 'UTC'
    from old.retirement_plan_accounts pa
    join retirement_plans p on p.id = pa.retirement_plan_id
    """)

    execute("""
    create table retirement_plan_streams (
      id uuid primary key default gen_random_uuid(),
      retirement_plan_id uuid not null references retirement_plans on delete cascade,
      kind retirement_stream_kind not null,
      name text not null,
      annual_amount numeric not null check (annual_amount > 0),
      start_year integer,
      end_year integer,
      indexed boolean not null default true,
      valued_on date not null,
      source retirement_stream_source not null default 'manual',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      check (end_year >= start_year)
    )
    """)

    execute("""
    insert into retirement_plan_streams (
      id, retirement_plan_id, kind, name, annual_amount, start_year, end_year, indexed, valued_on,
      source, created_at, updated_at
    )
    select s.id, s.retirement_plan_id, s.kind::text::retirement_stream_kind, s.name, s.annual_amount,
           s.start_year, s.end_year, s.indexed, s.valued_on, s.source::text::retirement_stream_source,
           s.created_at at time zone 'UTC', s.updated_at at time zone 'UTC'
    from old.retirement_plan_streams s
    join retirement_plans p on p.id = s.retirement_plan_id
    """)
  end

  # Primary keys and unique constraints already have an index. Other tables are small
  # enough to read whole.
  defp create_indexes do
    execute("create index entries_account_id_date_idx on entries (account_id, date)")

    execute("""
    create index entries_parent_entry_id_idx on entries (parent_entry_id)
    where parent_entry_id is not null
    """)

    execute("create index transactions_category_id_idx on transactions (category_id)")

    execute("""
    create unique index securities_ticker_exchange_idx
    on securities (upper(ticker), coalesce(upper(exchange_operating_mic), ''))
    """)
  end
end
