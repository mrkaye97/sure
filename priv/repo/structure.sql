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
-- Name: account_classification; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.account_classification AS ENUM (
    'asset',
    'liability'
);


--
-- Name: account_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.account_status AS ENUM (
    'draft',
    'active',
    'disabled'
);


--
-- Name: account_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.account_type AS ENUM (
    'Depository',
    'Investment',
    'CreditCard'
);


--
-- Name: bank_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.bank_status AS ENUM (
    'good',
    'requires_update'
);


--
-- Name: cost_basis_source; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.cost_basis_source AS ENUM (
    'calculated',
    'provider'
);


--
-- Name: enriched_record_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.enriched_record_type AS ENUM (
    'Entry',
    'Transaction'
);


--
-- Name: enrichment_source; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.enrichment_source AS ENUM (
    'plaid',
    'rule',
    'similar',
    'bayes'
);


--
-- Name: entry_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.entry_type AS ENUM (
    'Transaction',
    'Trade',
    'Valuation'
);


--
-- Name: investment_activity; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.investment_activity AS ENUM (
    'Buy',
    'Sell',
    'Sweep In',
    'Sweep Out',
    'Dividend',
    'Reinvestment',
    'Interest',
    'Fee',
    'Transfer',
    'Contribution',
    'Withdrawal',
    'Exchange',
    'Other'
);


--
-- Name: oban_job_state; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.oban_job_state AS ENUM (
    'available',
    'suspended',
    'scheduled',
    'executing',
    'retryable',
    'completed',
    'discarded',
    'cancelled'
);


--
-- Name: retirement_mode; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.retirement_mode AS ENUM (
    'traditional',
    'fire'
);


--
-- Name: retirement_stream_kind; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.retirement_stream_kind AS ENUM (
    'expense',
    'income',
    'one_off'
);


--
-- Name: retirement_stream_source; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.retirement_stream_source AS ENUM (
    'manual',
    'seeded_living_costs'
);


--
-- Name: rule_action_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.rule_action_type AS ENUM (
    'set_transaction_category',
    'set_transaction_name',
    'set_investment_activity_label',
    'exclude_transaction',
    'fill_similar_merchants',
    'bayes_categorize'
);


--
-- Name: rule_condition_operator; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.rule_condition_operator AS ENUM (
    'and',
    'or',
    'like',
    'not_like',
    'starts_with',
    'ends_with',
    'matches_regex',
    'is_null',
    'is_not_null',
    '=',
    '!=',
    '>',
    '>=',
    '<',
    '<='
);


--
-- Name: rule_condition_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.rule_condition_type AS ENUM (
    'compound',
    'transaction_name',
    'transaction_amount',
    'transaction_type',
    'transaction_account',
    'transaction_notes'
);


--
-- Name: transaction_kind; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.transaction_kind AS ENUM (
    'standard',
    'one_time',
    'funds_movement',
    'cc_payment',
    'investment_contribution'
);


--
-- Name: valuation_kind; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.valuation_kind AS ENUM (
    'opening_anchor',
    'current_anchor',
    'reconciliation'
);


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plaid_account_id uuid,
    name text NOT NULL,
    institution_name text,
    type public.account_type NOT NULL,
    subtype text,
    classification public.account_classification GENERATED ALWAYS AS (
CASE
    WHEN (type = 'CreditCard'::public.account_type) THEN 'liability'::public.account_classification
    ELSE 'asset'::public.account_classification
END) STORED NOT NULL,
    status public.account_status DEFAULT 'active'::public.account_status NOT NULL,
    disabled_at timestamp with time zone,
    balance numeric DEFAULT 0 NOT NULL,
    cash_balance numeric DEFAULT 0 NOT NULL,
    history_valid_until date,
    exclude_from_reports boolean DEFAULT false NOT NULL,
    enable_category_matcher boolean DEFAULT true NOT NULL,
    apr double precision,
    intro_apr_expires_on date,
    minimum_payment numeric,
    statement_close_day integer,
    due_day integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT accounts_due_day_check CHECK (((due_day >= 1) AND (due_day <= 31))),
    CONSTRAINT accounts_statement_close_day_check CHECK (((statement_close_day >= 1) AND (statement_close_day <= 31)))
);


--
-- Name: balances; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.balances (
    account_id uuid NOT NULL,
    date date NOT NULL,
    balance numeric NOT NULL,
    cash_balance numeric DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: budget_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.budget_categories (
    budget_id uuid NOT NULL,
    category_id uuid NOT NULL,
    budgeted_spending numeric NOT NULL,
    rollover_enabled boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: budgets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.budgets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    month date NOT NULL,
    expected_income numeric,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT budgets_month_check CHECK ((EXTRACT(day FROM month) = (1)::numeric))
);


--
-- Name: categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    parent_id uuid,
    name text NOT NULL,
    color text DEFAULT '#6172F3'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: data_enrichments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.data_enrichments (
    enrichable_type public.enriched_record_type NOT NULL,
    enrichable_id uuid NOT NULL,
    source public.enrichment_source NOT NULL,
    attribute_name text NOT NULL,
    value jsonb,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: ecto_schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ecto_schema_migrations (
    version bigint NOT NULL,
    inserted_at timestamp(0) without time zone
);


--
-- Name: entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    entryable_type public.entry_type NOT NULL,
    entryable_id uuid NOT NULL,
    parent_entry_id uuid,
    import_id uuid,
    external_id text,
    date date NOT NULL,
    amount numeric NOT NULL,
    name text NOT NULL,
    notes text,
    excluded boolean DEFAULT false NOT NULL,
    user_modified boolean DEFAULT false NOT NULL,
    import_locked boolean DEFAULT false NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: holdings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holdings (
    account_id uuid NOT NULL,
    security_id uuid NOT NULL,
    date date NOT NULL,
    qty numeric NOT NULL,
    price numeric NOT NULL,
    amount numeric NOT NULL,
    cost_basis numeric,
    cost_basis_source public.cost_basis_source,
    reported_by_bank boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: imports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.imports (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    rows_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: merchants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.merchants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plaid_id text,
    name text NOT NULL,
    website_url text,
    logo_url text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: oban_jobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.oban_jobs (
    id bigint NOT NULL,
    state public.oban_job_state DEFAULT 'available'::public.oban_job_state NOT NULL,
    queue text DEFAULT 'default'::text NOT NULL,
    worker text NOT NULL,
    args jsonb DEFAULT '{}'::jsonb NOT NULL,
    errors jsonb[] DEFAULT ARRAY[]::jsonb[] NOT NULL,
    attempt integer DEFAULT 0 NOT NULL,
    max_attempts integer DEFAULT 20 NOT NULL,
    inserted_at timestamp without time zone DEFAULT timezone('UTC'::text, now()) NOT NULL,
    scheduled_at timestamp without time zone DEFAULT timezone('UTC'::text, now()) NOT NULL,
    attempted_at timestamp without time zone,
    completed_at timestamp without time zone,
    attempted_by text[],
    discarded_at timestamp without time zone,
    priority integer DEFAULT 0 NOT NULL,
    tags text[] DEFAULT ARRAY[]::text[],
    meta jsonb DEFAULT '{}'::jsonb,
    cancelled_at timestamp without time zone,
    CONSTRAINT attempt_range CHECK (((attempt >= 0) AND (attempt <= max_attempts))),
    CONSTRAINT positive_max_attempts CHECK ((max_attempts > 0)),
    CONSTRAINT queue_length CHECK (((char_length(queue) > 0) AND (char_length(queue) < 128))),
    CONSTRAINT worker_length CHECK (((char_length(worker) > 0) AND (char_length(worker) < 128)))
);


--
-- Name: TABLE oban_jobs; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.oban_jobs IS '14';


--
-- Name: oban_jobs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.oban_jobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: oban_jobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.oban_jobs_id_seq OWNED BY public.oban_jobs.id;


--
-- Name: oban_peers; Type: TABLE; Schema: public; Owner: -
--

CREATE UNLOGGED TABLE public.oban_peers (
    name text NOT NULL,
    node text NOT NULL,
    started_at timestamp without time zone NOT NULL,
    expires_at timestamp without time zone NOT NULL
);


--
-- Name: plaid_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plaid_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plaid_item_id uuid NOT NULL,
    plaid_id text NOT NULL,
    name text NOT NULL,
    mask text,
    plaid_type text NOT NULL,
    plaid_subtype text,
    current_balance numeric,
    available_balance numeric,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: plaid_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plaid_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plaid_id text NOT NULL,
    name text,
    access_token text NOT NULL,
    status public.bank_status DEFAULT 'good'::public.bank_status NOT NULL,
    next_cursor text,
    investments_updated_at text,
    available_products text[] DEFAULT '{}'::text[] NOT NULL,
    billed_products text[] DEFAULT '{}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: rejected_transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rejected_transfers (
    inflow_transaction_id uuid NOT NULL,
    outflow_transaction_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: retirement_plan_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plan_accounts (
    retirement_plan_id uuid NOT NULL,
    account_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: retirement_plan_streams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plan_streams (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    retirement_plan_id uuid NOT NULL,
    kind public.retirement_stream_kind NOT NULL,
    name text NOT NULL,
    annual_amount numeric NOT NULL,
    start_year integer,
    end_year integer,
    indexed boolean DEFAULT true NOT NULL,
    valued_on date NOT NULL,
    source public.retirement_stream_source DEFAULT 'manual'::public.retirement_stream_source NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT retirement_plan_streams_annual_amount_check CHECK ((annual_amount > (0)::numeric)),
    CONSTRAINT retirement_plan_streams_check CHECK ((end_year >= start_year))
);


--
-- Name: retirement_plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.retirement_plans (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    mode public.retirement_mode DEFAULT 'traditional'::public.retirement_mode NOT NULL,
    birth_year integer,
    retirement_date date,
    end_age integer DEFAULT 90 NOT NULL,
    safe_withdrawal_rate double precision DEFAULT 0.04 NOT NULL,
    expected_annual_return double precision DEFAULT 0.05 NOT NULL,
    return_volatility double precision DEFAULT 0.12 NOT NULL,
    inflation_rate double precision DEFAULT 0.03 NOT NULL,
    savings_rate double precision,
    success_target double precision DEFAULT 0.9 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT retirement_plans_birth_year_check CHECK (((birth_year >= 1900) AND (birth_year <= 2100))),
    CONSTRAINT retirement_plans_end_age_check CHECK (((end_age >= 50) AND (end_age <= 120))),
    CONSTRAINT retirement_plans_expected_annual_return_check CHECK (((expected_annual_return > ('-1'::integer)::double precision) AND (expected_annual_return <= (1)::double precision))),
    CONSTRAINT retirement_plans_inflation_rate_check CHECK (((inflation_rate > ('-1'::integer)::double precision) AND (inflation_rate <= (1)::double precision))),
    CONSTRAINT retirement_plans_return_volatility_check CHECK (((return_volatility >= (0)::double precision) AND (return_volatility <= (1)::double precision))),
    CONSTRAINT retirement_plans_safe_withdrawal_rate_check CHECK (((safe_withdrawal_rate > (0)::double precision) AND (safe_withdrawal_rate <= (1)::double precision))),
    CONSTRAINT retirement_plans_savings_rate_check CHECK (((savings_rate >= (0)::double precision) AND (savings_rate <= (1)::double precision))),
    CONSTRAINT retirement_plans_success_target_check CHECK (((success_target > (0)::double precision) AND (success_target <= (1)::double precision)))
);


--
-- Name: rule_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_actions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    rule_id uuid NOT NULL,
    action_type public.rule_action_type NOT NULL,
    value text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: rule_conditions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rule_conditions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    rule_id uuid,
    parent_id uuid,
    condition_type public.rule_condition_type NOT NULL,
    operator public.rule_condition_operator NOT NULL,
    value text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT rule_conditions_check CHECK ((num_nonnulls(rule_id, parent_id) = 1))
);


--
-- Name: rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text,
    active boolean DEFAULT false NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    effective_date date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: securities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.securities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    ticker text NOT NULL,
    exchange_operating_mic text,
    name text,
    offline boolean DEFAULT false NOT NULL,
    failed_fetch_at timestamp with time zone,
    prices_fetched_at timestamp with time zone,
    first_provider_price_on date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: security_prices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_prices (
    security_id uuid NOT NULL,
    date date NOT NULL,
    price numeric NOT NULL,
    provisional boolean DEFAULT false NOT NULL,
    carried_forward boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: security_splits; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.security_splits (
    security_id uuid NOT NULL,
    ex_date date NOT NULL,
    numerator integer NOT NULL,
    denominator integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT security_splits_check CHECK ((numerator <> denominator)),
    CONSTRAINT security_splits_denominator_check CHECK ((denominator > 0)),
    CONSTRAINT security_splits_numerator_check CHECK ((numerator > 0))
);


--
-- Name: trades; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.trades (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    security_id uuid NOT NULL,
    qty numeric NOT NULL,
    price numeric NOT NULL,
    fee numeric DEFAULT 0 NOT NULL,
    investment_activity_label public.investment_activity,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: transactions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    category_id uuid,
    merchant_id uuid,
    kind public.transaction_kind DEFAULT 'standard'::public.transaction_kind NOT NULL,
    investment_activity_label public.investment_activity,
    extra jsonb DEFAULT '{}'::jsonb NOT NULL,
    locked_attributes jsonb DEFAULT '{}'::jsonb NOT NULL,
    rules_checked_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inflow_transaction_id uuid NOT NULL,
    outflow_transaction_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    password_digest text NOT NULL,
    timezone text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: valuations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.valuations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind public.valuation_kind DEFAULT 'reconciliation'::public.valuation_kind NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: oban_jobs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oban_jobs ALTER COLUMN id SET DEFAULT nextval('public.oban_jobs_id_seq'::regclass);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: accounts accounts_plaid_account_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_plaid_account_id_key UNIQUE (plaid_account_id);


--
-- Name: balances balances_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.balances
    ADD CONSTRAINT balances_pkey PRIMARY KEY (account_id, date);


--
-- Name: budget_categories budget_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT budget_categories_pkey PRIMARY KEY (budget_id, category_id);


--
-- Name: budgets budgets_month_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_month_key UNIQUE (month);


--
-- Name: budgets budgets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_pkey PRIMARY KEY (id);


--
-- Name: categories categories_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_name_key UNIQUE (name);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: data_enrichments data_enrichments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.data_enrichments
    ADD CONSTRAINT data_enrichments_pkey PRIMARY KEY (enrichable_id, source, attribute_name);


--
-- Name: ecto_schema_migrations ecto_schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ecto_schema_migrations
    ADD CONSTRAINT ecto_schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: entries entries_account_id_external_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_account_id_external_id_key UNIQUE (account_id, external_id);


--
-- Name: entries entries_entryable_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_entryable_id_key UNIQUE (entryable_id);


--
-- Name: entries entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_pkey PRIMARY KEY (id);


--
-- Name: holdings holdings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_pkey PRIMARY KEY (account_id, security_id, date);


--
-- Name: imports imports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imports
    ADD CONSTRAINT imports_pkey PRIMARY KEY (id);


--
-- Name: merchants merchants_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT merchants_name_key UNIQUE (name);


--
-- Name: merchants merchants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT merchants_pkey PRIMARY KEY (id);


--
-- Name: merchants merchants_plaid_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.merchants
    ADD CONSTRAINT merchants_plaid_id_key UNIQUE (plaid_id);


--
-- Name: oban_jobs non_negative_priority; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.oban_jobs
    ADD CONSTRAINT non_negative_priority CHECK ((priority >= 0)) NOT VALID;


--
-- Name: oban_jobs oban_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oban_jobs
    ADD CONSTRAINT oban_jobs_pkey PRIMARY KEY (id);


--
-- Name: oban_peers oban_peers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.oban_peers
    ADD CONSTRAINT oban_peers_pkey PRIMARY KEY (name);


--
-- Name: plaid_accounts plaid_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_accounts
    ADD CONSTRAINT plaid_accounts_pkey PRIMARY KEY (id);


--
-- Name: plaid_accounts plaid_accounts_plaid_item_id_plaid_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_accounts
    ADD CONSTRAINT plaid_accounts_plaid_item_id_plaid_id_key UNIQUE (plaid_item_id, plaid_id);


--
-- Name: plaid_items plaid_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_items
    ADD CONSTRAINT plaid_items_pkey PRIMARY KEY (id);


--
-- Name: plaid_items plaid_items_plaid_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_items
    ADD CONSTRAINT plaid_items_plaid_id_key UNIQUE (plaid_id);


--
-- Name: rejected_transfers rejected_transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT rejected_transfers_pkey PRIMARY KEY (inflow_transaction_id, outflow_transaction_id);


--
-- Name: retirement_plan_accounts retirement_plan_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT retirement_plan_accounts_pkey PRIMARY KEY (retirement_plan_id, account_id);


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
-- Name: retirement_plans retirement_plans_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plans
    ADD CONSTRAINT retirement_plans_user_id_key UNIQUE (user_id);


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
-- Name: rules rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rules
    ADD CONSTRAINT rules_pkey PRIMARY KEY (id);


--
-- Name: securities securities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.securities
    ADD CONSTRAINT securities_pkey PRIMARY KEY (id);


--
-- Name: security_prices security_prices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_prices
    ADD CONSTRAINT security_prices_pkey PRIMARY KEY (security_id, date);


--
-- Name: security_splits security_splits_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_splits
    ADD CONSTRAINT security_splits_pkey PRIMARY KEY (security_id, ex_date);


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
-- Name: transfers transfers_inflow_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_inflow_transaction_id_key UNIQUE (inflow_transaction_id);


--
-- Name: transfers transfers_outflow_transaction_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_outflow_transaction_id_key UNIQUE (outflow_transaction_id);


--
-- Name: transfers transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_pkey PRIMARY KEY (id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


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
-- Name: entries_account_id_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX entries_account_id_date_idx ON public.entries USING btree (account_id, date);


--
-- Name: entries_parent_entry_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX entries_parent_entry_id_idx ON public.entries USING btree (parent_entry_id) WHERE (parent_entry_id IS NOT NULL);


--
-- Name: oban_jobs_args_index; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oban_jobs_args_index ON public.oban_jobs USING gin (args);


--
-- Name: oban_jobs_meta_index; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oban_jobs_meta_index ON public.oban_jobs USING gin (meta);


--
-- Name: oban_jobs_state_cancelled_at_index; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oban_jobs_state_cancelled_at_index ON public.oban_jobs USING btree (state, cancelled_at);


--
-- Name: oban_jobs_state_discarded_at_index; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oban_jobs_state_discarded_at_index ON public.oban_jobs USING btree (state, discarded_at);


--
-- Name: oban_jobs_state_queue_priority_scheduled_at_id_index; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX oban_jobs_state_queue_priority_scheduled_at_id_index ON public.oban_jobs USING btree (state, queue, priority, scheduled_at, id);


--
-- Name: securities_ticker_exchange_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX securities_ticker_exchange_idx ON public.securities USING btree (upper(ticker), COALESCE(upper(exchange_operating_mic), ''::text));


--
-- Name: transactions_category_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX transactions_category_id_idx ON public.transactions USING btree (category_id);


--
-- Name: accounts accounts_plaid_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_plaid_account_id_fkey FOREIGN KEY (plaid_account_id) REFERENCES public.plaid_accounts(id);


--
-- Name: balances balances_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.balances
    ADD CONSTRAINT balances_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: budget_categories budget_categories_budget_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT budget_categories_budget_id_fkey FOREIGN KEY (budget_id) REFERENCES public.budgets(id) ON DELETE CASCADE;


--
-- Name: budget_categories budget_categories_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.budget_categories
    ADD CONSTRAINT budget_categories_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id);


--
-- Name: categories categories_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.categories(id);


--
-- Name: entries entries_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: entries entries_import_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_import_id_fkey FOREIGN KEY (import_id) REFERENCES public.imports(id);


--
-- Name: entries entries_parent_entry_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.entries
    ADD CONSTRAINT entries_parent_entry_id_fkey FOREIGN KEY (parent_entry_id) REFERENCES public.entries(id) ON DELETE CASCADE;


--
-- Name: holdings holdings_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: holdings holdings_security_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_security_id_fkey FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: imports imports_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.imports
    ADD CONSTRAINT imports_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: plaid_accounts plaid_accounts_plaid_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plaid_accounts
    ADD CONSTRAINT plaid_accounts_plaid_item_id_fkey FOREIGN KEY (plaid_item_id) REFERENCES public.plaid_items(id);


--
-- Name: rejected_transfers rejected_transfers_inflow_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT rejected_transfers_inflow_transaction_id_fkey FOREIGN KEY (inflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: rejected_transfers rejected_transfers_outflow_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rejected_transfers
    ADD CONSTRAINT rejected_transfers_outflow_transaction_id_fkey FOREIGN KEY (outflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: retirement_plan_accounts retirement_plan_accounts_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT retirement_plan_accounts_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.accounts(id) ON DELETE CASCADE;


--
-- Name: retirement_plan_accounts retirement_plan_accounts_retirement_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_accounts
    ADD CONSTRAINT retirement_plan_accounts_retirement_plan_id_fkey FOREIGN KEY (retirement_plan_id) REFERENCES public.retirement_plans(id) ON DELETE CASCADE;


--
-- Name: retirement_plan_streams retirement_plan_streams_retirement_plan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plan_streams
    ADD CONSTRAINT retirement_plan_streams_retirement_plan_id_fkey FOREIGN KEY (retirement_plan_id) REFERENCES public.retirement_plans(id) ON DELETE CASCADE;


--
-- Name: retirement_plans retirement_plans_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.retirement_plans
    ADD CONSTRAINT retirement_plans_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: rule_actions rule_actions_rule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_actions
    ADD CONSTRAINT rule_actions_rule_id_fkey FOREIGN KEY (rule_id) REFERENCES public.rules(id);


--
-- Name: rule_conditions rule_conditions_parent_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_conditions
    ADD CONSTRAINT rule_conditions_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES public.rule_conditions(id);


--
-- Name: rule_conditions rule_conditions_rule_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rule_conditions
    ADD CONSTRAINT rule_conditions_rule_id_fkey FOREIGN KEY (rule_id) REFERENCES public.rules(id);


--
-- Name: security_prices security_prices_security_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_prices
    ADD CONSTRAINT security_prices_security_id_fkey FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: security_splits security_splits_security_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.security_splits
    ADD CONSTRAINT security_splits_security_id_fkey FOREIGN KEY (security_id) REFERENCES public.securities(id) ON DELETE CASCADE;


--
-- Name: trades trades_security_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trades
    ADD CONSTRAINT trades_security_id_fkey FOREIGN KEY (security_id) REFERENCES public.securities(id);


--
-- Name: transactions transactions_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE SET NULL;


--
-- Name: transactions transactions_merchant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_merchant_id_fkey FOREIGN KEY (merchant_id) REFERENCES public.merchants(id);


--
-- Name: transfers transfers_inflow_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_inflow_transaction_id_fkey FOREIGN KEY (inflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- Name: transfers transfers_outflow_transaction_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transfers
    ADD CONSTRAINT transfers_outflow_transaction_id_fkey FOREIGN KEY (outflow_transaction_id) REFERENCES public.transactions(id) ON DELETE CASCADE;


--
-- PostgreSQL database dump complete
--


INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261225000000, now());
INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261225190000, now());
INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261225191000, now());
INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261226000000, now());
INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261226010000, now());
INSERT INTO public.ecto_schema_migrations (version, inserted_at) VALUES (20261226020000, now());
