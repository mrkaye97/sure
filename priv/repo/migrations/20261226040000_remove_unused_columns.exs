defmodule Sure.Repo.Migrations.RemoveUnusedColumns do
  use Ecto.Migration

  def up do
    stop_if_a_removed_column_was_used()

    execute("alter table merchants drop column website_url, drop column logo_url")

    execute(
      "alter table plaid_accounts drop column current_balance, drop column available_balance"
    )

    execute("alter table plaid_items drop column available_products, drop column billed_products")

    execute("alter table imports drop column rows_count")
    execute("alter table trades drop column fee")
    execute("alter table rules drop column effective_date")

    execute("""
    alter table accounts
      drop column apr,
      drop column intro_apr_expires_on,
      drop column minimum_payment,
      drop column statement_close_day,
      drop column due_day,
      drop column exclude_from_reports,
      drop column enable_category_matcher
    """)

    execute("alter type account_status rename to old_account_status")
    execute("create type account_status as enum ('active', 'disabled')")
    execute("alter table accounts alter column status drop default")

    execute(
      "alter table accounts alter column status type account_status using status::text::account_status"
    )

    execute("alter table accounts alter column status set default 'active'")
    execute("drop type old_account_status")

    # These are repeated earlier prices. New quotes are fetched from the last saved
    # date on, so one after the last real quote would hide the days before it.
    execute("""
    delete from security_prices repeated
    where (provisional or carried_forward)
      and not exists (
        select 1 from security_prices later
        where later.security_id = repeated.security_id and later.date > repeated.date
          and not later.provisional and not later.carried_forward
      )
    """)

    execute("alter table security_prices drop column provisional, drop column carried_forward")

    execute("""
    alter table transactions
      add column pending boolean not null default false,
      add column replaced_pending boolean not null default false
    """)

    execute("""
    update transactions
    set pending = coalesce(extra -> 'plaid' ->> 'pending', 'false') = 'true',
        replaced_pending = extra ? 'auto_claimed_pending_ids'
    """)

    execute("alter table transactions drop column extra")
  end

  defp stop_if_a_removed_column_was_used do
    execute("""
    do $$
    begin
      if exists (select 1 from trades where fee <> 0)
         or exists (select 1 from rules where effective_date is not null)
         or exists (
           select 1 from accounts
           where exclude_from_reports or not enable_category_matcher or status = 'draft'
         )
      then
        raise exception 'A column that this migration removes has a value';
      end if;
    end $$
    """)
  end
end
