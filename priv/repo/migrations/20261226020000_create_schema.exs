defmodule Sure.Repo.Migrations.CreateSchema do
  use Ecto.Migration

  def up do
    Oban.Migration.up(version: 14)
    create_types()
    create_tables()
    create_indexes()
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

  defp create_tables do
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
    create table imports (
      id uuid primary key default gen_random_uuid(),
      account_id uuid not null references accounts on delete cascade,
      rows_count integer not null default 0,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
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
    create table valuations (
      id uuid primary key default gen_random_uuid(),
      kind valuation_kind not null default 'reconciliation',
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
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
    create table rejected_transfers (
      inflow_transaction_id uuid not null references transactions on delete cascade,
      outflow_transaction_id uuid not null references transactions on delete cascade,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (inflow_transaction_id, outflow_transaction_id)
    )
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
    create table budgets (
      id uuid primary key default gen_random_uuid(),
      month date not null unique check (extract(day from month) = 1),
      expected_income numeric,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now()
    )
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
    create table retirement_plan_accounts (
      retirement_plan_id uuid not null references retirement_plans on delete cascade,
      account_id uuid not null references accounts on delete cascade,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (retirement_plan_id, account_id)
    )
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
