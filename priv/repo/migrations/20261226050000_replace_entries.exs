defmodule Sure.Repo.Migrations.ReplaceEntries do
  use Ecto.Migration

  def up do
    move_to_transactions()
    move_to_trades()
    move_to_valuations()

    execute("drop table entries")
    execute("drop type entry_type")
  end

  defp move_to_transactions do
    execute("""
    alter table transactions
      add column account_id uuid references accounts on delete cascade,
      add column split_from_id uuid references transactions on delete cascade,
      add column import_id uuid references imports,
      add column external_id text,
      add column date date,
      add column amount numeric,
      add column name text,
      add column notes text,
      add column excluded boolean not null default false,
      add column user_modified boolean not null default false,
      add column import_locked boolean not null default false
    """)

    execute("""
    update transactions t
    set account_id = e.account_id,
        split_from_id = original.entryable_id,
        import_id = e.import_id,
        external_id = e.external_id,
        date = e.date,
        amount = e.amount,
        name = e.name,
        notes = e.notes,
        excluded = e.excluded,
        user_modified = e.user_modified,
        import_locked = e.import_locked,
        locked_attributes = e.locked_attributes || t.locked_attributes,
        created_at = e.created_at,
        updated_at = greatest(e.updated_at, t.updated_at)
    from entries e
    left join entries original on original.id = e.parent_entry_id
    where e.entryable_id = t.id
    """)

    execute("""
    update data_enrichments d
    set enrichable_type = 'Transaction', enrichable_id = e.entryable_id
    from entries e
    where d.enrichable_type = 'Entry' and e.id = d.enrichable_id
    """)

    execute("""
    alter table transactions
      alter column account_id set not null,
      alter column date set not null,
      alter column amount set not null,
      alter column name set not null,
      add unique (account_id, external_id)
    """)

    execute("create index transactions_account_id_date_idx on transactions (account_id, date)")

    execute("""
    create index transactions_split_from_id_idx on transactions (split_from_id)
    where split_from_id is not null
    """)
  end

  defp move_to_trades do
    execute("""
    alter table trades
      add column account_id uuid references accounts on delete cascade,
      add column external_id text,
      add column date date,
      add column name text,
      add column amount numeric not null generated always as (round(qty * price, 4)) stored
    """)

    execute("""
    update trades t
    set account_id = e.account_id, external_id = e.external_id, date = e.date, name = e.name,
        created_at = e.created_at, updated_at = greatest(e.updated_at, t.updated_at)
    from entries e
    where e.entryable_id = t.id
    """)

    execute("""
    alter table trades
      alter column account_id set not null,
      alter column date set not null,
      alter column name set not null,
      add unique (account_id, external_id)
    """)
  end

  defp move_to_valuations do
    execute("alter table valuations rename to old_valuations")

    execute("""
    create table valuations (
      account_id uuid not null references accounts on delete cascade,
      date date not null,
      kind valuation_kind not null,
      balance numeric not null,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      primary key (account_id, date)
    )
    """)

    execute("""
    insert into valuations (account_id, date, kind, balance, created_at, updated_at)
    select e.account_id, e.date, v.kind, e.amount, e.created_at, greatest(e.updated_at, v.updated_at)
    from old_valuations v
    join entries e on e.entryable_id = v.id
    """)

    execute("drop table old_valuations")
  end
end
