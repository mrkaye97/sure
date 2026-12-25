--
-- PostgreSQL database dump
--


-- Dumped from database version 18.7 (Debian 18.7-1.pgdg13+5)
-- Dumped by pg_dump version 18.7 (Debian 18.7-1.pgdg13+5)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
--



--
--



--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: account_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.account_status AS ENUM (
    'ok',
    'syncing',
    'error'
);


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: account_providers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.account_providers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    provider_id uuid NOT NULL,
    provider_type character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_providers_count integer DEFAULT 0 NOT NULL,
    accountable_id uuid,
    accountable_type character varying,
    balance numeric(19,4),
    cash_balance numeric(19,4) DEFAULT 0.0,
    classification character varying GENERATED ALWAYS AS (
CASE
    WHEN ((accountable_type)::text = ANY (ARRAY[('Loan'::character varying)::text, ('CreditCard'::character varying)::text, ('OtherLiability'::character varying)::text])) THEN 'liability'::text
    ELSE 'asset'::text
END) STORED,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying,
    disabled_at timestamp(6) without time zone,
    enable_category_matcher boolean DEFAULT true NOT NULL,
    exclude_from_reports boolean DEFAULT false NOT NULL,
    family_id uuid NOT NULL,
    import_id uuid,
    institution_domain character varying,
    institution_name character varying,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    name character varying,
    notes text,
    owner_id uuid,
    plaid_account_id uuid,
    status character varying DEFAULT 'active'::character varying,
    subtype character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    cost_basis_method character varying DEFAULT 'average'::character varying NOT NULL,
    logo_selection character varying DEFAULT 'automatic'::character varying NOT NULL,
    CONSTRAINT accounts_cost_basis_method_known CHECK (((cost_basis_method)::text = ANY (ARRAY[('average'::character varying)::text, ('fifo'::character varying)::text])))
);


--
-- Name: active_storage_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_attachments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    blob_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    name character varying NOT NULL,
    record_id uuid NOT NULL,
    record_type character varying NOT NULL
);


--
-- Name: active_storage_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_blobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    byte_size bigint NOT NULL,
    checksum character varying,
    content_type character varying,
    created_at timestamp(6) without time zone NOT NULL,
    filename character varying NOT NULL,
    key character varying NOT NULL,
    metadata text,
    service_name character varying NOT NULL
);


--
-- Name: active_storage_variant_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_variant_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    blob_id uuid NOT NULL,
    variation_digest character varying NOT NULL
);


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: balances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.balances (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    balance numeric(19,4) NOT NULL,
    cash_adjustments numeric(19,4) DEFAULT 0.0 NOT NULL,
    cash_balance numeric(19,4) DEFAULT 0.0,
    cash_inflows numeric(19,4) DEFAULT 0.0 NOT NULL,
    cash_outflows numeric(19,4) DEFAULT 0.0 NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying DEFAULT 'USD'::character varying NOT NULL,
    date date NOT NULL,
    end_balance numeric(19,4) GENERATED ALWAYS AS ((((start_cash_balance + ((cash_inflows - cash_outflows) * (flows_factor)::numeric)) + cash_adjustments) + (((start_non_cash_balance + ((non_cash_inflows - non_cash_outflows) * (flows_factor)::numeric)) + net_market_flows) + non_cash_adjustments))) STORED,
    end_cash_balance numeric(19,4) GENERATED ALWAYS AS (((start_cash_balance + ((cash_inflows - cash_outflows) * (flows_factor)::numeric)) + cash_adjustments)) STORED,
    end_non_cash_balance numeric(19,4) GENERATED ALWAYS AS ((((start_non_cash_balance + ((non_cash_inflows - non_cash_outflows) * (flows_factor)::numeric)) + net_market_flows) + non_cash_adjustments)) STORED,
    flows_factor integer DEFAULT 1 NOT NULL,
    net_market_flows numeric(19,4) DEFAULT 0.0 NOT NULL,
    non_cash_adjustments numeric(19,4) DEFAULT 0.0 NOT NULL,
    non_cash_inflows numeric(19,4) DEFAULT 0.0 NOT NULL,
    non_cash_outflows numeric(19,4) DEFAULT 0.0 NOT NULL,
    start_balance numeric(19,4) GENERATED ALWAYS AS ((start_cash_balance + start_non_cash_balance)) STORED,
    start_cash_balance numeric(19,4) DEFAULT 0.0 NOT NULL,
    start_non_cash_balance numeric(19,4) DEFAULT 0.0 NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: budget_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.budget_categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    budget_id uuid NOT NULL,
    budgeted_spending numeric(19,4) NOT NULL,
    category_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    rolled_over_amount numeric(19,4) DEFAULT 0.0 NOT NULL,
    rollover_enabled boolean DEFAULT false NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT chk_budget_categories_rolled_over_amount_non_negative CHECK ((rolled_over_amount >= (0)::numeric))
);


--
-- Name: budgets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.budgets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    budgeted_spending numeric(19,4),
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    end_date date NOT NULL,
    expected_income numeric(19,4),
    family_id uuid NOT NULL,
    start_date date NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    classification_unused character varying DEFAULT 'expense'::character varying NOT NULL,
    color character varying DEFAULT '#6172F3'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    family_id uuid NOT NULL,
    last_used_at timestamp(6) without time zone,
    lucide_icon character varying DEFAULT 'shapes'::character varying NOT NULL,
    name character varying NOT NULL,
    parent_id uuid,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: credit_cards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.credit_cards (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    annual_fee numeric(10,2),
    apr numeric(10,2),
    available_credit numeric(10,2),
    created_at timestamp(6) without time zone NOT NULL,
    due_day integer,
    expiration_date date,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    minimum_payment numeric(10,2),
    statement_close_day integer,
    subtype character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    day_count_convention character varying DEFAULT 'actual_365'::character varying NOT NULL,
    credit_limit numeric(10,2),
    due_days_after_close integer,
    minimum_payment_percent numeric(5,2),
    minimum_payment_floor numeric(10,2),
    intro_apr_expires_on date,
    after_intro_apr numeric(10,2),
    CONSTRAINT chk_credit_cards_day_count_convention CHECK (((day_count_convention)::text = ANY (ARRAY[('actual_365'::character varying)::text, ('actual_360'::character varying)::text]))),
    CONSTRAINT chk_credit_cards_due_day CHECK (((due_day >= 1) AND (due_day <= 31))),
    CONSTRAINT chk_credit_cards_due_days_after_close CHECK (((due_days_after_close >= 1) AND (due_days_after_close <= 60))),
    CONSTRAINT chk_credit_cards_minimum_payment_percent CHECK (((minimum_payment_percent >= (0)::numeric) AND (minimum_payment_percent <= (100)::numeric))),
    CONSTRAINT chk_credit_cards_statement_close_day CHECK (((statement_close_day >= 1) AND (statement_close_day <= 31)))
);


--
-- Name: data_enrichments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.data_enrichments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    attribute_name character varying,
    created_at timestamp(6) without time zone NOT NULL,
    enrichable_id uuid NOT NULL,
    enrichable_type character varying NOT NULL,
    metadata jsonb,
    source character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    value jsonb
);


--
-- Name: debug_log_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.debug_log_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid,
    account_provider_id uuid,
    category character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    family_id uuid,
    level character varying NOT NULL,
    message text NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    provider_key character varying,
    source character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    user_id uuid,
    CONSTRAINT chk_debug_log_entries_level CHECK (((level)::text = ANY (ARRAY[('debug'::character varying)::text, ('info'::character varying)::text, ('warn'::character varying)::text, ('error'::character varying)::text])))
);


--
-- Name: depositories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.depositories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    subtype character varying,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    amount numeric(19,4) NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying,
    date date,
    entryable_id uuid,
    entryable_type character varying,
    excluded boolean DEFAULT false NOT NULL,
    external_id character varying,
    idempotency_key character varying,
    import_id uuid,
    import_locked boolean DEFAULT false NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    name character varying NOT NULL,
    notes text,
    parent_entry_id uuid,
    plaid_id character varying,
    source character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    user_modified boolean DEFAULT false NOT NULL,
    reconciled_status character varying DEFAULT 'unreconciled'::character varying NOT NULL,
    reconciled_by_import_id uuid,
    CONSTRAINT chk_entries_reconciled_status CHECK (((reconciled_status)::text = ANY (ARRAY[('unreconciled'::character varying)::text, ('cleared'::character varying)::text, ('reconciled'::character varying)::text])))
);


--
-- Name: families; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.families (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    auto_generate_transaction_names boolean DEFAULT false NOT NULL,
    auto_match_transfers_disabled boolean DEFAULT false NOT NULL,
    auto_sync_on_login boolean DEFAULT true NOT NULL,
    bayes_settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    categories_locked boolean DEFAULT false NOT NULL,
    country character varying DEFAULT 'US'::character varying,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying DEFAULT 'USD'::character varying,
    data_enrichment_enabled boolean DEFAULT false,
    date_format character varying DEFAULT '%m-%d-%Y'::character varying,
    early_access boolean DEFAULT false,
    investment_contributions_as_spending boolean DEFAULT true NOT NULL,
    last_sync_all_attempted_at timestamp(6) without time zone,
    latest_sync_activity_at timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP,
    latest_sync_completed_at timestamp(6) without time zone DEFAULT CURRENT_TIMESTAMP,
    moniker character varying DEFAULT 'Family'::character varying NOT NULL,
    month_start_day integer DEFAULT 1 NOT NULL,
    name character varying,
    recurring_transactions_disabled boolean DEFAULT false NOT NULL,
    timezone character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    manual_reconciliation boolean DEFAULT false NOT NULL,
    CONSTRAINT month_start_day_range CHECK (((month_start_day >= 1) AND (month_start_day <= 28)))
);


--
-- Name: family_merchant_associations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.family_merchant_associations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    family_id uuid NOT NULL,
    merchant_id uuid NOT NULL,
    unlinked_at timestamp(6) without time zone,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: holding_lot_disposals; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holding_lot_disposals (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    sale_entry_id uuid NOT NULL,
    lot_source_entry_id uuid,
    qty numeric(34,18) NOT NULL,
    unit_cost numeric(25,10),
    currency character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT holding_lot_disposals_qty_positive CHECK ((qty > (0)::numeric))
);


--
-- Name: holding_lots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holding_lots (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    security_id uuid NOT NULL,
    source_entry_id uuid,
    origin_security_id uuid,
    acquired_on date,
    qty numeric(34,18) NOT NULL,
    unit_cost numeric(25,10),
    currency character varying NOT NULL,
    clamped boolean DEFAULT false NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    manual_total_cost numeric(19,4),
    CONSTRAINT holding_lots_manual_total_cost_non_negative CHECK ((manual_total_cost >= (0)::numeric)),
    CONSTRAINT holding_lots_qty_non_negative CHECK ((qty >= (0)::numeric))
);


--
-- Name: holdings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holdings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    account_provider_id uuid,
    amount numeric(19,4) NOT NULL,
    cost_basis numeric(19,4),
    cost_basis_locked boolean DEFAULT false NOT NULL,
    cost_basis_source character varying,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    date date NOT NULL,
    external_id character varying,
    price numeric(19,4) NOT NULL,
    provider_security_id uuid,
    qty numeric(34,18) NOT NULL,
    security_id uuid NOT NULL,
    security_locked boolean DEFAULT false NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    cost_basis_carried boolean DEFAULT false NOT NULL,
    cost_basis_locked_qty numeric(34,18),
    cost_basis_locked_unit_cost numeric(19,4),
    cost_basis_locked_at timestamp(6) without time zone
);


--
-- Name: import_mappings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.import_mappings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    create_when_empty boolean DEFAULT true,
    created_at timestamp(6) without time zone NOT NULL,
    import_id uuid NOT NULL,
    key character varying,
    mappable_id uuid,
    mappable_type character varying,
    type character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    value character varying
);


--
-- Name: import_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.import_rows (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account character varying,
    amount character varying,
    category character varying,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying,
    date character varying,
    entity_type character varying,
    exchange_operating_mic character varying,
    import_id uuid NOT NULL,
    name character varying,
    notes text,
    price character varying,
    qty character varying,
    source_row_number integer NOT NULL,
    ticker character varying,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT chk_import_rows_source_row_number_positive CHECK ((source_row_number > 0))
);


--
-- Name: imports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.imports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_col_label character varying,
    account_id uuid,
    amount_col_label character varying,
    amount_type_identifier_value character varying,
    amount_type_inflow_value character varying,
    amount_type_strategy character varying DEFAULT 'signed_amount'::character varying,
    category_col_label character varying,
    col_sep character varying DEFAULT ','::character varying,
    column_mappings jsonb,
    created_at timestamp(6) without time zone NOT NULL,
    currency_col_label character varying,
    date_col_label character varying,
    date_format character varying DEFAULT '%m/%d/%Y'::character varying,
    entity_type_col_label character varying,
    error character varying,
    exchange_operating_mic_col_label character varying,
    family_id uuid NOT NULL,
    name_col_label character varying,
    normalized_csv_str character varying,
    notes_col_label character varying,
    number_format character varying,
    price_col_label character varying,
    qty_col_label character varying,
    raw_file_str character varying,
    rows_count integer DEFAULT 0 NOT NULL,
    rows_to_skip integer DEFAULT 0 NOT NULL,
    signage_convention character varying DEFAULT 'inflows_positive'::character varying,
    status character varying,
    ticker_col_label character varying,
    type character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    reread_token character varying,
    claim character varying
);


--
-- Name: investments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.investments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    subtype character varying,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: merchants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    color character varying,
    created_at timestamp(6) without time zone NOT NULL,
    family_id uuid,
    logo_url character varying,
    name character varying NOT NULL,
    provider_merchant_id character varying,
    source character varying,
    type character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    website_url character varying
);


--
-- Name: notification_deliveries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notification_deliveries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    rule_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: page_cache_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.page_cache_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    family_id uuid NOT NULL,
    page_key character varying NOT NULL,
    bytes integer NOT NULL,
    last_used_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: plaid_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plaid_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    available_balance numeric(19,4),
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    current_balance numeric(19,4),
    mask character varying,
    name character varying NOT NULL,
    plaid_id character varying NOT NULL,
    plaid_item_id uuid NOT NULL,
    plaid_subtype character varying,
    plaid_type character varying NOT NULL,
    raw_holdings_payload jsonb DEFAULT '{}'::jsonb,
    raw_liabilities_payload jsonb DEFAULT '{}'::jsonb,
    raw_payload jsonb DEFAULT '{}'::jsonb,
    raw_transactions_payload jsonb DEFAULT '{}'::jsonb,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: plaid_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plaid_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    access_token character varying,
    available_products character varying[] DEFAULT '{}'::character varying[],
    billed_products character varying[] DEFAULT '{}'::character varying[],
    created_at timestamp(6) without time zone NOT NULL,
    family_id uuid NOT NULL,
    institution_color character varying,
    institution_id character varying,
    institution_url character varying,
    name character varying,
    next_cursor character varying,
    owner_id uuid,
    plaid_id character varying NOT NULL,
    plaid_region character varying DEFAULT 'us'::character varying NOT NULL,
    raw_institution_payload jsonb DEFAULT '{}'::jsonb,
    raw_payload jsonb DEFAULT '{}'::jsonb,
    scheduled_for_deletion boolean DEFAULT false,
    status character varying DEFAULT 'good'::character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: recurrence_rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurrence_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    day_of_month integer,
    frequency character varying NOT NULL,
    "interval" integer DEFAULT 1 NOT NULL,
    month_of_year integer,
    "position" integer DEFAULT 0 NOT NULL,
    recurring_transaction_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    weekday integer,
    weekday_ordinal integer,
    CONSTRAINT chk_recurrence_rules_day_of_month_range CHECK (((day_of_month IS NULL) OR ((day_of_month >= '-1'::integer) AND (day_of_month <= 31) AND (day_of_month <> 0)))),
    CONSTRAINT chk_recurrence_rules_frequency CHECK (((frequency)::text = ANY (ARRAY[('weekly'::character varying)::text, ('monthly'::character varying)::text, ('yearly'::character varying)::text]))),
    CONSTRAINT chk_recurrence_rules_interval_positive CHECK (("interval" > 0)),
    CONSTRAINT chk_recurrence_rules_month_of_year_range CHECK (((month_of_year IS NULL) OR ((month_of_year >= 1) AND (month_of_year <= 12)))),
    CONSTRAINT chk_recurrence_rules_ordinal_requires_weekday CHECK (((weekday_ordinal IS NULL) OR (weekday IS NOT NULL))),
    CONSTRAINT chk_recurrence_rules_single_day_spec CHECK ((NOT ((day_of_month IS NOT NULL) AND (weekday IS NOT NULL)))),
    CONSTRAINT chk_recurrence_rules_weekday_ordinal_range CHECK (((weekday_ordinal IS NULL) OR ((weekday_ordinal >= '-1'::integer) AND (weekday_ordinal <= 5) AND (weekday_ordinal <> 0)))),
    CONSTRAINT chk_recurrence_rules_weekday_range CHECK (((weekday IS NULL) OR ((weekday >= 0) AND (weekday <= 6))))
);


--
-- Name: recurring_allocations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurring_allocations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    allocated_amount numeric(19,4) NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    entry_id uuid,
    match_confidence numeric(5,4),
    match_signals jsonb DEFAULT '{}'::jsonb NOT NULL,
    paid_on date,
    recurring_occurrence_id uuid NOT NULL,
    source character varying NOT NULL,
    source_amount numeric(19,4),
    source_currency character varying,
    state character varying DEFAULT 'confirmed'::character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT chk_recurring_allocations_amount_positive CHECK ((allocated_amount > (0)::numeric)),
    CONSTRAINT chk_recurring_allocations_source CHECK (((source)::text = ANY (ARRAY[('auto_matched'::character varying)::text, ('user_confirmed'::character varying)::text, ('user_created'::character varying)::text]))),
    CONSTRAINT chk_recurring_allocations_state CHECK (((state)::text = ANY (ARRAY[('suggested'::character varying)::text, ('confirmed'::character varying)::text])))
);


--
-- Name: recurring_match_rejections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurring_match_rejections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    entry_id uuid NOT NULL,
    recurring_transaction_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: recurring_occurrences; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurring_occurrences (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    closed_at timestamp(6) without time zone,
    closed_source character varying,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    due_on date NOT NULL,
    expected_amount numeric(19,4),
    family_id uuid NOT NULL,
    notes text,
    original_due_on date NOT NULL,
    recurring_transaction_id uuid NOT NULL,
    snoozed_until date,
    status character varying DEFAULT 'scheduled'::character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT chk_recurring_occurrences_closed_source CHECK (((closed_source IS NULL) OR ((closed_source)::text = ANY (ARRAY[('auto'::character varying)::text, ('user'::character varying)::text])))),
    CONSTRAINT chk_recurring_occurrences_closed_state CHECK ((((status)::text = 'scheduled'::text) = (closed_at IS NULL))),
    CONSTRAINT chk_recurring_occurrences_status CHECK (((status)::text = ANY (ARRAY[('scheduled'::character varying)::text, ('paid'::character varying)::text, ('skipped'::character varying)::text, ('missed'::character varying)::text])))
);


--
-- Name: recurring_price_changes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurring_price_changes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    effective_on date NOT NULL,
    entry_id uuid,
    new_amount numeric(19,4) NOT NULL,
    previous_amount numeric(19,4) NOT NULL,
    recurring_transaction_id uuid NOT NULL,
    source character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: recurring_transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.recurring_transactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid,
    amount numeric(19,4) NOT NULL,
    amount_strategy character varying DEFAULT 'fixed'::character varying NOT NULL,
    amount_tolerance_pct numeric(5,2) DEFAULT 7.5 NOT NULL,
    anchor_date date,
    autopay boolean DEFAULT false NOT NULL,
    bill_type character varying DEFAULT 'bill'::character varying NOT NULL,
    cancelled_on date,
    category_id uuid,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying NOT NULL,
    dedup_scope character varying DEFAULT ''::character varying NOT NULL,
    destination_account_id uuid,
    end_after_count integer,
    end_mode character varying DEFAULT 'never'::character varying NOT NULL,
    end_on date,
    expected_amount_avg numeric(19,4),
    expected_amount_max numeric(19,4),
    expected_amount_min numeric(19,4),
    expected_day_of_month integer NOT NULL,
    family_id uuid NOT NULL,
    holiday_calendar character varying,
    last_occurrence_date date NOT NULL,
    manual boolean DEFAULT false NOT NULL,
    match_days_early integer DEFAULT 2 NOT NULL,
    match_days_late integer DEFAULT 7 NOT NULL,
    matcher_hints jsonb DEFAULT '{}'::jsonb NOT NULL,
    merchant_id uuid,
    name character varying,
    next_expected_date date NOT NULL,
    notes text,
    notify_days_before integer,
    occurrence_count integer DEFAULT 0 NOT NULL,
    overdue_grace_days integer,
    payment_url character varying,
    renews_on date,
    replaced_by_id uuid,
    status character varying DEFAULT 'active'::character varying NOT NULL,
    trial_ends_on date,
    upcoming_window_days integer,
    updated_at timestamp(6) without time zone NOT NULL,
    weekend_adjust character varying DEFAULT 'none'::character varying NOT NULL,
    declared_on date,
    CONSTRAINT chk_recurring_txns_transfer_distinct_accounts CHECK (((destination_account_id IS NULL) OR (destination_account_id <> account_id))),
    CONSTRAINT chk_recurring_txns_transfer_requires_source CHECK (((destination_account_id IS NULL) OR (account_id IS NOT NULL)))
);


--
-- Name: rejected_transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rejected_transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    inflow_transaction_id uuid NOT NULL,
    outflow_transaction_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: retirement_plan_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plan_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    retirement_plan_id uuid NOT NULL,
    account_id uuid NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: retirement_plan_streams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plan_streams (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    retirement_plan_id uuid NOT NULL,
    kind character varying NOT NULL,
    name character varying NOT NULL,
    annual_amount numeric(19,4) NOT NULL,
    currency character varying NOT NULL,
    start_year integer,
    end_year integer,
    indexed boolean DEFAULT true NOT NULL,
    valued_on date NOT NULL,
    source character varying DEFAULT 'manual'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT chk_retirement_plan_streams_amount CHECK ((annual_amount > (0)::numeric)),
    CONSTRAINT chk_retirement_plan_streams_kind CHECK (((kind)::text = ANY (ARRAY[('expense'::character varying)::text, ('income'::character varying)::text, ('one_off'::character varying)::text]))),
    CONSTRAINT chk_retirement_plan_streams_source CHECK (((source)::text = ANY (ARRAY[('seeded_living_costs'::character varying)::text, ('manual'::character varying)::text]))),
    CONSTRAINT chk_retirement_plan_streams_years CHECK (((end_year IS NULL) OR (start_year IS NULL) OR (end_year >= start_year)))
);


--
-- Name: retirement_plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plans (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    safe_withdrawal_rate numeric(5,4) DEFAULT 0.04 NOT NULL,
    expected_annual_return numeric(6,4) DEFAULT 0.05 NOT NULL,
    savings_rate numeric(5,4),
    retirement_date date,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    birth_year integer,
    end_age integer DEFAULT 90 NOT NULL,
    inflation_rate numeric(6,4) DEFAULT 0.03 NOT NULL,
    mode character varying DEFAULT 'traditional'::character varying NOT NULL,
    streams_seeded_on date,
    return_volatility numeric(5,4) DEFAULT 0.12 NOT NULL,
    success_target numeric(5,4) DEFAULT 0.9 NOT NULL,
    CONSTRAINT chk_retirement_plans_birth_year CHECK (((birth_year IS NULL) OR ((birth_year >= 1900) AND (birth_year <= 2100)))),
    CONSTRAINT chk_retirement_plans_end_age CHECK (((end_age >= 50) AND (end_age <= 120))),
    CONSTRAINT chk_retirement_plans_expected_annual_return CHECK (((expected_annual_return > ('-1'::integer)::numeric) AND (expected_annual_return <= (1)::numeric))),
    CONSTRAINT chk_retirement_plans_inflation_rate CHECK (((inflation_rate > ('-1'::integer)::numeric) AND (inflation_rate <= (1)::numeric))),
    CONSTRAINT chk_retirement_plans_mode CHECK (((mode)::text = ANY (ARRAY[('traditional'::character varying)::text, ('fire'::character varying)::text]))),
    CONSTRAINT chk_retirement_plans_return_volatility CHECK (((return_volatility >= (0)::numeric) AND (return_volatility <= (1)::numeric))),
    CONSTRAINT chk_retirement_plans_safe_withdrawal_rate CHECK (((safe_withdrawal_rate > (0)::numeric) AND (safe_withdrawal_rate <= (1)::numeric))),
    CONSTRAINT chk_retirement_plans_savings_rate CHECK (((savings_rate IS NULL) OR ((savings_rate >= (0)::numeric) AND (savings_rate <= (1)::numeric)))),
    CONSTRAINT chk_retirement_plans_success_target CHECK (((success_target > (0)::numeric) AND (success_target <= (1)::numeric)))
);


--
-- Name: rule_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_actions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    action_type character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    rule_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    value character varying
);


--
-- Name: rule_conditions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_conditions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    condition_type character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    operator character varying NOT NULL,
    parent_id uuid,
    rule_id uuid,
    updated_at timestamp(6) without time zone NOT NULL,
    value character varying
);


--
-- Name: rule_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_groups (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    family_id uuid NOT NULL,
    name character varying NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: rule_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    error_message text,
    executed_at timestamp(6) without time zone NOT NULL,
    execution_type character varying NOT NULL,
    rule_id uuid NOT NULL,
    rule_name character varying,
    status character varying NOT NULL,
    transactions_modified integer DEFAULT 0 NOT NULL,
    transactions_processed integer DEFAULT 0 NOT NULL,
    transactions_queued integer DEFAULT 0 NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    active boolean DEFAULT false NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    effective_date date,
    family_id uuid NOT NULL,
    name character varying,
    "position" integer DEFAULT 0 NOT NULL,
    resource_type character varying NOT NULL,
    stop_processing boolean DEFAULT false NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    rule_group_id uuid,
    apply_immediately boolean DEFAULT false NOT NULL
);


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: securities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.securities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    asset_class character varying,
    asset_sub_class character varying,
    classification_locked boolean DEFAULT false NOT NULL,
    classification_source character varying,
    country_code character varying,
    created_at timestamp(6) without time zone NOT NULL,
    exchange_acronym character varying,
    exchange_mic character varying,
    exchange_operating_mic character varying,
    failed_fetch_at timestamp(6) without time zone,
    failed_fetch_count integer DEFAULT 0 NOT NULL,
    first_provider_price_on date,
    industry character varying,
    kind character varying DEFAULT 'standard'::character varying NOT NULL,
    last_health_check_at timestamp(6) without time zone,
    logo_url character varying,
    name character varying,
    offline boolean DEFAULT false NOT NULL,
    offline_reason character varying,
    price_provider character varying,
    region character varying,
    sector character varying,
    ticker character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    website_url character varying,
    constituents_fetched_at timestamp(6) without time zone,
    classification_fetched_at timestamp(6) without time zone,
    classification_fetched_from character varying,
    constituents_fetched_from character varying,
    first_provider_price_source character varying,
    constituents_replaced_at timestamp(6) without time zone,
    country_source character varying,
    CONSTRAINT chk_securities_asset_class CHECK (((asset_class)::text = ANY (ARRAY[('alternative_investment'::character varying)::text, ('commodity'::character varying)::text, ('equity'::character varying)::text, ('fixed_income'::character varying)::text, ('liquidity'::character varying)::text, ('real_estate'::character varying)::text]))),
    CONSTRAINT chk_securities_asset_sub_class CHECK (((asset_sub_class)::text = ANY (ARRAY[('bond'::character varying)::text, ('cash'::character varying)::text, ('collectible'::character varying)::text, ('commodity'::character varying)::text, ('cryptocurrency'::character varying)::text, ('etf'::character varying)::text, ('loan'::character varying)::text, ('mutual_fund'::character varying)::text, ('precious_metal'::character varying)::text, ('private_equity'::character varying)::text, ('real_estate'::character varying)::text, ('stock'::character varying)::text]))),
    CONSTRAINT chk_securities_classification_source CHECK (((classification_source)::text = ANY (ARRAY[('provider'::character varying)::text, ('manual'::character varying)::text, ('default'::character varying)::text]))),
    CONSTRAINT chk_securities_country_source CHECK (((country_source)::text = ANY (ARRAY[('user_hint'::character varying)::text, ('provider'::character varying)::text]))),
    CONSTRAINT chk_securities_kind CHECK (((kind)::text = ANY (ARRAY[('standard'::character varying)::text, ('cash'::character varying)::text])))
);


--
-- Name: security_audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    event_type character varying NOT NULL,
    ip_address text,
    user_agent text,
    user_email text,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: security_constituents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_constituents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    security_id uuid NOT NULL,
    ticker character varying NOT NULL,
    name character varying,
    weight numeric(9,6),
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    exchange character varying,
    CONSTRAINT chk_security_constituents_weight_nonnegative CHECK (((weight IS NULL) OR ((weight >= (0)::numeric) AND (weight <> 'NaN'::numeric))))
);


--
-- Name: security_prices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_prices (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying DEFAULT 'USD'::character varying NOT NULL,
    date date NOT NULL,
    price numeric(19,4) NOT NULL,
    provisional boolean DEFAULT false NOT NULL,
    security_id uuid,
    updated_at timestamp(6) without time zone NOT NULL,
    carried_forward boolean DEFAULT false NOT NULL
);


--
-- Name: security_splits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_splits (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    denominator integer NOT NULL,
    ex_date date NOT NULL,
    numerator integer NOT NULL,
    security_id uuid NOT NULL,
    source character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT security_splits_not_one_to_one CHECK ((numerator <> denominator)),
    CONSTRAINT security_splits_positive_terms CHECK (((numerator > 0) AND (denominator > 0)))
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    data jsonb DEFAULT '{}'::jsonb,
    ip_address character varying,
    ip_address_digest character varying,
    prev_transaction_page_params jsonb DEFAULT '{}'::jsonb,
    subscribed_at timestamp(6) without time zone,
    updated_at timestamp(6) without time zone NOT NULL,
    user_agent character varying,
    user_id uuid NOT NULL
);


--
-- Name: settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.settings (
    id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    value text,
    var character varying NOT NULL
);


--
-- Name: settings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: settings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.settings_id_seq OWNED BY public.settings.id;


--
-- Name: sync_schedules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sync_schedules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    syncable_type character varying NOT NULL,
    syncable_id uuid NOT NULL,
    interval_minutes integer NOT NULL,
    next_run_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: syncs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.syncs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cancel_requested_at timestamp(6) without time zone,
    completed_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    data jsonb,
    error character varying,
    failed_at timestamp(6) without time zone,
    parent_id uuid,
    pending_at timestamp(6) without time zone,
    status character varying DEFAULT 'pending'::character varying,
    sync_stats text,
    syncable_id uuid NOT NULL,
    syncable_type character varying NOT NULL,
    syncing_at timestamp(6) without time zone,
    updated_at timestamp(6) without time zone NOT NULL,
    window_end_date date,
    window_start_date date,
    full_resync_requested boolean DEFAULT false NOT NULL,
    last_attempted_at timestamp(6) without time zone
);


--
-- Name: trades; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.trades (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    currency character varying,
    extra jsonb DEFAULT '{}'::jsonb NOT NULL,
    fee numeric(19,4) DEFAULT 0.0 NOT NULL,
    investment_activity_label character varying,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    price numeric(19,10),
    qty numeric(34,18),
    security_id uuid NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    lot_source_entry_id uuid
);


--
-- Name: transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    category_id uuid,
    created_at timestamp(6) without time zone NOT NULL,
    external_id character varying,
    extra jsonb DEFAULT '{}'::jsonb NOT NULL,
    investment_activity_label character varying,
    kind character varying DEFAULT 'standard'::character varying NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    merchant_id uuid,
    transfer_id uuid,
    updated_at timestamp(6) without time zone NOT NULL,
    provider_entry_reference character varying
);


--
-- Name: transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    amount numeric(19,4) DEFAULT 0.0 NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    inflow_transaction_id uuid NOT NULL,
    notes text,
    outflow_transaction_id uuid NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT check_transfer_amount_non_negative CHECK ((amount >= (0)::numeric))
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    default_account_id uuid,
    default_account_order character varying DEFAULT 'name_asc'::character varying,
    default_period character varying DEFAULT 'last_30_days'::character varying NOT NULL,
    email character varying,
    family_id uuid NOT NULL,
    first_name character varying,
    last_login_at timestamp(6) without time zone,
    last_name character varying,
    password_digest character varying,
    preferences jsonb DEFAULT '{}'::jsonb NOT NULL,
    role character varying DEFAULT 'member'::character varying NOT NULL,
    rule_prompt_dismissed_at timestamp(6) without time zone,
    rule_prompts_disabled boolean DEFAULT false,
    sessions_count integer DEFAULT 0 NOT NULL,
    show_sidebar boolean DEFAULT true,
    theme character varying DEFAULT 'system'::character varying,
    unconfirmed_email character varying,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: valuations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.valuations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    kind character varying DEFAULT 'reconciliation'::character varying NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: settings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.settings ALTER COLUMN id SET DEFAULT nextval('public.settings_id_seq'::regclass);


--
-- Name: account_providers account_providers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_providers
    ADD CONSTRAINT account_providers_pkey PRIMARY KEY (id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: active_storage_attachments active_storage_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT active_storage_attachments_pkey PRIMARY KEY (id);


--
-- Name: active_storage_blobs active_storage_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs
    ADD CONSTRAINT active_storage_blobs_pkey PRIMARY KEY (id);


--
-- Name: active_storage_variant_records active_storage_variant_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT active_storage_variant_records_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: balances balances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.balances
    ADD CONSTRAINT balances_pkey PRIMARY KEY (id);


--
-- Name: budget_categories budget_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT budget_categories_pkey PRIMARY KEY (id);


--
-- Name: budgets budgets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_pkey PRIMARY KEY (id);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: credit_cards credit_cards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.credit_cards
    ADD CONSTRAINT credit_cards_pkey PRIMARY KEY (id);


--
-- Name: data_enrichments data_enrichments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.data_enrichments
    ADD CONSTRAINT data_enrichments_pkey PRIMARY KEY (id);


--
-- Name: debug_log_entries debug_log_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.debug_log_entries
    ADD CONSTRAINT debug_log_entries_pkey PRIMARY KEY (id);


--
-- Name: depositories depositories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.depositories
    ADD CONSTRAINT depositories_pkey PRIMARY KEY (id);


--
-- Name: entries entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_pkey PRIMARY KEY (id);


--
-- Name: families families_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.families
    ADD CONSTRAINT families_pkey PRIMARY KEY (id);


--
-- Name: family_merchant_associations family_merchant_associations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.family_merchant_associations
    ADD CONSTRAINT family_merchant_associations_pkey PRIMARY KEY (id);


--
-- Name: holding_lot_disposals holding_lot_disposals_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lot_disposals
    ADD CONSTRAINT holding_lot_disposals_pkey PRIMARY KEY (id);


--
-- Name: holding_lots holding_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lots
    ADD CONSTRAINT holding_lots_pkey PRIMARY KEY (id);


--
-- Name: holdings holdings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_pkey PRIMARY KEY (id);


--
-- Name: import_mappings import_mappings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_mappings
    ADD CONSTRAINT import_mappings_pkey PRIMARY KEY (id);


--
-- Name: import_rows import_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_rows
    ADD CONSTRAINT import_rows_pkey PRIMARY KEY (id);


--
-- Name: imports imports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imports
    ADD CONSTRAINT imports_pkey PRIMARY KEY (id);


--
-- Name: investments investments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_pkey PRIMARY KEY (id);


--
-- Name: merchants merchants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT merchants_pkey PRIMARY KEY (id);


--
-- Name: notification_deliveries notification_deliveries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT notification_deliveries_pkey PRIMARY KEY (id);


--
-- Name: page_cache_entries page_cache_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.page_cache_entries
    ADD CONSTRAINT page_cache_entries_pkey PRIMARY KEY (id);


--
-- Name: plaid_accounts plaid_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_accounts
    ADD CONSTRAINT plaid_accounts_pkey PRIMARY KEY (id);


--
-- Name: plaid_items plaid_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_items
    ADD CONSTRAINT plaid_items_pkey PRIMARY KEY (id);


--
-- Name: recurrence_rules recurrence_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurrence_rules
    ADD CONSTRAINT recurrence_rules_pkey PRIMARY KEY (id);


--
-- Name: recurring_allocations recurring_allocations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_allocations
    ADD CONSTRAINT recurring_allocations_pkey PRIMARY KEY (id);


--
-- Name: recurring_match_rejections recurring_match_rejections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_match_rejections
    ADD CONSTRAINT recurring_match_rejections_pkey PRIMARY KEY (id);


--
-- Name: recurring_occurrences recurring_occurrences_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_occurrences
    ADD CONSTRAINT recurring_occurrences_pkey PRIMARY KEY (id);


--
-- Name: recurring_price_changes recurring_price_changes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_price_changes
    ADD CONSTRAINT recurring_price_changes_pkey PRIMARY KEY (id);


--
-- Name: recurring_transactions recurring_transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_pkey PRIMARY KEY (id);


--
-- Name: rejected_transfers rejected_transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT rejected_transfers_pkey PRIMARY KEY (id);


--
-- Name: retirement_plan_accounts retirement_plan_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT retirement_plan_accounts_pkey PRIMARY KEY (id);


--
-- Name: retirement_plan_streams retirement_plan_streams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_streams
    ADD CONSTRAINT retirement_plan_streams_pkey PRIMARY KEY (id);


--
-- Name: retirement_plans retirement_plans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plans
    ADD CONSTRAINT retirement_plans_pkey PRIMARY KEY (id);


--
-- Name: rule_actions rule_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_actions
    ADD CONSTRAINT rule_actions_pkey PRIMARY KEY (id);


--
-- Name: rule_conditions rule_conditions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_conditions
    ADD CONSTRAINT rule_conditions_pkey PRIMARY KEY (id);


--
-- Name: rule_groups rule_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_groups
    ADD CONSTRAINT rule_groups_pkey PRIMARY KEY (id);


--
-- Name: rule_runs rule_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_runs
    ADD CONSTRAINT rule_runs_pkey PRIMARY KEY (id);


--
-- Name: rules rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rules
    ADD CONSTRAINT rules_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: securities securities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.securities
    ADD CONSTRAINT securities_pkey PRIMARY KEY (id);


--
-- Name: security_audit_logs security_audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audit_logs
    ADD CONSTRAINT security_audit_logs_pkey PRIMARY KEY (id);


--
-- Name: security_constituents security_constituents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_constituents
    ADD CONSTRAINT security_constituents_pkey PRIMARY KEY (id);


--
-- Name: security_prices security_prices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_prices
    ADD CONSTRAINT security_prices_pkey PRIMARY KEY (id);


--
-- Name: security_splits security_splits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_splits
    ADD CONSTRAINT security_splits_pkey PRIMARY KEY (id);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: settings settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.settings
    ADD CONSTRAINT settings_pkey PRIMARY KEY (id);


--
-- Name: sync_schedules sync_schedules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sync_schedules
    ADD CONSTRAINT sync_schedules_pkey PRIMARY KEY (id);


--
-- Name: syncs syncs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.syncs
    ADD CONSTRAINT syncs_pkey PRIMARY KEY (id);


--
-- Name: trades trades_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trades
    ADD CONSTRAINT trades_pkey PRIMARY KEY (id);


--
-- Name: transactions transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_pkey PRIMARY KEY (id);


--
-- Name: transfers transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: valuations valuations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.valuations
    ADD CONSTRAINT valuations_pkey PRIMARY KEY (id);


--
-- Name: idx_holdings_on_account_id_external_id_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_holdings_on_account_id_external_id_unique ON public.holdings USING btree (account_id, external_id) WHERE (external_id IS NOT NULL);


--
-- Name: idx_on_account_id_security_id_date_currency_5323e39f8b; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_account_id_security_id_date_currency_5323e39f8b ON public.holdings USING btree (account_id, security_id, date, currency);


--
-- Name: idx_on_enrichable_id_enrichable_type_source_attribu_5be5f63e08; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_enrichable_id_enrichable_type_source_attribu_5be5f63e08 ON public.data_enrichments USING btree (enrichable_id, enrichable_type, source, attribute_name);


--
-- Name: idx_on_family_id_merchant_id_23e883e08f; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_family_id_merchant_id_23e883e08f ON public.family_merchant_associations USING btree (family_id, merchant_id);


--
-- Name: idx_on_inflow_transaction_id_outflow_transaction_id_412f8e7e26; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_inflow_transaction_id_outflow_transaction_id_412f8e7e26 ON public.rejected_transfers USING btree (inflow_transaction_id, outflow_transaction_id);


--
-- Name: idx_on_inflow_transaction_id_outflow_transaction_id_8cd07a28bd; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_inflow_transaction_id_outflow_transaction_id_8cd07a28bd ON public.transfers USING btree (inflow_transaction_id, outflow_transaction_id);


--
-- Name: idx_on_recurring_transaction_id_position_62f0900d95; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_recurring_transaction_id_position_62f0900d95 ON public.recurrence_rules USING btree (recurring_transaction_id, "position");


--
-- Name: idx_recurring_allocations_entry_once; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_allocations_entry_once ON public.recurring_allocations USING btree (recurring_occurrence_id, entry_id) WHERE (entry_id IS NOT NULL);


--
-- Name: idx_recurring_match_rejections_pair; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_match_rejections_pair ON public.recurring_match_rejections USING btree (recurring_transaction_id, entry_id);


--
-- Name: idx_recurring_occurrences_id_currency; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_occurrences_id_currency ON public.recurring_occurrences USING btree (id, currency);


--
-- Name: idx_recurring_occurrences_identity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_occurrences_identity ON public.recurring_occurrences USING btree (recurring_transaction_id, original_due_on);


--
-- Name: idx_recurring_price_changes_identity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_price_changes_identity ON public.recurring_price_changes USING btree (recurring_transaction_id, effective_on);


--
-- Name: idx_recurring_txns_acct_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_txns_acct_merchant ON public.recurring_transactions USING btree (family_id, account_id, merchant_id, amount, currency, dedup_scope) WHERE ((merchant_id IS NOT NULL) AND (destination_account_id IS NULL));


--
-- Name: idx_recurring_txns_acct_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_txns_acct_name ON public.recurring_transactions USING btree (family_id, account_id, name, amount, currency, dedup_scope) WHERE ((name IS NOT NULL) AND (merchant_id IS NULL) AND (destination_account_id IS NULL));


--
-- Name: idx_recurring_txns_pair_merchant; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_txns_pair_merchant ON public.recurring_transactions USING btree (family_id, account_id, destination_account_id, merchant_id, amount, currency, dedup_scope) WHERE ((destination_account_id IS NOT NULL) AND (merchant_id IS NOT NULL));


--
-- Name: idx_recurring_txns_pair_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_recurring_txns_pair_name ON public.recurring_transactions USING btree (family_id, account_id, destination_account_id, name, amount, currency, dedup_scope) WHERE ((destination_account_id IS NOT NULL) AND (name IS NOT NULL) AND (merchant_id IS NULL));


--
-- Name: idx_retirement_plan_accounts_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_retirement_plan_accounts_unique ON public.retirement_plan_accounts USING btree (retirement_plan_id, account_id);


--
-- Name: index_account_balances_on_account_id_date_currency_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_account_balances_on_account_id_date_currency_unique ON public.balances USING btree (account_id, date, currency);


--
-- Name: index_account_providers_on_account_and_provider_type; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_account_providers_on_account_and_provider_type ON public.account_providers USING btree (account_id, provider_type);


--
-- Name: index_account_providers_on_provider_type_and_provider_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_account_providers_on_provider_type_and_provider_id ON public.account_providers USING btree (provider_type, provider_id);


--
-- Name: index_accounts_on_accountable_id_and_accountable_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_accountable_id_and_accountable_type ON public.accounts USING btree (accountable_id, accountable_type);


--
-- Name: index_accounts_on_accountable_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_accountable_type ON public.accounts USING btree (accountable_type);


--
-- Name: index_accounts_on_currency; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_currency ON public.accounts USING btree (currency);


--
-- Name: index_accounts_on_family_id_and_accountable_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_family_id_and_accountable_type ON public.accounts USING btree (family_id, accountable_type);


--
-- Name: index_accounts_on_family_id_and_exclude_from_reports; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_family_id_and_exclude_from_reports ON public.accounts USING btree (family_id, exclude_from_reports);


--
-- Name: index_accounts_on_family_id_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_family_id_and_id ON public.accounts USING btree (family_id, id);


--
-- Name: index_accounts_on_family_id_status_accountable_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_family_id_status_accountable_type ON public.accounts USING btree (family_id, status, accountable_type);


--
-- Name: index_accounts_on_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_import_id ON public.accounts USING btree (import_id);


--
-- Name: index_accounts_on_owner_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_owner_id ON public.accounts USING btree (owner_id);


--
-- Name: index_accounts_on_plaid_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_plaid_account_id ON public.accounts USING btree (plaid_account_id);


--
-- Name: index_accounts_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_accounts_on_status ON public.accounts USING btree (status);


--
-- Name: index_active_storage_attachments_on_blob_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_blob_id ON public.active_storage_attachments USING btree (blob_id);


--
-- Name: index_active_storage_attachments_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_attachments_uniqueness ON public.active_storage_attachments USING btree (record_type, record_id, name, blob_id);


--
-- Name: index_active_storage_blobs_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_blobs_on_key ON public.active_storage_blobs USING btree (key);


--
-- Name: index_active_storage_variant_records_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_variant_records_uniqueness ON public.active_storage_variant_records USING btree (blob_id, variation_digest);


--
-- Name: index_balances_on_account_id_and_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_balances_on_account_id_and_date ON public.balances USING btree (account_id, date DESC);


--
-- Name: index_budget_categories_on_budget_id_and_category_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_budget_categories_on_budget_id_and_category_id ON public.budget_categories USING btree (budget_id, category_id);


--
-- Name: index_budget_categories_on_category_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_budget_categories_on_category_id ON public.budget_categories USING btree (category_id);


--
-- Name: index_budgets_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_budgets_on_family_id ON public.budgets USING btree (family_id);


--
-- Name: index_budgets_on_family_id_and_start_date_and_end_date; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_budgets_on_family_id_and_start_date_and_end_date ON public.budgets USING btree (family_id, start_date, end_date);


--
-- Name: index_categories_on_family_id_and_last_used_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_categories_on_family_id_and_last_used_at ON public.categories USING btree (family_id, last_used_at);


--
-- Name: index_categories_on_family_id_and_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_categories_on_family_id_and_name ON public.categories USING btree (family_id, name);


--
-- Name: index_data_enrichments_on_enrichable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_data_enrichments_on_enrichable ON public.data_enrichments USING btree (enrichable_type, enrichable_id);


--
-- Name: index_debug_log_entries_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_account_id ON public.debug_log_entries USING btree (account_id);


--
-- Name: index_debug_log_entries_on_account_provider_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_account_provider_id ON public.debug_log_entries USING btree (account_provider_id);


--
-- Name: index_debug_log_entries_on_category_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_category_and_created_at ON public.debug_log_entries USING btree (category, created_at);


--
-- Name: index_debug_log_entries_on_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_created_at ON public.debug_log_entries USING btree (created_at);


--
-- Name: index_debug_log_entries_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_family_id ON public.debug_log_entries USING btree (family_id);


--
-- Name: index_debug_log_entries_on_level; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_level ON public.debug_log_entries USING btree (level);


--
-- Name: index_debug_log_entries_on_provider_key_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_provider_key_and_created_at ON public.debug_log_entries USING btree (provider_key, created_at);


--
-- Name: index_debug_log_entries_on_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_source ON public.debug_log_entries USING btree (source);


--
-- Name: index_debug_log_entries_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_debug_log_entries_on_user_id ON public.debug_log_entries USING btree (user_id);


--
-- Name: index_entries_on_account_and_idempotency_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_entries_on_account_and_idempotency_key ON public.entries USING btree (account_id, idempotency_key) WHERE (idempotency_key IS NOT NULL);


--
-- Name: index_entries_on_account_id_and_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_account_id_and_date ON public.entries USING btree (account_id, date);


--
-- Name: index_entries_on_account_id_and_reconciled_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_account_id_and_reconciled_status ON public.entries USING btree (account_id, reconciled_status);


--
-- Name: index_entries_on_account_source_and_external_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_entries_on_account_source_and_external_id ON public.entries USING btree (account_id, source, external_id) WHERE ((external_id IS NOT NULL) AND (source IS NOT NULL));


--
-- Name: index_entries_on_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_date ON public.entries USING btree (date);


--
-- Name: index_entries_on_entryable_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_entryable_type ON public.entries USING btree (entryable_type);


--
-- Name: index_entries_on_entryable_type_and_entryable_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_entryable_type_and_entryable_id ON public.entries USING btree (entryable_type, entryable_id);


--
-- Name: index_entries_on_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_import_id ON public.entries USING btree (import_id);


--
-- Name: index_entries_on_import_locked_true; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_import_locked_true ON public.entries USING btree (import_locked) WHERE (import_locked = true);


--
-- Name: index_entries_on_investment_totals_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_investment_totals_lookup ON public.entries USING btree (account_id, date, entryable_id) WHERE (((entryable_type)::text = 'Trade'::text) AND (excluded = false));


--
-- Name: index_entries_on_lower_name; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_lower_name ON public.entries USING btree (lower((name)::text));


--
-- Name: index_entries_on_parent_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_parent_entry_id ON public.entries USING btree (parent_entry_id);


--
-- Name: index_entries_on_transfer_match_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_transfer_match_lookup ON public.entries USING btree (currency, amount, date, account_id) WHERE (((entryable_type)::text = 'Transaction'::text) AND (excluded = false));


--
-- Name: index_entries_on_user_modified_true; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_entries_on_user_modified_true ON public.entries USING btree (user_modified) WHERE (user_modified = true);


--
-- Name: index_family_merchant_associations_on_merchant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_family_merchant_associations_on_merchant_id ON public.family_merchant_associations USING btree (merchant_id);


--
-- Name: index_holding_lot_disposals_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lot_disposals_on_account_id ON public.holding_lot_disposals USING btree (account_id);


--
-- Name: index_holding_lot_disposals_on_lot_source_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lot_disposals_on_lot_source_entry_id ON public.holding_lot_disposals USING btree (lot_source_entry_id);


--
-- Name: index_holding_lot_disposals_on_sale_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lot_disposals_on_sale_entry_id ON public.holding_lot_disposals USING btree (sale_entry_id);


--
-- Name: index_holding_lots_on_account_id_and_source_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_holding_lots_on_account_id_and_source_entry_id ON public.holding_lots USING btree (account_id, source_entry_id);


--
-- Name: index_holding_lots_on_origin_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lots_on_origin_security_id ON public.holding_lots USING btree (origin_security_id);


--
-- Name: index_holding_lots_on_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lots_on_security_id ON public.holding_lots USING btree (security_id);


--
-- Name: index_holding_lots_on_source_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holding_lots_on_source_entry_id ON public.holding_lots USING btree (source_entry_id);


--
-- Name: index_holding_lots_one_opening_lot_per_position; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_holding_lots_one_opening_lot_per_position ON public.holding_lots USING btree (account_id, security_id) WHERE (source_entry_id IS NULL);


--
-- Name: index_holdings_on_account_provider_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holdings_on_account_provider_id ON public.holdings USING btree (account_provider_id);


--
-- Name: index_holdings_on_provider_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holdings_on_provider_security_id ON public.holdings USING btree (provider_security_id);


--
-- Name: index_holdings_on_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_holdings_on_security_id ON public.holdings USING btree (security_id);


--
-- Name: index_import_mappings_on_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_mappings_on_import_id ON public.import_mappings USING btree (import_id);


--
-- Name: index_import_mappings_on_mappable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_mappings_on_mappable ON public.import_mappings USING btree (mappable_type, mappable_id);


--
-- Name: index_import_rows_on_import_id_and_source_row_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_import_rows_on_import_id_and_source_row_number ON public.import_rows USING btree (import_id, source_row_number);


--
-- Name: index_imports_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_imports_on_family_id ON public.imports USING btree (family_id);


--
-- Name: index_merchants_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_merchants_on_family_id ON public.merchants USING btree (family_id);


--
-- Name: index_merchants_on_family_id_and_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_merchants_on_family_id_and_name ON public.merchants USING btree (family_id, name) WHERE ((type)::text = 'FamilyMerchant'::text);


--
-- Name: index_merchants_on_provider_merchant_id_and_source; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_merchants_on_provider_merchant_id_and_source ON public.merchants USING btree (provider_merchant_id, source) WHERE ((provider_merchant_id IS NOT NULL) AND ((type)::text = 'ProviderMerchant'::text));


--
-- Name: index_merchants_on_source_and_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_merchants_on_source_and_name ON public.merchants USING btree (source, name) WHERE ((type)::text = 'ProviderMerchant'::text);


--
-- Name: index_merchants_on_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_merchants_on_type ON public.merchants USING btree (type);


--
-- Name: index_notification_deliveries_on_rule_and_transaction; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_notification_deliveries_on_rule_and_transaction ON public.notification_deliveries USING btree (rule_id, transaction_id);


--
-- Name: index_notification_deliveries_on_transaction_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_notification_deliveries_on_transaction_id ON public.notification_deliveries USING btree (transaction_id);


--
-- Name: index_page_cache_entries_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_page_cache_entries_on_family_id ON public.page_cache_entries USING btree (family_id);


--
-- Name: index_page_cache_entries_on_last_used_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_page_cache_entries_on_last_used_at ON public.page_cache_entries USING btree (last_used_at);


--
-- Name: index_page_cache_entries_on_page_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_page_cache_entries_on_page_key ON public.page_cache_entries USING btree (page_key);


--
-- Name: index_plaid_accounts_on_item_and_plaid_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_plaid_accounts_on_item_and_plaid_id ON public.plaid_accounts USING btree (plaid_item_id, plaid_id);


--
-- Name: index_plaid_items_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_plaid_items_on_family_id ON public.plaid_items USING btree (family_id);


--
-- Name: index_plaid_items_on_owner_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_plaid_items_on_owner_id ON public.plaid_items USING btree (owner_id);


--
-- Name: index_plaid_items_on_plaid_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_plaid_items_on_plaid_id ON public.plaid_items USING btree (plaid_id);


--
-- Name: index_recurring_allocations_on_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_allocations_on_entry_id ON public.recurring_allocations USING btree (entry_id);


--
-- Name: index_recurring_allocations_on_recurring_occurrence_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_allocations_on_recurring_occurrence_id ON public.recurring_allocations USING btree (recurring_occurrence_id);


--
-- Name: index_recurring_match_rejections_on_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_match_rejections_on_entry_id ON public.recurring_match_rejections USING btree (entry_id);


--
-- Name: index_recurring_occurrences_on_family_id_and_due_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_occurrences_on_family_id_and_due_on ON public.recurring_occurrences USING btree (family_id, due_on);


--
-- Name: index_recurring_occurrences_on_family_id_and_status_and_due_on; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_occurrences_on_family_id_and_status_and_due_on ON public.recurring_occurrences USING btree (family_id, status, due_on);


--
-- Name: index_recurring_price_changes_on_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_price_changes_on_entry_id ON public.recurring_price_changes USING btree (entry_id);


--
-- Name: index_recurring_transactions_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_account_id ON public.recurring_transactions USING btree (account_id);


--
-- Name: index_recurring_transactions_on_category_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_category_id ON public.recurring_transactions USING btree (category_id);


--
-- Name: index_recurring_transactions_on_destination_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_destination_account_id ON public.recurring_transactions USING btree (destination_account_id);


--
-- Name: index_recurring_transactions_on_family_id_and_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_family_id_and_status ON public.recurring_transactions USING btree (family_id, status);


--
-- Name: index_recurring_transactions_on_merchant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_merchant_id ON public.recurring_transactions USING btree (merchant_id);


--
-- Name: index_recurring_transactions_on_next_expected_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_recurring_transactions_on_next_expected_date ON public.recurring_transactions USING btree (next_expected_date);


--
-- Name: index_rejected_transfers_on_outflow_transaction_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rejected_transfers_on_outflow_transaction_id ON public.rejected_transfers USING btree (outflow_transaction_id);


--
-- Name: index_retirement_plan_accounts_on_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_retirement_plan_accounts_on_account_id ON public.retirement_plan_accounts USING btree (account_id);


--
-- Name: index_retirement_plan_accounts_on_retirement_plan_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_retirement_plan_accounts_on_retirement_plan_id ON public.retirement_plan_accounts USING btree (retirement_plan_id);


--
-- Name: index_retirement_plan_streams_on_retirement_plan_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_retirement_plan_streams_on_retirement_plan_id ON public.retirement_plan_streams USING btree (retirement_plan_id);


--
-- Name: index_retirement_plans_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_retirement_plans_on_user_id ON public.retirement_plans USING btree (user_id);


--
-- Name: index_rule_actions_on_rule_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rule_actions_on_rule_id ON public.rule_actions USING btree (rule_id);


--
-- Name: index_rule_conditions_on_parent_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rule_conditions_on_parent_id ON public.rule_conditions USING btree (parent_id);


--
-- Name: index_rule_conditions_on_rule_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rule_conditions_on_rule_id ON public.rule_conditions USING btree (rule_id);


--
-- Name: index_rule_groups_on_family_id_and_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rule_groups_on_family_id_and_name ON public.rule_groups USING btree (family_id, name);


--
-- Name: index_rule_runs_on_executed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rule_runs_on_executed_at ON public.rule_runs USING btree (executed_at);


--
-- Name: index_rule_runs_on_rule_id_and_executed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rule_runs_on_rule_id_and_executed_at ON public.rule_runs USING btree (rule_id, executed_at);


--
-- Name: index_rules_on_family_id_and_position; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rules_on_family_id_and_position ON public.rules USING btree (family_id, "position");


--
-- Name: index_rules_on_rule_group_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rules_on_rule_group_id ON public.rules USING btree (rule_group_id);


--
-- Name: index_securities_on_country_code; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_securities_on_country_code ON public.securities USING btree (country_code);


--
-- Name: index_securities_on_exchange_operating_mic; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_securities_on_exchange_operating_mic ON public.securities USING btree (exchange_operating_mic);


--
-- Name: index_securities_on_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_securities_on_kind ON public.securities USING btree (kind);


--
-- Name: index_securities_on_price_provider_and_offline_reason; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_securities_on_price_provider_and_offline_reason ON public.securities USING btree (price_provider, offline_reason);


--
-- Name: index_securities_on_ticker_and_exchange_operating_mic_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_securities_on_ticker_and_exchange_operating_mic_unique ON public.securities USING btree (upper((ticker)::text), COALESCE(upper((exchange_operating_mic)::text), ''::text));


--
-- Name: index_security_audit_logs_on_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_audit_logs_on_created_at ON public.security_audit_logs USING btree (created_at);


--
-- Name: index_security_audit_logs_on_event_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_audit_logs_on_event_type ON public.security_audit_logs USING btree (event_type);


--
-- Name: index_security_audit_logs_on_user_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_audit_logs_on_user_id_and_created_at ON public.security_audit_logs USING btree (user_id, created_at);


--
-- Name: index_security_constituents_on_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_security_constituents_on_security_id ON public.security_constituents USING btree (security_id);


--
-- Name: index_security_constituents_on_security_ticker_exchange; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_security_constituents_on_security_ticker_exchange ON public.security_constituents USING btree (security_id, ticker, COALESCE(exchange, ''::character varying));


--
-- Name: index_security_prices_on_security_id_and_date_and_currency; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_security_prices_on_security_id_and_date_and_currency ON public.security_prices USING btree (security_id, date, currency);


--
-- Name: index_security_splits_on_security_id_and_ex_date; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_security_splits_on_security_id_and_ex_date ON public.security_splits USING btree (security_id, ex_date);


--
-- Name: index_sessions_on_ip_address_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_ip_address_digest ON public.sessions USING btree (ip_address_digest);


--
-- Name: index_sessions_on_updated_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_updated_at ON public.sessions USING btree (updated_at);


--
-- Name: index_sessions_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_user_id ON public.sessions USING btree (user_id);


--
-- Name: index_settings_on_var; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_settings_on_var ON public.settings USING btree (var);


--
-- Name: index_sync_schedules_on_next_run_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sync_schedules_on_next_run_at ON public.sync_schedules USING btree (next_run_at);


--
-- Name: index_sync_schedules_on_syncable; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_sync_schedules_on_syncable ON public.sync_schedules USING btree (syncable_type, syncable_id);


--
-- Name: index_syncs_on_parent_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_syncs_on_parent_id ON public.syncs USING btree (parent_id);


--
-- Name: index_syncs_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_syncs_on_status ON public.syncs USING btree (status);


--
-- Name: index_syncs_on_syncable_and_created_at_and_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_syncs_on_syncable_and_created_at_and_id ON public.syncs USING btree (syncable_type, syncable_id, created_at DESC, id DESC);


--
-- Name: index_trades_on_extra; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_trades_on_extra ON public.trades USING gin (extra);


--
-- Name: index_trades_on_investment_activity_label; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_trades_on_investment_activity_label ON public.trades USING btree (investment_activity_label);


--
-- Name: index_trades_on_lot_source_entry_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_trades_on_lot_source_entry_id ON public.trades USING btree (lot_source_entry_id);


--
-- Name: index_trades_on_security_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_trades_on_security_id ON public.trades USING btree (security_id);


--
-- Name: index_transactions_on_category_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_category_id ON public.transactions USING btree (category_id);


--
-- Name: index_transactions_on_external_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_external_id ON public.transactions USING btree (external_id);


--
-- Name: index_transactions_on_extra; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_extra ON public.transactions USING gin (extra);


--
-- Name: index_transactions_on_investment_activity_label; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_investment_activity_label ON public.transactions USING btree (investment_activity_label);


--
-- Name: index_transactions_on_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_kind ON public.transactions USING btree (kind);


--
-- Name: index_transactions_on_merchant_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_merchant_id ON public.transactions USING btree (merchant_id);


--
-- Name: index_transactions_on_transfer_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transactions_on_transfer_id ON public.transactions USING btree (transfer_id);


--
-- Name: index_transfers_on_outflow_transaction_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_outflow_transaction_id ON public.transfers USING btree (outflow_transaction_id);


--
-- Name: index_transfers_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_transfers_on_status ON public.transfers USING btree (status);


--
-- Name: index_users_on_default_account_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_users_on_default_account_id ON public.users USING btree (default_account_id);


--
-- Name: index_users_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_email ON public.users USING btree (email);


--
-- Name: index_users_on_family_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_users_on_family_id ON public.users USING btree (family_id);


--
-- Name: index_users_on_preferences; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_users_on_preferences ON public.users USING gin (preferences);


--
-- Name: rule_runs fk_rails_002f22f9bc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_runs
    ADD CONSTRAINT fk_rails_002f22f9bc FOREIGN KEY (rule_id) REFERENCES public.rules(id);


--
-- Name: retirement_plan_accounts fk_rails_01af063ffb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT fk_rails_01af063ffb FOREIGN KEY (retirement_plan_id) REFERENCES public.retirement_plans(id) ON DELETE CASCADE;


--
-- Name: entries fk_rails_0250d88c1e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT fk_rails_0250d88c1e FOREIGN KEY (parent_entry_id) REFERENCES public.entries(id) ON DELETE CASCADE;


--
-- Name: family_merchant_associations fk_rails_08e6e20f16; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.family_merchant_associations
    ADD CONSTRAINT fk_rails_08e6e20f16 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: rule_conditions fk_rails_092decce7f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_conditions
    ADD CONSTRAINT fk_rails_092decce7f FOREIGN KEY (parent_id) REFERENCES public.rule_conditions(id);


--
-- Name: transactions fk_rails_0ea2ad3927; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT fk_rails_0ea2ad3927 FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE SET NULL;


--
-- Name: debug_log_entries fk_rails_12fb61856d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.debug_log_entries
    ADD CONSTRAINT fk_rails_12fb61856d FOREIGN KEY (family_id) REFERENCES public.families(id) ON DELETE SET NULL;


--
-- Name: import_rows fk_rails_13e503c4a1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_rows
    ADD CONSTRAINT fk_rails_13e503c4a1 FOREIGN KEY (import_id) REFERENCES public.imports(id);


--
-- Name: debug_log_entries fk_rails_17033e39d3; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.debug_log_entries
    ADD CONSTRAINT fk_rails_17033e39d3 FOREIGN KEY (account_provider_id) REFERENCES public.account_providers(id) ON DELETE SET NULL;


--
-- Name: categories fk_rails_22ababf336; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT fk_rails_22ababf336 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: recurring_transactions fk_rails_27688da21f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_27688da21f FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE SET NULL;


--
-- Name: rejected_transfers fk_rails_2da6f89959; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT fk_rails_2da6f89959 FOREIGN KEY (outflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: accounts fk_rails_363bf5a48d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_363bf5a48d FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: entries fk_rails_37a3feaeb6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT fk_rails_37a3feaeb6 FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: accounts fk_rails_37ced7af95; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_37ced7af95 FOREIGN KEY (owner_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: transactions fk_rails_3e4f7da228; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT fk_rails_3e4f7da228 FOREIGN KEY (merchant_id) REFERENCES public.merchants(id);


--
-- Name: holding_lot_disposals fk_rails_3f6a1bcd78; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lot_disposals
    ADD CONSTRAINT fk_rails_3f6a1bcd78 FOREIGN KEY (lot_source_entry_id) REFERENCES public.entries(id) ON DELETE SET NULL;


--
-- Name: recurring_occurrences fk_rails_3ff1b6b435; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_occurrences
    ADD CONSTRAINT fk_rails_3ff1b6b435 FOREIGN KEY (recurring_transaction_id) REFERENCES public.recurring_transactions(id) ON DELETE CASCADE;


--
-- Name: holding_lot_disposals fk_rails_43718c25cc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lot_disposals
    ADD CONSTRAINT fk_rails_43718c25cc FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions fk_rails_47392acc21; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_47392acc21 FOREIGN KEY (replaced_by_id) REFERENCES public.recurring_transactions(id) ON DELETE SET NULL;


--
-- Name: retirement_plan_accounts fk_rails_4eb46e35cb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT fk_rails_4eb46e35cb FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: security_audit_logs fk_rails_5cd2603ea1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_audit_logs
    ADD CONSTRAINT fk_rails_5cd2603ea1 FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: account_providers fk_rails_5dd7c0e0b5; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.account_providers
    ADD CONSTRAINT fk_rails_5dd7c0e0b5 FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: rule_conditions fk_rails_5f51cc0bd1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_conditions
    ADD CONSTRAINT fk_rails_5f51cc0bd1 FOREIGN KEY (rule_id) REFERENCES public.rules(id);


--
-- Name: holdings fk_rails_6410f8b23a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT fk_rails_6410f8b23a FOREIGN KEY (account_provider_id) REFERENCES public.account_providers(id);


--
-- Name: users fk_rails_68e8c5de71; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_rails_68e8c5de71 FOREIGN KEY (default_account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: recurring_match_rejections fk_rails_6af28eb717; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_match_rejections
    ADD CONSTRAINT fk_rails_6af28eb717 FOREIGN KEY (entry_id) REFERENCES public.entries(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions fk_rails_6c55f76c0c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_6c55f76c0c FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: recurring_price_changes fk_rails_6ca56d44ed; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_price_changes
    ADD CONSTRAINT fk_rails_6ca56d44ed FOREIGN KEY (recurring_transaction_id) REFERENCES public.recurring_transactions(id) ON DELETE CASCADE;


--
-- Name: holding_lots fk_rails_6f3c3c5218; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lots
    ADD CONSTRAINT fk_rails_6f3c3c5218 FOREIGN KEY (security_id) REFERENCES public.securities(id) ON DELETE CASCADE;


--
-- Name: recurring_occurrences fk_rails_707b2f1f86; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_occurrences
    ADD CONSTRAINT fk_rails_707b2f1f86 FOREIGN KEY (family_id) REFERENCES public.families(id) ON DELETE CASCADE;


--
-- Name: sessions fk_rails_758836b4f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT fk_rails_758836b4f0 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: trades fk_rails_75f2358e57; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trades
    ADD CONSTRAINT fk_rails_75f2358e57 FOREIGN KEY (lot_source_entry_id) REFERENCES public.entries(id) ON DELETE SET NULL;


--
-- Name: budget_categories fk_rails_83cbbb6bcc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT fk_rails_83cbbb6bcc FOREIGN KEY (category_id) REFERENCES public.categories(id);


--
-- Name: accounts fk_rails_86697e7a91; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_86697e7a91 FOREIGN KEY (import_id) REFERENCES public.imports(id);


--
-- Name: transactions fk_rails_86d9416874; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT fk_rails_86d9416874 FOREIGN KEY (transfer_id) REFERENCES public.transfers(id);


--
-- Name: page_cache_entries fk_rails_871bead7d4; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.page_cache_entries
    ADD CONSTRAINT fk_rails_871bead7d4 FOREIGN KEY (family_id) REFERENCES public.families(id) ON DELETE CASCADE;


--
-- Name: users fk_rails_87dbf420c1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_rails_87dbf420c1 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: trades fk_rails_89e7d6c7d0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trades
    ADD CONSTRAINT fk_rails_89e7d6c7d0 FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: plaid_accounts fk_rails_8fb63dd78c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_accounts
    ADD CONSTRAINT fk_rails_8fb63dd78c FOREIGN KEY (plaid_item_id) REFERENCES public.plaid_items(id);


--
-- Name: recurrence_rules fk_rails_901ffedde5; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurrence_rules
    ADD CONSTRAINT fk_rails_901ffedde5 FOREIGN KEY (recurring_transaction_id) REFERENCES public.recurring_transactions(id) ON DELETE CASCADE;


--
-- Name: rule_actions fk_rails_933d41413c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_actions
    ADD CONSTRAINT fk_rails_933d41413c FOREIGN KEY (rule_id) REFERENCES public.rules(id);


--
-- Name: balances fk_rails_9452e1f8fd; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.balances
    ADD CONSTRAINT fk_rails_9452e1f8fd FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: recurring_allocations fk_rails_961a162f6a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_allocations
    ADD CONSTRAINT fk_rails_961a162f6a FOREIGN KEY (recurring_occurrence_id) REFERENCES public.recurring_occurrences(id) ON DELETE CASCADE;


--
-- Name: holding_lots fk_rails_964ce6413b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lots
    ADD CONSTRAINT fk_rails_964ce6413b FOREIGN KEY (origin_security_id) REFERENCES public.securities(id) ON DELETE SET NULL;


--
-- Name: active_storage_variant_records fk_rails_993965df05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_993965df05 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: retirement_plans fk_rails_9a55f4c610; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plans
    ADD CONSTRAINT fk_rails_9a55f4c610 FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: plaid_items fk_rails_9c72cf4f53; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_items
    ADD CONSTRAINT fk_rails_9c72cf4f53 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: accounts fk_rails_9d788ddfbc; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT fk_rails_9d788ddfbc FOREIGN KEY (plaid_account_id) REFERENCES public.plaid_accounts(id);


--
-- Name: transfers fk_rails_9d957b82f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_9d957b82f0 FOREIGN KEY (outflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: plaid_items fk_rails_a34f116250; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_items
    ADD CONSTRAINT fk_rails_a34f116250 FOREIGN KEY (owner_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: budget_categories fk_rails_a928ada795; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT fk_rails_a928ada795 FOREIGN KEY (budget_id) REFERENCES public.budgets(id) ON DELETE CASCADE;


--
-- Name: retirement_plan_streams fk_rails_aa5439b776; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_streams
    ADD CONSTRAINT fk_rails_aa5439b776 FOREIGN KEY (retirement_plan_id) REFERENCES public.retirement_plans(id) ON DELETE CASCADE;


--
-- Name: syncs fk_rails_ac338208d1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.syncs
    ADD CONSTRAINT fk_rails_ac338208d1 FOREIGN KEY (parent_id) REFERENCES public.syncs(id);


--
-- Name: holding_lots fk_rails_ae762da026; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lots
    ADD CONSTRAINT fk_rails_ae762da026 FOREIGN KEY (source_entry_id) REFERENCES public.entries(id) ON DELETE CASCADE;


--
-- Name: transfers fk_rails_b7f6b2cde7; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT fk_rails_b7f6b2cde7 FOREIGN KEY (inflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: holding_lots fk_rails_bb875b7968; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lots
    ADD CONSTRAINT fk_rails_bb875b7968 FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: active_storage_attachments fk_rails_c3b3935057; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT fk_rails_c3b3935057 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: rule_groups fk_rails_c6d78b9a71; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_groups
    ADD CONSTRAINT fk_rails_c6d78b9a71 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: debug_log_entries fk_rails_c8b25c3bfd; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.debug_log_entries
    ADD CONSTRAINT fk_rails_c8b25c3bfd FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: recurring_price_changes fk_rails_c8efac0508; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_price_changes
    ADD CONSTRAINT fk_rails_c8efac0508 FOREIGN KEY (entry_id) REFERENCES public.entries(id) ON DELETE SET NULL;


--
-- Name: holding_lot_disposals fk_rails_cc816e0229; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_lot_disposals
    ADD CONSTRAINT fk_rails_cc816e0229 FOREIGN KEY (sale_entry_id) REFERENCES public.entries(id) ON DELETE CASCADE;


--
-- Name: holdings fk_rails_cd86ce9d77; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT fk_rails_cd86ce9d77 FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: budgets fk_rails_d298be5805; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT fk_rails_d298be5805 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: debug_log_entries fk_rails_d464a367f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.debug_log_entries
    ADD CONSTRAINT fk_rails_d464a367f0 FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE SET NULL;


--
-- Name: security_constituents fk_rails_d546b55721; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_constituents
    ADD CONSTRAINT fk_rails_d546b55721 FOREIGN KEY (security_id) REFERENCES public.securities(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions fk_rails_dc9ca6eb37; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_dc9ca6eb37 FOREIGN KEY (merchant_id) REFERENCES public.merchants(id);


--
-- Name: recurring_transactions fk_rails_e209c15dd3; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_e209c15dd3 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: notification_deliveries fk_rails_e2e19750bb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT fk_rails_e2e19750bb FOREIGN KEY (transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: rules fk_rails_e4bc52f9b6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rules
    ADD CONSTRAINT fk_rails_e4bc52f9b6 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: security_splits fk_rails_e583e32cb1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_splits
    ADD CONSTRAINT fk_rails_e583e32cb1 FOREIGN KEY (security_id) REFERENCES public.securities(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions fk_rails_e97ae60042; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT fk_rails_e97ae60042 FOREIGN KEY (destination_account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: merchants fk_rails_ea5781c1b9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT fk_rails_ea5781c1b9 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: recurring_allocations fk_rails_ea9ffab0b0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_allocations
    ADD CONSTRAINT fk_rails_ea9ffab0b0 FOREIGN KEY (entry_id) REFERENCES public.entries(id) ON DELETE SET NULL;


--
-- Name: holdings fk_rails_ef2ad271e6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT fk_rails_ef2ad271e6 FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: recurring_match_rejections fk_rails_f39643fc8d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_match_rejections
    ADD CONSTRAINT fk_rails_f39643fc8d FOREIGN KEY (recurring_transaction_id) REFERENCES public.recurring_transactions(id) ON DELETE CASCADE;


--
-- Name: family_merchant_associations fk_rails_f6ec19d267; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.family_merchant_associations
    ADD CONSTRAINT fk_rails_f6ec19d267 FOREIGN KEY (merchant_id) REFERENCES public.merchants(id);


--
-- Name: notification_deliveries fk_rails_f7ee4fe386; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notification_deliveries
    ADD CONSTRAINT fk_rails_f7ee4fe386 FOREIGN KEY (rule_id) REFERENCES public.rules(id) ON DELETE CASCADE;


--
-- Name: entries fk_rails_f8a7316f9a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT fk_rails_f8a7316f9a FOREIGN KEY (import_id) REFERENCES public.imports(id);


--
-- Name: rules fk_rails_f991fcf732; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rules
    ADD CONSTRAINT fk_rails_f991fcf732 FOREIGN KEY (rule_group_id) REFERENCES public.rule_groups(id) ON DELETE SET NULL;


--
-- Name: security_prices fk_rails_fb42b7e597; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_prices
    ADD CONSTRAINT fk_rails_fb42b7e597 FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: rejected_transfers fk_rails_fbdaa55382; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT fk_rails_fbdaa55382 FOREIGN KEY (inflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: holdings fk_rails_fce9c5a998; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT fk_rails_fce9c5a998 FOREIGN KEY (provider_security_id) REFERENCES public.securities(id);


--
-- Name: imports fk_rails_fef4f8a5b1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imports
    ADD CONSTRAINT fk_rails_fef4f8a5b1 FOREIGN KEY (family_id) REFERENCES public.families(id);


--
-- Name: recurring_allocations fk_recurring_allocations_currency_matches_occurrence; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.recurring_allocations
    ADD CONSTRAINT fk_recurring_allocations_currency_matches_occurrence FOREIGN KEY (recurring_occurrence_id, currency) REFERENCES public.recurring_occurrences(id, currency) ON DELETE CASCADE;


--
-- PostgreSQL database dump complete
--


