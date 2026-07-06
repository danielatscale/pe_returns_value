# pe_returns_value_creation — Fund Returns & Portfolio Value Creation

A conversational-BI / semantic-layer demo dataset for a **global private-equity /
growth-investing firm** (built for a Warburg Pincus context). Investment
professionals, IR, and finance ask natural-language questions about fund returns
(IRR, MOIC, TVPI, DPI, RVPI), capital calls and distributions, NAV, and the
operating value creation happening inside portfolio companies. The semantic layer
answers them off this two-grain star schema. Synthetic, deterministic (seed 42),
single currency (USD), **54 quarter-end snapshots, 2013-Q1 .. 2026-Q2**.

Target warehouse: **Databricks (Unity Catalog)** — `SE_LIBRARY.pe_returns_value_creation`.

## Scenario

Fifteen funds across three strategies (**Buyout & Growth Equity**, **Real Estate**,
**Capital Solutions**) and vintages **2013–2023**, ~$92.5B committed. Older vintages
are fully realized or harvesting; recent vintages are still investing (the J-curve).
Each fund holds a set of portfolio companies (209 companies / deals across ten
Warburg Pincus areas of focus and four geographies), tracked quarterly for revenue,
EBITDA, operating profit, leverage, and valuation from entry through exit or the
current quarter. The firm-wide book at 2026-Q2 is ~$94.8B NAV with ~$118.7B already
distributed — a mature, multi-vintage portfolio that makes the returns *and* value-
creation questions interesting.

## The IRR modeling decision (read this first)

IRR is not an additive measure — it is the discount rate that zeroes the NPV of a
dated cash-flow stream, found by iteration, not a SUM. This bundle supports it two
ways, deliberately:

1. **The inputs are in the data.** `fact_fund_cashflow` holds the dated **net LP**
   capital calls (negative) and distributions (positive); the ending balance is
   `fact_fund_nav.nav_usd`. Net IRR reconciles to these flows plus the terminal NAV.
2. **IRR is pre-computed and stored** quarterly per fund in `fact_fund_performance`
   (`irr_net_pct`, `irr_gross_pct`), because a SQL semantic layer cannot iterate to
   solve XIRR at query time. Gross IRR comes from the deal-level (pre-fee/carry) flows.

Additivity guidance for the AtScale model:

- **IRR** is **semi-additive over time** (use `last non-empty` over `snapshot_date` to
  get a fund's current IRR and to trend it) and **non-additive across funds**. Pooled
  IRR across funds is therefore **pre-computed** in `fact_fund_performance_rollup`
  (Firm / Vintage / Strategy) — it cannot be derived by averaging per-fund IRRs.
- **NAV, paid-in, cumulative called/distributed, net debt, EV, equity value** are
  **balances → semi-additive** (`last non-empty` over the snapshot date; sum across
  entities).
- **TVPI / DPI / RVPI / MOIC** are **ratios** — best defined as **calculated measures**
  over the additive/semi-additive components (they are materialized here for
  convenience and validation).
- **Revenue, EBITDA, operating profit, cash-flow amount** are **flows → fully additive**.

## Brief NLQs (the questions the demo must answer)

1. **Net IRR by vintage year — gross vs net.** (+ pooled Firm / Strategy / Vintage IRR)
2. **TVPI / MOIC by fund, and the DPI vs RVPI split.**
3. **Called vs committed capital, and cumulative distributions, by fund.**
4. **NAV trend by fund across quarters.**
5. **EBITDA and revenue growth by sector across the active portfolio.**
6. **Revenue CAGR since entry, by hold-period (entry) vintage.**
7. **Share of value creation from operating-profit growth vs multiple expansion.**
8. **For each fund, net IRR alongside the EBITDA growth of its portfolio companies.**
9. **Top sectors by contribution to realized gains.**

## Engineered narratives (baked into the data, seed 42)

- **The J-curve (NLQ 1/2/3).** Mature 2015–2019 vintages show net IRR ~14–20% with
  DPI climbing toward ~2.4x; recent 2022–2023 vintages sit low on DPI (~0.06–0.23) with
  most value still unrealized (high RVPI). Net IRR runs ~3–5 pts below gross throughout
  (management fees + 20% carry over an 8% pref).
- **Firm & strategy pooled returns (NLQ 1b).** Firm pooled **net IRR ~16.3% / gross
  ~20.9%**, TVPI ~2.19x, DPI ~1.22x. Buyout & Growth Equity (~17% net) outperforms
  Capital Solutions (~12%) and Real Estate (~9.5%).
- **~60% of value creation from operating-profit growth (NLQ 7).** The value-creation
  bridge across active deals attributes **~62%** to EBITDA (operating-profit) growth,
  ~16% to multiple expansion, ~22% to debt paydown — matching Warburg Pincus's stated
  "~60% of value created from increasing operating profits."
- **Sector growth spread (NLQ 5/8).** Technology grows EBITDA fastest (~130%+ entry→
  current), then Healthcare / Energy Transition / Business Services; Financial Services
  and Real Estate grow slowest. A fund's net IRR tracks its portfolio's EBITDA growth.
- **Realized-gains concentration (NLQ 9).** Technology, Healthcare, and Financial
  Services contribute the largest realized gains (proceeds − invested) across exited deals.

## Grain

| Table | Grain |
|---|---|
| `fact_fund_cashflow` | one row per fund × cash-flow event (net LP call / distribution) |
| `fact_fund_nav` | one row per fund × quarter-end (balances: called, paid-in, distributed, NAV) |
| `fact_fund_performance` | one row per fund × quarter-end (IRR gross/net, MOIC, TVPI, DPI, RVPI) |
| `fact_fund_performance_rollup` | one row per rollup (Firm/Vintage/Strategy) × quarter-end (pooled IRR) |
| `fact_company_financials` | one row per portfolio company × quarter-end (revenue, EBITDA, op profit, net debt, EV, equity) |

Conformed dimensions: `dim_date` (quarterly), `dim_fund`, `dim_portfolio_company`,
`dim_sector`, `dim_geography`, and `dim_deal` (the fund↔company bridge carrying entry
economics and realized proceeds).

## Aggregate shape (seed 42, current quarter 2026-06-30)

- Funds 15 (vintages 2013–2023); portfolio companies 209 (Active 111 / Realized 98);
  deals 209.
- Committed ~$92.5B; paid-in ~$97.4B; distributed ~$118.7B; NAV ~$94.8B.
- Firm pooled net IRR 16.27% / gross 20.93%; TVPI 2.19x; DPI 1.22x.
- Row counts: cashflow 814; nav 498; performance 498; performance_rollup 570;
  company_financials 3,725.

## Known limitations

- **Fund cash flows and company financials are modeled consistently in aggregate but
  not reconciled deal-by-deal** — a fund's NAV is not the exact sum of its companies'
  equity values (a demo simplification; the two grains share strategy/sector drivers so
  they move together).
- **Net IRR is derived from modeled net LP flows**; the fee/carry model (1.75% mgmt fee,
  20% carry over an 8% pref) is a simplification, not a full waterfall.
- **Gross IRR uses deal-level (pre-fee/carry) flows**; gross NAV in the pooled rollup is
  an approximation of residual gross value.
- Single currency (USD), no FX. Quarterly snapshots, not a daily cash-flow ledger.
- TTM company metrics annualize the trailing ≤4 quarters (run-rate) so recently entered
  companies are comparable; very new entries (<1 year held) carry more estimation noise.
- Fund names, company names, and figures are fully synthetic and illustrative.
