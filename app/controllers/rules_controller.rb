class RulesController < ApplicationController
  include StreamExtensions

  before_action :require_non_guest!, except: %i[index]
  before_action :set_rule, only: [  :edit, :update, :destroy, :apply, :confirm ]

  def index
    @rules = Current.family.rules.includes(:actions, conditions: :sub_conditions).ordered.to_a
    Rule.share_option_lists(@rules)
    @layout = Rule::Layout.new(Current.family, rules: @rules)
    @list_filter = Rule::ListFilter.new(@rules)

    # Fetch recent rule runs with pagination
    recent_runs_scope = RuleRun
                          .joins(:rule)
                          .where(rules: { family_id: Current.family.id })
                          .recent
                          .includes(:rule)

    @pagy, @recent_runs = pagy(recent_runs_scope, limit: safe_per_page, page_param: :runs_page)

    render layout: "settings"
  end

  def new
    @rule = Current.family.rules.build(
      resource_type: params[:resource_type].presence_in(Rule::SUPPORTED_RESOURCE_TYPES) || "transaction",
    )

    prefill_merchant = if params[:merchant_id].present? && UuidFormat.valid?(params[:merchant_id])
      Current.family.available_merchants_for(Current.user).find_by(id: params[:merchant_id])
    end

    if (merchant = prefill_merchant)
      @rule.name = params[:name] if params[:name].present?
      @rule.conditions.build(
        condition_type: "transaction_merchant",
        operator: "=",
        value: merchant.id
      )
    elsif params[:name].present?
      @rule.name = params[:name]
      @rule.conditions.build(
        condition_type: "transaction_name",
        operator: "like",
        value: params[:name]
      )
    end

    if params[:action_type].in?(Rule::Action::SUPPORTED_ACTION_TYPES) && params[:action_value].present?
      @rule.actions.build(
        action_type: params[:action_type],
        value: params[:action_value]
      )
    end
  end

  def create
    @rule = Current.family.rules.build(rule_params)

    if save_rule
      redirect_to confirm_rule_path(@rule, reload_on_close: true)
    else
      render_invalid_rule :new
    end
  end

  def apply
    @rule.update!(active: true)

    # The rule stayed off, so running it now would only repeat the slow query.
    if @rule.notification_baseline_timed_out?
      redirect_back_or_to rules_path, alert: "This rule is still off. Checking which transactions it already matches took too long, and without that check it would email all of them. Simplify its conditions, then turn it on again."
      return
    end

    @rule.apply_later(ignore_attribute_locks: true)
    redirect_back_or_to rules_path, notice: "#{@rule.resource_type.humanize} rule activated"
  end

  def confirm
    @active_rules_above_count = @rule.active_rules_above.count
  end

  def edit
  end

  def update
    @rule.assign_attributes(rule_params)

    if save_rule
      flash_message = if @rule.notification_baseline_timed_out?
        { alert: "This rule is still off. Checking which transactions it already matches took too long, and without that check it would email all of them. Simplify its conditions, then turn it on again." }
      else
        { notice: "Rule updated" }
      end

      respond_to do |format|
        format.html { redirect_back_or_to rules_path, **flash_message }
        format.turbo_stream { stream_redirect_back_or_to rules_path, **flash_message }
      end
    else
      render_invalid_rule :edit
    end
  end

  def destroy
    @rule.destroy
    redirect_to rules_path, notice: "Rule deleted"
  end

  # Orders the top-level items: groups and rules without a group. The rules
  # inside a group are ordered by RuleGroupsController#reorder.
  def reorder
    Rule::Layout.new(Current.family).reorder!(params.require(:items))
    head :no_content
  rescue ArgumentError
    head :unprocessable_entity
  end

  # Groups go too: without their rules they would be empty folders.
  def destroy_all
    Rule.transaction do
      Current.family.rules.destroy_all
      Current.family.rule_groups.destroy_all
    end
    redirect_to rules_path, notice: "All rules deleted"
  end

  def confirm_all
    @rules = Current.family.rules
    @total_affected_count = Rule.total_affected_resource_count(@rules)
  end

  def apply_all
    ApplyAllRulesJob.perform_later(Current.family)
    redirect_back_or_to rules_path, notice: "All rules have been queued for execution"
  end

  private
    # A group typed into the form may be created by another request at the
    # same moment; the save then rolls back, and saving again finds it.
    def save_rule
      @rule.save
    rescue ActiveRecord::RecordNotUnique
      raise unless @rule.rule_group&.new_record?

      @rule.save
    end

    def render_invalid_rule(template)
      # A native select cannot preserve an invalid option on resubmission. An
      # action marked for destruction is not validated, but is still rendered.
      invalid_selector = @rule.errors[:resource_type].any? ||
        @rule.actions.any? { |action| action.errors[:action_type].any? || !action.action_type.in?(Rule::Action::SUPPORTED_ACTION_TYPES) } ||
        @rule.conditions.any? { |condition| invalid_condition_selector?(condition) }

      if invalid_selector
        render plain: @rule.errors.full_messages.to_sentence, status: :unprocessable_entity
        return
      end

      render template, status: :unprocessable_entity
    end

    def invalid_condition_selector?(condition)
      condition.errors[:condition_type].any? || condition.errors[:operator].any? ||
        condition.sub_conditions.any? { |sub_condition| invalid_condition_selector?(sub_condition) }
    end

    def set_rule
      @rule = Current.family.rules.find(params[:id])
    end

    def rule_params
      params.require(:rule).permit(
        :resource_type, :effective_date, :active, :name, :stop_processing, :apply_immediately,
        :rule_group_id, :new_rule_group_name,
        conditions_attributes: [
          :id, :condition_type, :operator, :value, :_destroy,
          sub_conditions_attributes: [ :id, :condition_type, :operator, :value, :_destroy ]
        ],
        actions_attributes: [
          :id, :action_type, :value, :_destroy, { value: [] },
          split_rows: [ :type, :name, :share, :category_id, :merchant_id, tag_ids: [] ]
        ]
      )
    end
end
