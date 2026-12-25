class Rule::Registry::TransactionResource < Rule::Registry
  CONDITION_FILTER_CLASSES = [
    Rule::ConditionFilter::TransactionName,
    Rule::ConditionFilter::TransactionAmount,
    Rule::ConditionFilter::TransactionType,
    Rule::ConditionFilter::TransactionMerchant,
    Rule::ConditionFilter::TransactionCategory,
    Rule::ConditionFilter::TransactionTag,
    Rule::ConditionFilter::TransactionDetails,
    Rule::ConditionFilter::TransactionAdditionalDetail,
    Rule::ConditionFilter::TransactionNotes,
    Rule::ConditionFilter::TransactionAccount
  ].freeze

  ACTION_EXECUTOR_CLASSES = [
    Rule::ActionExecutor::SetTransactionCategory,
    Rule::ActionExecutor::SetTransactionTags,
    Rule::ActionExecutor::SetTransactionMerchant,
    Rule::ActionExecutor::SetTransactionName,
    Rule::ActionExecutor::SetTransactionNotes,
    Rule::ActionExecutor::AppendTransactionNotes,
    Rule::ActionExecutor::SetInvestmentActivityLabel,
    Rule::ActionExecutor::ExcludeTransaction,
    Rule::ActionExecutor::SetAsTransferOrPayment,
    Rule::ActionExecutor::SplitTransaction,
    Rule::ActionExecutor::SendEmailNotification,
    Rule::ActionExecutor::FillSimilarMerchants,
    Rule::ActionExecutor::BayesCategorize
  ].freeze

  def self.condition_filter_keys
    CONDITION_FILTER_CLASSES.map(&:key)
  end

  def self.action_executor_keys
    ACTION_EXECUTOR_CLASSES.map(&:key)
  end

  def resource_scope
    family.transactions.visible.with_entry.merge(Entry.excluding_split_parents).where(entry: { date: rule.effective_date.. })
  end

  def condition_filters
    CONDITION_FILTER_CLASSES.map { |filter_class| filter_class.new(rule) }
  end

  def action_executors
    ACTION_EXECUTOR_CLASSES.map { |executor_class| executor_class.new(rule) }
  end

  # Single lookups build only the class asked for, once per registry: a rule
  # list looks up each condition and action several times.
  def get_filter!(key)
    @filters_by_key ||= {}
    @filters_by_key[key] ||= begin
      filter_class = CONDITION_FILTER_CLASSES.find { |klass| klass.key == key }
      raise UnsupportedConditionError, "Unsupported condition type: #{key}" unless filter_class
      filter_class.new(rule)
    end
  end

  def get_executor!(key)
    @executors_by_key ||= {}
    @executors_by_key[key] ||= begin
      executor_class = ACTION_EXECUTOR_CLASSES.find { |klass| klass.key == key }
      raise UnsupportedActionError, "Unsupported action type: #{key}" unless executor_class
      executor_class.new(rule)
    end
  end
end
