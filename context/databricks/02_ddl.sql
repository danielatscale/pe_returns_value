-- 02_ddl.sql — pe_returns_value_creation (Databricks SQL / Delta, Unity Catalog)
-- 6 dimensions + 5 facts. Single currency (USD). Quarterly quarter-end snapshots.
--
-- Types: BIGINT ids/counts/years, DECIMAL(18,2) money, DOUBLE ratios/pct/IRR/multiples,
-- STRING text, DATE dates, BOOLEAN flags. PRIMARY KEY declared (informational /
-- NOT ENFORCED on UC; PK cols are NOT NULL). FOREIGN KEYs kept as comments — the
-- AtScale semantic model owns the joins. Facts use liquid clustering (DBR 13.3+).
--
-- Additivity note (drives the AtScale model):
--   * IRR is NON-ADDITIVE across funds; over time treat per-fund IRR as semi-additive
--     (last non-empty over snapshot_date). Pooled IRR across funds is precomputed in
--     fact_fund_performance_rollup (cannot be derived from per-fund IRRs).
--   * NAV, paid-in, cumulative called/distributed, net debt, EV, equity value are
--     BALANCES -> semi-additive (last non-empty over snapshot_date; sum across entities).
--   * TVPI/DPI/RVPI/MOIC are RATIOS -> define as calculated measures from the additive/
--     semi-additive components (they are materialized here for convenience/validation).
--   * revenue, ebitda, operating_profit, cashflow amount are FLOWS -> fully additive.
-- ${CATALOG} / ${SCHEMA} are substituted by load.sh.

-- ============================================================
-- Dimensions
-- ============================================================
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_date (
  date_id      DATE   NOT NULL,
  year_num     BIGINT,
  quarter_num  BIGINT,
  quarter_name STRING,                 -- e.g. 2019-Q3
  year_quarter BIGINT,                 -- e.g. 20193 (sortable)
  month_num    BIGINT,
  is_year_end  BOOLEAN,
  CONSTRAINT dim_date_pk PRIMARY KEY (date_id)
);

CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_sector (
  sector_name              STRING NOT NULL,   -- Warburg Pincus areas of focus
  is_growth_sector         BOOLEAN,
  typical_entry_margin_pct DOUBLE,
  CONSTRAINT dim_sector_pk PRIMARY KEY (sector_name)
);

CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_geography (
  geography_name STRING NOT NULL,      -- North America | Europe | Asia | Latin America
  region         STRING,               -- Americas | EMEA | APAC
  CONSTRAINT dim_geography_pk PRIMARY KEY (geography_name)
);

CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_fund (
  fund_id               BIGINT NOT NULL,
  fund_name             STRING,
  vintage_year          BIGINT,
  strategy              STRING,         -- Buyout & Growth Equity | Real Estate | Capital Solutions
  geography_focus       STRING,         -- Global | Asia | Europe
  committed_capital_usd DECIMAL(18,2),
  inception_date        DATE,
  fund_status           STRING,         -- Investing | Harvesting | Realized
  CONSTRAINT dim_fund_pk PRIMARY KEY (fund_id)
);

CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_portfolio_company (
  company_id     BIGINT NOT NULL,
  company_name   STRING,
  sector_name    STRING,               -- FK -> dim_sector
  geography_name STRING,               -- FK -> dim_geography
  stage          STRING,               -- Growth | Buyout | Late Stage | Platform | Add-on
  company_status STRING,               -- Active | Realized
  entry_date     DATE,
  exit_date      DATE,                  -- NULL while still held
  CONSTRAINT dim_portfolio_company_pk PRIMARY KEY (company_id)
  -- FK (intended): sector_name -> dim_sector, geography_name -> dim_geography
);

CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.dim_deal (
  deal_id                  BIGINT NOT NULL,   -- fund <-> company bridge (one investment)
  fund_id                  BIGINT,
  company_id               BIGINT,
  entry_date               DATE,
  exit_date                DATE,              -- NULL while still held
  deal_status              STRING,            -- Active | Realized
  ownership_pct            DOUBLE,
  invested_capital_usd     DECIMAL(18,2),
  entry_revenue_usd        DECIMAL(18,2),     -- annual, at entry
  entry_ebitda_usd         DECIMAL(18,2),     -- annual, at entry
  entry_ev_ebitda_multiple DOUBLE,
  entry_ev_usd             DECIMAL(18,2),
  entry_net_debt_usd       DECIMAL(18,2),
  entry_equity_usd         DECIMAL(18,2),
  realized_proceeds_usd    DECIMAL(18,2),     -- NULL unless deal_status = Realized
  CONSTRAINT dim_deal_pk PRIMARY KEY (deal_id)
  -- FK (intended): fund_id -> dim_fund, company_id -> dim_portfolio_company
);

-- ============================================================
-- Facts
-- ============================================================
-- Dated LP cash flows (NET of fees/carry). Capital Call amounts are negative,
-- Distribution amounts positive. This is the IRR input: net IRR reconciles to
-- these flows + the terminal NAV in fact_fund_nav.
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.fact_fund_cashflow (
  cashflow_id   BIGINT NOT NULL,
  fund_id       BIGINT,
  cashflow_date DATE,
  flow_type     STRING,               -- Capital Call | Distribution
  amount_usd    DECIMAL(18,2),        -- calls negative, distributions positive (FLOW, additive)
  CONSTRAINT fact_fund_cashflow_pk PRIMARY KEY (cashflow_id)
  -- FK (intended): fund_id -> dim_fund, cashflow_date -> dim_date
)
CLUSTER BY (cashflow_date, fund_id);

-- Quarterly fund balances (semi-additive over time; additive across funds).
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.fact_fund_nav (
  fund_id                    BIGINT,
  snapshot_date              DATE,
  cumulative_called_usd      DECIMAL(18,2),   -- capital deployed (calls only)
  cumulative_fees_usd        DECIMAL(18,2),
  paid_in_capital_usd        DECIMAL(18,2),   -- called + fees (LP outflow basis)
  cumulative_distributed_usd DECIMAL(18,2),   -- net distributions to LPs
  nav_usd                    DECIMAL(18,2),   -- net residual value (semi-additive)
  unfunded_commitment_usd    DECIMAL(18,2),
  CONSTRAINT fact_fund_nav_pk PRIMARY KEY (fund_id, snapshot_date)
  -- FK (intended): fund_id -> dim_fund, snapshot_date -> dim_date
)
CLUSTER BY (snapshot_date, fund_id);

-- Quarterly per-fund performance. IRR precomputed (net from LP flows, gross from
-- deal-level flows). Ratios materialized for convenience — prefer calculated
-- measures over the fact_fund_nav components in the semantic model.
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.fact_fund_performance (
  fund_id       BIGINT,
  snapshot_date DATE,
  irr_net_pct   DOUBLE,               -- net IRR-to-date (semi-additive over time; NON-additive across funds)
  irr_gross_pct DOUBLE,               -- gross IRR-to-date
  moic_gross    DOUBLE,
  tvpi_net      DOUBLE,
  dpi_net       DOUBLE,
  rvpi_net      DOUBLE,
  CONSTRAINT fact_fund_performance_pk PRIMARY KEY (fund_id, snapshot_date)
  -- FK (intended): fund_id -> dim_fund, snapshot_date -> dim_date
)
CLUSTER BY (snapshot_date, fund_id);

-- Precomputed POOLED IRR rollups (Firm / Vintage / Strategy) per quarter. IRR is
-- non-additive across funds, so these are recomputed from the pooled member cash
-- flows — they cannot be derived by aggregating fact_fund_performance.
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.fact_fund_performance_rollup (
  rollup_id                  BIGINT NOT NULL,
  rollup_level               STRING,          -- Firm | Vintage | Strategy
  rollup_key                 STRING,          -- e.g. 'Warburg Pincus (All Funds)', '2019', 'Real Estate'
  snapshot_date              DATE,
  pooled_irr_net_pct         DOUBLE,
  pooled_irr_gross_pct       DOUBLE,
  pooled_tvpi_net            DOUBLE,
  pooled_dpi_net             DOUBLE,
  paid_in_capital_usd        DECIMAL(18,2),
  cumulative_distributed_usd DECIMAL(18,2),
  nav_usd                    DECIMAL(18,2),
  n_funds                    BIGINT,
  CONSTRAINT fact_fund_performance_rollup_pk PRIMARY KEY (rollup_id)
)
CLUSTER BY (snapshot_date, rollup_level);

-- Quarterly portfolio-company financials. revenue/ebitda/operating_profit are
-- period FLOWS (additive); net_debt/EV/equity are BALANCES (semi-additive).
CREATE OR REPLACE TABLE `${CATALOG}`.`${SCHEMA}`.fact_company_financials (
  fin_id               BIGINT NOT NULL,
  company_id           BIGINT,
  snapshot_date        DATE,
  revenue_usd          DECIMAL(18,2),  -- quarterly flow
  ebitda_usd           DECIMAL(18,2),  -- quarterly flow
  operating_profit_usd DECIMAL(18,2),  -- quarterly flow
  net_debt_usd         DECIMAL(18,2),  -- balance (semi-additive)
  ev_ebitda_multiple   DOUBLE,
  enterprise_value_usd DECIMAL(18,2),  -- balance
  equity_value_usd     DECIMAL(18,2),  -- balance
  CONSTRAINT fact_company_financials_pk PRIMARY KEY (fin_id)
  -- FK (intended): company_id -> dim_portfolio_company, snapshot_date -> dim_date
)
CLUSTER BY (snapshot_date, company_id);
