defmodule Sure.Transactions do
  alias Sure.Repo

  defmodule Filters do
    @moduledoc "A nil field doesn't filter. Without a sort, the newest come first."
    defstruct [:search, :account_id, :category_id, :type, :from, :to, :sort]

    @types ~w(expense income transfer)
    @sorts ~w(date_asc amount_desc amount_asc name_asc name_desc)

    def from_params(params) do
      %__MODULE__{
        search: text(params["search"]),
        account_id: text(params["account_id"]),
        category_id: text(params["category_id"]),
        type: if(params["type"] in @types, do: params["type"]),
        from: date(params["from"]),
        to: date(params["to"]),
        sort: if(params["sort"] in @sorts, do: params["sort"])
      }
    end

    def to_params(%__MODULE__{} = filters) do
      for {key, value} when value != nil <- Map.from_struct(filters),
          into: %{},
          do: {to_string(key), to_string(value)}
    end

    defp text(value) when is_binary(value) do
      case String.trim(value) do
        "" -> nil
        trimmed -> trimmed
      end
    end

    defp text(_), do: nil

    defp date(value) when is_binary(value) do
      case Date.from_iso8601(value) do
        {:ok, date} -> date
        {:error, _} -> nil
      end
    end

    defp date(_), do: nil
  end

  @matching_transactions """
  from entries e
  join transactions t on t.id = e.entryable_id and e.entryable_type = 'Transaction'
  join accounts a on a.id = e.account_id
  left join categories c on c.id = t.category_id
  where a.status in ('draft', 'active')
    and not exists (select 1 from entries part where part.parent_entry_id = e.id)
    and ($1::text is null
         or position(lower($1) in lower(e.name)) > 0
         or position(lower($1) in lower(e.notes)) > 0)
    and ($2::text is null or a.id::text = $2)
    and ($3::text is null
         or c.id::text = $3
         or c.parent_id::text = $3
         or ($3 = 'uncategorized' and c.id is null and t.kind not in ('funds_movement', 'cc_payment')))
    and ($4::text is null
         or $4 = case when t.kind in ('funds_movement', 'cc_payment', 'investment_contribution') then 'transfer'
                      when e.amount < 0 then 'income'
                      else 'expense' end)
    and ($5::date is null or e.date >= $5)
    and ($6::date is null or e.date <= $6)
  """

  def list(%Filters{} = filters, limit, offset) do
    Repo.rows!(
      """
      select e.id::text, e.date, e.name, e.amount, e.excluded, 'Transaction' as type,
             a.id::text as account_id, a.name as account_name,
             c.name as category_name, c.color as category_color,
             t.kind, coalesce(t.extra -> 'plaid' ->> 'pending', 'false') = 'true' as pending
      #{@matching_transactions}
      order by #{order_sql(filters.sort)}
      limit $7 offset $8
      """,
      sql_params(filters) ++ [limit, offset]
    )
  end

  @newest_first "e.date desc, e.created_at desc, e.id desc"

  # Amounts are ordered by size, whether money went in or out.
  defp order_sql(nil), do: @newest_first
  defp order_sql("date_asc"), do: "e.date, e.created_at, e.id"
  defp order_sql("amount_desc"), do: "abs(e.amount) desc, #{@newest_first}"
  defp order_sql("amount_asc"), do: "abs(e.amount), #{@newest_first}"
  defp order_sql("name_asc"), do: "lower(e.name), #{@newest_first}"
  defp order_sql("name_desc"), do: "lower(e.name) desc, #{@newest_first}"

  @doc """
  The number of matches, and income and expenses among them. The amounts leave
  out transfers, excluded transactions, and retirement and health accounts.
  Future transactions only count when the date filters ask for them.
  """
  def totals(%Filters{} = filters) do
    [totals] =
      Repo.rows!(
        """
        select count(*) as count,
               coalesce(-sum(e.amount) filter (where e.amount < 0 and #{counted_in_totals()}), 0) as income,
               coalesce(sum(e.amount) filter (where e.amount > 0 and #{counted_in_totals()}), 0) as expenses
        #{@matching_transactions}
        """,
        sql_params(filters) ++ [Sure.Today.date()]
      )

    totals
  end

  defp counted_in_totals do
    """
    not e.excluded
    and t.kind not in ('funds_movement', 'cc_payment', 'investment_contribution')
    and (e.date <= $7 or $6::date is not null or $5::date > $7)
    and #{Sure.Accounts.not_retirement_or_health_account_sql()}
    """
  end

  defp sql_params(filters) do
    [
      filters.search,
      filters.account_id,
      filters.category_id,
      filters.type,
      filters.from,
      filters.to
    ]
  end
end
