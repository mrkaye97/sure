class Rule::ConditionFilter::TransactionType < Rule::ConditionFilter
  def type
    "select"
  end

  def options
    [
      [ "Income", "income" ],
      [ "Expense", "expense" ],
      [ "Transfer", "transfer" ]
    ]
  end

  def operators
    [ [ "Equal to", "=" ] ]
  end

  def prepare(scope)
    scope.with_entry
  end

  def apply(scope, operator, value)
    # Logic matches Transaction::Search#apply_type_filter for consistency
    case value
    when "income"
      scope.where("entries.amount < 0")
           .where.not(kind: Transaction::TRANSFER_KINDS)
    when "expense"
      scope.where("entries.amount >= 0")
           .where.not(kind: Transaction::TRANSFER_KINDS)
    when "transfer"
      scope.where(kind: Transaction::TRANSFER_KINDS)
    else
      scope
    end
  end
end
