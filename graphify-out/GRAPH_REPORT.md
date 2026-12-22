# Graph Report - t-money-terminal  (2026-12-22)

## Corpus Check
- 172 files · ~103,447 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 26 file(s) not represented in the graph (top: .erb 19, (none) 5, .plist 1)

## Summary
- 913 nodes · 1529 edges · 58 communities (26 shown, 32 thin omitted)
- Extraction: 90% EXTRACTED · 10% INFERRED · 0% AMBIGUOUS · INFERRED: 157 edges (avg confidence: 0.89)
- Token cost: 429,790 input · 0 output

## Community Hubs (Navigation)
- Market Data Service Core
- Analytics and Black-Scholes
- Provider Caches and Correlations
- Dashboard Recommendations Change
- Fidelity Import Pipeline
- Full Buildout Design
- Current OpenSpec Specs
- Refresh Universe and Symbols
- Initial Analysis Change
- IEX Removal and Live Data
- Portfolio Store
- Account and Asset Classification
- Trades Store
- CI Workflow
- Agent Docs Store Architecture
- Chart Frontend (app.js)
- Features Frontend (features.js)
- User Docs and Portfolio Features
- OpenSpec Workflow Prompts
- Alerts Store
- Health Registry and HTTP Client
- Contribution Workflow and Render Contract
- Bloomberg Comparison and Brief
- FRED Macro Service
- Refresh Tracker
- Roadmap TODO
- Notifiers
- Profile Store
- Disk Cache and Misc Notes
- Caching Architecture Docs
- News Service
- Retirement Projection
- Benchmark vs SPY
- Documentation Specs
- Tax-Loss Harvesting
- Refresh Cache Script
- HTTP Client Specs
- Analysis Spec
- Status Line Script

## God Nodes (most connected - your core abstractions)
1. `MarketDataService` - 62 edges
2. `AGENTS.md - Agent Instructions` - 40 edges
3. `README.md - T Money Terminal` - 22 edges
4. `TradesStore` - 19 edges
5. `Analytics::Risk` - 17 edges
6. `PortfolioStore` - 17 edges
7. `Providers::FmpService` - 17 edges
8. `TODO.md - Roadmap` - 17 edges
9. `SymbolIndex` - 16 edges
10. `PortfolioHistory` - 15 edges

## Surprising Connections (you probably didn't know these)
- `Requirement: Historical chart with 1D-5Y period toggle (Chart.js)` --semantically_similar_to--> `Open-source charting library (Chart.js)`  [INFERRED] [semantically similar]
  openspec/changes/archive/2026-04-12-dashboard-recommendations-and-analysis/specs/symbol-analysis-page/spec.md → openspec/changes/archive/2026-04-11-initial-analysis-and-application/design.md
- `opsx:apply prompt` --semantically_similar_to--> `openspec-apply-change skill`  [INFERRED] [semantically similar]
  .github/prompts/opsx-apply.prompt.md → .github/skills/openspec-apply-change/SKILL.md
- `Broker import is the only refresh event` --semantically_similar_to--> `Cache-only render contract`  [INFERRED] [semantically similar]
  README.md → AGENTS.md
- `Cache file location question` --conceptually_related_to--> `Disk cache data/cache/`  [INFERRED]
  public/STUFF.md → AGENTS.md
- `Public free-tier data sources (Tiingo, AV, Finnhub, FMP, Polygon, FRED, NewsAPI, Stooq, Yahoo, EDGAR)` --conceptually_related_to--> `Provider waterfall`  [INFERRED]
  ANALYSIS.md → AGENTS.md

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **Cache-only render enforcement** — agents_cache_only_render_contract, agents_quote_cached, agents_recommendationservice_signal_for, spec_portfolio_perf_spec, agents_load_from_disk [EXTRACTED 1.00]
- **OpenSpec change lifecycle (explore → propose → apply → archive)** — _github_prompts_opsx_explore_prompt_doc, _github_prompts_opsx_propose_prompt_doc, _github_prompts_opsx_apply_prompt_doc, _github_prompts_opsx_archive_prompt_doc [INFERRED 0.85]
- **Planned features depending on account-type aggregation** — todo_roth_conversion_analyzer, todo_rmd_projection, todo_tax_efficient_location, readme_accountclassifier [EXTRACTED 1.00]
- **Analysis page data flow (analyst, profile, historical fetch -> page sections)** — openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_tasks_fetch_analyst_recommendations, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_tasks_fetch_company_profile, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_tasks_fetch_historical, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_specs_symbol_analysis_page_spec_req_analysis_page, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_design_cache_keys_24h [INFERRED 0.85]
- **BUY/SELL/HOLD signal derivation with momentum fallback** — openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_design_analyst_consensus_signal, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_design_momentum_signal_fallback, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_specs_recommendation_engine_spec_req_signal_generation, openspec_changes_archive_2026_04_12_dashboard_recommendations_and_analysis_tasks_signal_for [INFERRED 0.95]
- **Initial PoC capability set** — openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_analysis, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_skeleton_app, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_market_data_integration, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_ux_theming, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_documentation, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_testing, openspec_changes_archive_2026_04_11_initial_analysis_and_application_proposal_makefile_support [EXTRACTED 1.00]
- **Full Application Buildout Capability Specs** — openspec_changes_archive_2026_04_12_full_application_buildout_specs_multi_page_navigation_spec_multi_page_navigation, openspec_changes_archive_2026_04_12_full_application_buildout_specs_realtime_market_data_spec_realtime_market_data, openspec_changes_archive_2026_04_12_full_application_buildout_specs_recommendation_engine_spec_recommendation_engine, openspec_changes_archive_2026_04_12_full_application_buildout_specs_charts_and_visualizations_spec_charts_and_visualizations, openspec_changes_archive_2026_04_12_full_application_buildout_specs_instructions_guide_spec_instructions_guide, openspec_changes_archive_2026_04_12_full_application_buildout_specs_ux_theming_spec_ux_theming, openspec_changes_archive_2026_04_12_full_application_buildout_specs_testing_spec_testing, openspec_changes_archive_2026_04_12_full_application_buildout_specs_documentation_spec_documentation, openspec_changes_archive_2026_04_12_full_application_buildout_specs_makefile_support_spec_makefile_support [EXTRACTED 1.00]
- **Quote Provider Waterfall (Alpha Vantage -> Finnhub -> Yahoo -> mock)** — openspec_changes_archive_2026_04_12_multi_provider_fallback_tasks_fetch_quote, openspec_changes_archive_2026_04_12_multi_provider_fallback_tasks_fetch_from_alpha_vantage, openspec_changes_archive_2026_04_12_multi_provider_fallback_tasks_fetch_from_finnhub, openspec_changes_archive_2026_04_12_multi_provider_fallback_tasks_fetch_from_yahoo, openspec_changes_archive_2026_04_12_multi_provider_fallback_tasks_mock_prices [EXTRACTED 1.00]
- **Cache Summary Consumers (admin page, CLI, footer)** — openspec_changes_cache_observability_design_cache_summary, openspec_changes_cache_observability_specs_cache_status_page_spec_admin_cache_page_requirement, openspec_changes_cache_observability_design_cache_status_script, openspec_changes_cache_observability_design_footer_data_age_indicator [EXTRACTED 1.00]
- **Dashboard Enhancement Features** — openspec_changes_dashboard_enhancements_design_symbol_list_expansion, openspec_changes_dashboard_enhancements_design_symbol_type_classification, openspec_changes_dashboard_enhancements_design_weighted_average_signal_score, openspec_changes_dashboard_enhancements_design_region_pages_shared_partial, openspec_changes_dashboard_enhancements_design_homepage_link [EXTRACTED 1.00]
- **IEX Cloud Removal Spec Deltas** — openspec_changes_archive_2026_04_12_remove_iex_cloud_integrate_alpha_vantage_specs_alpha_vantage_integration_spec_integrate_alpha_vantage_requirement, openspec_changes_archive_2026_04_12_remove_iex_cloud_integrate_alpha_vantage_specs_documentation_spec_documentation_requirement, openspec_changes_archive_2026_04_12_remove_iex_cloud_integrate_alpha_vantage_specs_market_data_integration_spec_market_data_integration_requirement, openspec_changes_archive_2026_04_12_remove_iex_cloud_integrate_alpha_vantage_specs_testing_spec_testing_requirement [EXTRACTED 1.00]
- **Quote provider waterfall with mock fallback** — openspec_specs_alpha_vantage_integration_spec_realtime_quote_requirement, openspec_specs_provider_fallback_chain_spec_ordered_provider_chain, openspec_specs_provider_fallback_chain_spec_quote_normalization, openspec_specs_provider_fallback_chain_spec_finnhub_activation, openspec_specs_market_data_integration_spec_mock_data_fallback [INFERRED 0.85]
- **Symbol analysis page data sources** — openspec_specs_symbol_analysis_page_spec_analyst_consensus_section, openspec_specs_symbol_analysis_page_spec_profile_section, openspec_specs_symbol_analysis_page_spec_historical_price_chart_period_toggle, openspec_specs_finnhub_analyst_data_spec_analyst_recommendation_fetch, openspec_specs_finnhub_analyst_data_spec_company_profile_fetch, openspec_specs_finnhub_analyst_data_spec_historical_candle_fetch, openspec_specs_recommendation_engine_spec_analyst_consensus_signal [INFERRED 0.85]

## Communities (58 total, 32 thin omitted)

### Community 1 - "Analytics and Black-Scholes"
Cohesion: 0.05
Nodes (11): Analytics, Analytics::BlackScholes, Analytics, Analytics::Indicators, Analytics, Analytics::Risk, format_percent(), include?() (+3 more)

### Community 2 - "Provider Caches and Correlations"
Cohesion: 0.07
Nodes (16): CorrelationStore, Providers, Providers::CacheStore, Providers::Throttle, Providers, Providers::EdgarService, Providers, Providers::FmpService (+8 more)

### Community 3 - "Dashboard Recommendations Change"
Cohesion: 0.07
Nodes (44): 24h TTL cache keys (analyst:, profile:, candle:), Design: Dashboard Recommendations and Analysis, Dashboard Market Signals section, /recommendations 301 redirect to /dashboard, Finnhub /stock/candle endpoint, Finnhub /stock/profile2 endpoint, Finnhub /stock/recommendation endpoint, Yahoo Finance v8/finance/chart endpoint (+36 more)

### Community 4 - "Fidelity Import Pipeline"
Cohesion: 0.07
Nodes (7): FidelityImporter, HistoricalPrefetcher, ImportSnapshotStore, PortfolioDiff, snap(), write_snapshot(), write_snapshot()

### Community 5 - "Full Buildout Design"
Cohesion: 0.07
Nodes (36): Chart.js (with chartjs-chart-financial), Full Application Buildout Design, Full Application Buildout Proposal, Rich Charts and Visualizations Requirement, Comprehensive Documentation Requirement, Instructions.md User Guide Requirement, Makefile Setup and Maintenance Requirement, Multi-page Navigation Requirement (+28 more)

### Community 6 - "Current OpenSpec Specs"
Cohesion: 0.06
Nodes (45): Alpha Vantage Integration Spec, Chart.js, Charts and Visualizations Spec, Price history line chart, Volume bar chart, Dev Server Spec, rerun auto-reloading dev server (make dev), Finnhub analyst recommendation fetch (/stock/recommendation) (+37 more)

### Community 7 - "Refresh Universe and Symbols"
Cohesion: 0.09
Nodes (10): RefreshUniverse, SymbolIndex, WatchlistStore, log(), market_hours?(), run_alerts(), run_analyst(), run_macro() (+2 more)

### Community 8 - "Initial Analysis Change"
Cohesion: 0.07
Nodes (36): Apple-like clean UI with light/dark mode, Reimagined Bloomberg Terminal (open-source PoC), Design: Initial Analysis and Application, Open questions: free data APIs, charting library, React frontend, Open-source charting library (Chart.js), Capability: analysis, Proposal: Initial Analysis and Application, Capability: documentation (+28 more)

### Community 9 - "IEX Removal and Live Data"
Cohesion: 0.07
Nodes (26): Proposal: Remove IEX Cloud, Integrate Alpha Vantage, Requirement: Integrate Alpha Vantage for Real-Time Data, Requirement: Documentation References Only Alpha Vantage, Requirement: Market Data Integration Without IEX Cloud, Requirement: Tests Cover Alpha Vantage, Not IEX Cloud, Tasks: Remove IEX Cloud / Alpha Vantage Integration, MOCK_PRICES Fallback, Proposal: rerun Dev Server and Live Data (+18 more)

### Community 10 - "Portfolio Store"
Cohesion: 0.11
Nodes (3): PortfolioStore, TaxHarvester, TaxLot

### Community 11 - "Account and Asset Classification"
Cohesion: 0.10
Nodes (4): AccountClassifier, AssetClassMapper, ExpenseRatioMap, PortfolioHistory

### Community 13 - "CI Workflow"
Cohesion: 0.08
Nodes (24): concurrency, cancel-in-progress, group, RACK_ENV, jobs, test, name, on (+16 more)

### Community 14 - "Agent Docs Store Architecture"
Cohesion: 0.15
Nodes (19): AlertsStore, .credentials file, AGENTS.md - Agent Instructions, FidelityImporter, HistoricalPrefetcher, ImportSnapshotStore, Multi-lot positions with FIFO close, PortfolioStore (+11 more)

### Community 15 - "Chart Frontend (app.js)"
Cohesion: 0.16
Nodes (10): baseChartOptions(), chartPalette(), destroyHistoricalChart(), isDarkMode(), mapCandles(), mapHistogram(), mapLine(), mapVolume() (+2 more)

### Community 16 - "Features Frontend (features.js)"
Cohesion: 0.17
Nodes (14): initAlerts(), refresh(), render(), initCompare(), initSymbolSearch(), discover(), go(), hide() (+6 more)

### Community 17 - "User Docs and Portfolio Features"
Cohesion: 0.16
Nodes (15): DEVELOPER.md - Developer Guide pointer, Cache refresh actions, Instructions.md - User how-to, Price alerts + Notifiers, Analytics::Benchmark (vs SPY), AssetClassMapper, README.md - T Money Terminal, Portfolio drift view (+7 more)

### Community 18 - "OpenSpec Workflow Prompts"
Cohesion: 0.26
Nodes (12): opsx:apply prompt, openspec CLI, Archive to openspec/changes/archive/YYYY-MM-DD-<name>, Delta spec sync (openspec-sync-specs), opsx:archive prompt, opsx:explore prompt, opsx:propose prompt, OpenSpec change (proposal/design/tasks) (+4 more)

### Community 20 - "Health Registry and HTTP Client"
Cohesion: 0.20
Nodes (3): HealthRegistry, Providers, Providers::HttpClient

### Community 21 - "Contribution Workflow and Render Contract"
Cohesion: 0.15
Nodes (5): GitHub Actions CI (ci.yml), MarketDataService.quote_cached, Branch naming outten/TODO-NNN, Commit message style (Tests: line, Co-Authored-By), CONTRIBUTING.md - PR workflow

### Community 22 - "Bloomberg Comparison and Brief"
Cohesion: 0.20
Nodes (10): Bloomberg Terminal, ANALYSIS.md - Bloomberg comparison, Polygon paid tier (~$30/mo), Public free-tier data sources (Tiingo, AV, Finnhub, FMP, Polygon, FRED, NewsAPI, Stooq, Yahoo, EDGAR), Light/Dark mode toggle, Apple-like UX + light/dark toggle, SPEC.md - Original brief, Future buy/sell system integration (+2 more)

### Community 25 - "Roadmap TODO"
Cohesion: 0.22
Nodes (9): AccountClassifier, G. Dashboard concurrent fetch, TODO.md - Roadmap, P. EDGAR filings panel, R. Annual income / dividend forecast, V. RMD projection at 73, U. Roth conversion window analyzer, Shipped PRs #1-#19 (+1 more)

### Community 28 - "Disk Cache and Misc Notes"
Cohesion: 0.25
Nodes (7): Disk cache data/cache/, RecommendationService.signal_for(cached_only:), Recommendation heuristic (analyst consensus / momentum), Cache file location question, Dashboard enhancements (top N, symbol type, weighted signal), STUFF.md - Random todo notes, Skim mode resets to page 1 bug

### Community 29 - "Caching Architecture Docs"
Cohesion: 0.25
Nodes (4): HealthRegistry, MarketDataService, J. MarketDataService refactor, Tiingo single-bar 0.0% bug fix (PR #18)

### Community 33 - "Documentation Specs"
Cohesion: 0.33
Nodes (6): DEVELOPER.md, Documentation Spec, Instructions.md, README.md, Instructions Guide Spec, Instructions.md user guide

### Community 34 - "Tax-Loss Harvesting"
Cohesion: 0.50
Nodes (4): ProfileStore, TaxHarvester, Risk-tolerance harvest thresholds, Tax-loss harvesting page

### Community 38 - "Analysis Spec"
Cohesion: 0.67
Nodes (3): ANALYSIS.md, Analysis Spec (Bloomberg comparison), Bloomberg Terminal

## Knowledge Gaps
- **60 isolated node(s):** `.rerun config (no # comments)`, `.credentials file`, `Pure-Ruby analytics (indicators, risk, Black-Scholes)`, `TradingView lightweight-charts 4-pane chart`, `ExpenseRatioMap` (+55 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 215 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **32 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `MarketDataService` connect `Market Data Service Core` to `Analytics and Black-Scholes`, `Refresh Universe and Symbols`?**
  _High betweenness centrality (0.071) - this node is a cross-community bridge._
- **What connects `.rerun config (no # comments)`, `.credentials file`, `Pure-Ruby analytics (indicators, risk, Black-Scholes)` to the rest of the system?**
  _60 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `Market Data Service Core` be split into smaller, more focused modules?**
  _Cohesion score 0.06720321931589537 - nodes in this community are weakly interconnected._
- **Why does `ImportSnapshotStore` connect `Fidelity Import Pipeline` to `Portfolio Store`, `Account and Asset Classification`?**
  _High betweenness centrality (0.042) - this node is a cross-community bridge._
- **Should `Analytics and Black-Scholes` be split into smaller, more focused modules?**
  _Cohesion score 0.05314685314685315 - nodes in this community are weakly interconnected._
- **Why does `PortfolioStore` connect `Portfolio Store` to `Fidelity Import Pipeline`, `Refresh Universe and Symbols`?**
  _High betweenness centrality (0.033) - this node is a cross-community bridge._
- **Should `Provider Caches and Correlations` be split into smaller, more focused modules?**
  _Cohesion score 0.06758832565284179 - nodes in this community are weakly interconnected._