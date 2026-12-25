defmodule Sure.CsvImport do
  @moduledoc "Reads transactions from a CSV file and adds them to one account."

  alias Sure.{AccountHistory, Categories, Repo, Rules, Today, TransactionEditing}

  @date_orders [
    {"year-month-day", ~r/\A(?<y>\d{4})[-\/.]?(?<m>\d{1,2})[-\/.]?(?<d>\d{1,2})\z/},
    {"month/day/year", ~r/\A(?<m>\d{1,2})[-\/.](?<d>\d{1,2})[-\/.](?<y>\d{4}|\d{2})\z/},
    {"day/month/year", ~r/\A(?<d>\d{1,2})[-\/.](?<m>\d{1,2})[-\/.](?<y>\d{4}|\d{2})\z/}
  ]

  @column_names %{
    date: ["date", "transaction date", "posted date", "posting date"],
    amount: ["amount", "transaction amount"],
    name: ["name", "description", "payee", "merchant"],
    category: ["category"],
    notes: ["notes", "note", "memo"]
  }

  def date_orders, do: Enum.map(@date_orders, &elem(&1, 0))

  @doc "Splits a file into its header and rows. Each row is a map keyed by column name."
  def read(text) do
    text = text |> String.replace_prefix("\uFEFF", "") |> String.replace(~r/\r\n?/, "\n")
    [first_line | _] = String.split(text, "\n", parts: 2)
    separator = Enum.max_by([",", ";", "\t"], &(first_line |> String.split(&1) |> length()))

    if String.valid?(text) do
      case parser(separator).parse_string(text, skip_headers: false) do
        [header | rows] when rows != [] ->
          header = Enum.map(header, &String.trim/1)

          {:ok,
           %{
             header: header,
             rows: for(row <- rows, row != [""], do: header |> Enum.zip(row) |> Map.new())
           }}

        _ ->
          {:error, "The file has no rows."}
      end
    else
      {:error, "The file isn't saved as UTF-8 text."}
    end
  rescue
    NimbleCSV.ParseError -> {:error, "The file isn't a valid CSV file."}
  end

  defp parser(","), do: Sure.CsvImport.CommaParser
  defp parser(";"), do: Sure.CsvImport.SemicolonParser
  defp parser("\t"), do: Sure.CsvImport.TabParser

  @doc "A first guess at which column is which and how dates are written."
  def guess_settings(%{header: header, rows: rows}) do
    columns =
      for {field, names} <- @column_names, into: %{} do
        {field, Enum.find(header, &(String.downcase(&1) in names))}
      end

    dates = for row <- rows, date = row[columns.date], do: String.trim(date)

    date_order =
      Enum.max_by(date_orders(), fn order ->
        Enum.count(dates, &match?({:ok, _}, parse_date(&1, order)))
      end)

    # Most accounts have more purchases than deposits.
    {negative, positive} =
      rows
      |> Enum.map(&parse_amount(text(&1, columns.amount)))
      |> Enum.filter(&match?({:ok, _}, &1))
      |> Enum.split_with(fn {:ok, amount} -> Decimal.negative?(amount) end)

    Map.merge(columns, %{
      date_order: date_order,
      money_in_is_positive: length(negative) >= length(positive)
    })
  end

  @doc """
  Turns rows into transactions. Returns `{transactions, errors}`, where each error
  is `{row_number, message}`.
  """
  def parse(%{rows: rows}, settings) do
    {transactions, errors} =
      rows
      |> Enum.with_index(1)
      |> Enum.split_with(&match?({:ok, _}, parse_row(&1, settings)))

    {Enum.map(transactions, fn row -> elem(parse_row(row, settings), 1) end),
     Enum.map(errors, fn {_, number} = row -> {number, elem(parse_row(row, settings), 1)} end)}
  end

  defp parse_row({row, _number}, settings) do
    with {:ok, date} <- parse_date(text(row, settings.date), settings.date_order),
         {:ok, amount} <- parse_amount(text(row, settings.amount)) do
      {:ok,
       %{
         date: date,
         amount: if(settings.money_in_is_positive, do: Decimal.negate(amount), else: amount),
         name: non_empty(text(row, settings.name)) || "Imported transaction",
         category: non_empty(text(row, settings.category)),
         notes: non_empty(text(row, settings.notes))
       }}
    end
  end

  defp text(_row, nil), do: ""
  defp text(row, column), do: row |> Map.get(column, "") |> String.trim()

  defp non_empty(""), do: nil
  defp non_empty(text), do: text

  # Accountants write negative amounts in parentheses.
  defp parse_amount(text) do
    with {:ok, amount} <-
           text |> String.replace(~r/[()]/, "") |> TransactionEditing.parse_amount() do
      {:ok, if(String.starts_with?(text, "("), do: Decimal.negate(amount), else: amount)}
    end
  end

  defp parse_date(text, order) do
    {_, pattern} = List.keyfind!(@date_orders, order, 0)

    with %{"y" => year, "m" => month, "d" => day} <- Regex.named_captures(pattern, text),
         year = if(String.length(year) == 2, do: "20" <> year, else: year),
         {:ok, date} <-
           Date.new(String.to_integer(year), String.to_integer(month), String.to_integer(day)) do
      {:ok, date}
    else
      _ -> {:error, "“#{text}” isn't a date written as #{order}."}
    end
  end

  def unknown_categories(transactions) do
    known = MapSet.new(Categories.list(), &String.downcase(&1.name))

    transactions
    |> Enum.map(& &1.category)
    |> Enum.reject(&(&1 == nil or String.downcase(&1) in known))
    |> Enum.uniq_by(&String.downcase/1)
  end

  @doc """
  Pairs each transaction with the id of an entry already in the account that has
  the same date, amount and name, or nil. Two identical rows need two entries.
  """
  def match_existing(account_id, transactions) do
    existing =
      """
      select id::text, date, amount, name
      from entries
      where account_id = $1::text::uuid
        and entryable_type = 'Transaction'
        and parent_entry_id is null
        and external_id is null
      order by created_at, id
      """
      |> Repo.rows!([account_id])
      |> Enum.group_by(&identity/1, & &1.id)

    {matched, _} =
      Enum.map_reduce(transactions, existing, fn transaction, existing ->
        case Map.get(existing, identity(transaction), []) do
          [] -> {{transaction, nil}, existing}
          [id | others] -> {{transaction, id}, Map.put(existing, identity(transaction), others)}
        end
      end)

    matched
  end

  defp identity(entry),
    do: {entry.date, entry.amount |> Decimal.normalize() |> Decimal.to_string(), entry.name}

  @doc """
  Adds the new transactions, and copies the category and notes to the ones that
  already exist. Then runs the rules on the new ones. Returns the import's id.
  """
  def import(account_id, transactions) do
    Repo.transact(
      fn ->
        create_categories(unknown_categories(transactions))
        category_ids = Map.new(Categories.list(), &{String.downcase(&1.name), &1.id})

        {existing, new} =
          account_id
          |> match_existing(transactions)
          |> Enum.map(fn {transaction, id} ->
            category_id =
              transaction.category && category_ids[String.downcase(transaction.category)]

            Map.merge(transaction, %{entry_id: id, category_id: category_id})
          end)
          |> Enum.split_with(& &1.entry_id)

        import_id = insert_import(account_id, length(transactions))
        transaction_ids = insert_transactions(account_id, import_id, new)
        update_existing(existing)

        if transaction_ids != [], do: Rules.run(transaction_ids)
        first_date = transactions |> Enum.map(& &1.date) |> Enum.min(Date)
        AccountHistory.changed_on(account_id, first_date)
        AccountHistory.bring_up_to_date(account_id, Today.date())
        {:ok, import_id}
      end,
      timeout: :timer.minutes(2)
    )
  end

  def list_imports do
    Repo.rows!("""
    select i.id::text, i.created_at, a.name as account_name, count(*) as transaction_count
    from imports i
    join accounts a on a.id = i.account_id
    join entries e on e.import_id = i.id and e.parent_entry_id is null
    group by i.id, a.id
    order by i.created_at desc
    """)
  end

  @doc "Deletes the transactions that an import added, and the import."
  def undo(import_id) do
    Repo.transact(
      fn ->
        entries =
          Repo.rows!(
            "select id::text, account_id::text, date from entries where import_id = $1::text::uuid and parent_entry_id is null",
            [import_id]
          )

        entries |> Enum.map(& &1.id) |> TransactionEditing.delete_with_transactions()

        for table <- ["import_rows", "import_mappings"] do
          Repo.query!("delete from #{table} where import_id = $1::text::uuid", [import_id])
        end

        Repo.query!("delete from imports where id = $1::text::uuid", [import_id])

        Enum.each(entries, &AccountHistory.changed_on(&1.account_id, &1.date))
        AccountHistory.bring_all_up_to_date(Today.date())

        {:ok, nil}
      end,
      timeout: :timer.minutes(2)
    )
  end

  defp create_categories(names) do
    for name <- names, do: {:ok, _} = Categories.create(%{"name" => name, "color" => "#737373"})
  end

  defp insert_import(account_id, row_count) do
    [%{id: id}] =
      Repo.rows!(
        """
        insert into imports (family_id, account_id, type, status, rows_count, created_at, updated_at)
        select family_id, id, 'TransactionImport', 'complete', $2, now(), now()
        from accounts where id = $1::text::uuid
        returning id::text
        """,
        [account_id, row_count]
      )

    id
  end

  defp insert_transactions(account_id, import_id, transactions) do
    """
    with new as materialized (
      select gen_random_uuid() as transaction_id, row.*
      from unnest($3::date[], $4::numeric[], $5::text[], $6::text[], $7::text[]::uuid[])
        as row (date, amount, name, notes, category_id)
    ),
    new_transactions as (
      insert into transactions (id, category_id, created_at, updated_at)
      select transaction_id, category_id, now(), now() from new
    )
    insert into entries (
      account_id, import_id, import_locked, entryable_type, entryable_id,
      date, amount, name, notes, currency, created_at, updated_at
    )
    select $1::text::uuid, $2::text::uuid, true, 'Transaction', transaction_id,
           date, amount, name, notes, 'USD', now(), now()
    from new
    returning entryable_id::text as id
    """
    |> Repo.rows!([
      account_id,
      import_id,
      Enum.map(transactions, & &1.date),
      Enum.map(transactions, & &1.amount),
      Enum.map(transactions, & &1.name),
      Enum.map(transactions, & &1.notes),
      Enum.map(transactions, & &1.category_id)
    ])
    |> Enum.map(& &1.id)
  end

  defp update_existing(transactions) do
    ids = Enum.map(transactions, & &1.entry_id)

    Repo.query!(
      """
      update entries e
      set notes = coalesce(new.notes, e.notes), import_locked = true, updated_at = now()
      from unnest($1::text[]::uuid[], $2::text[]) as new (id, notes)
      where e.id = new.id
      """,
      [ids, Enum.map(transactions, & &1.notes)]
    )

    Repo.query!(
      """
      update transactions t
      set category_id = new.category_id, updated_at = now()
      from unnest($1::text[]::uuid[], $2::text[]::uuid[]) as new (entry_id, category_id)
      join entries e on e.id = new.entry_id
      where t.id = e.entryable_id and new.category_id is not null
      """,
      [ids, Enum.map(transactions, & &1.category_id)]
    )
  end
end

NimbleCSV.define(Sure.CsvImport.CommaParser, separator: ",")
NimbleCSV.define(Sure.CsvImport.SemicolonParser, separator: ";")
NimbleCSV.define(Sure.CsvImport.TabParser, separator: "\t")
