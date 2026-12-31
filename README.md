<p align="center"><img src="docs/readme-banner.svg?v=type-20261017b" alt="SukukLab: Fixed-income analytics for sukuk, in Julia" width="1200"></p>

<h1 align="center">SukukLab</h1>

<p align="center">
  <a href="https://github.com/FaiyazEnayet/sukuklab/actions/workflows/ci.yml"><img src="https://github.com/FaiyazEnayet/sukuklab/actions/workflows/ci.yml/badge.svg?label=CI&labelColor=24292f" alt="CI"></a>
  <img src="https://img.shields.io/badge/license-MIT-765b20?labelColor=24292f" alt="License: MIT">
  <img src="https://img.shields.io/badge/Julia-1.10%2B-9558B2?labelColor=24292f" alt="Julia 1.10+">
</p>

<p align="center">
  <a href="https://faiyazenayet.github.io/sukuklab/docs/dashboard.html"><img src="https://img.shields.io/badge/Open-Dashboard-765b20?style=for-the-badge&labelColor=f4edda" alt="Open Dashboard"></a>
  <a href="#live-interactive-demo"><img src="https://img.shields.io/badge/Explore-Notebook-15365e?style=for-the-badge&labelColor=f4edda" alt="Explore Notebook"></a>
  <a href="#quick-start"><img src="https://img.shields.io/badge/Run-Locally-516278?style=for-the-badge&labelColor=f4edda" alt="Run Locally"></a>
</p>

Fixed-income analytics for sukuk, in Julia. One clean library for the instruments: price a fixed-profit-rate sukuk from its cash flows, build a profit-rate curve from published auction results, and measure duration and convexity the way a portfolio manager would. Cash flows, curves, and risk. 

<p align="center"><a href="https://faiyazenayet.github.io/sukuklab/docs/dashboard.html"><img src="docs/demo.gif" alt="Dated UAE retail T-Sukuk yield sensitivity with full, accrued and clean pricing."></a></p>

## Quick start

```julia
using SukukLab, Dates

t = SukukTerms("UAE retail T-Sukuk 2031", 1000.0, 0.0506,
               Date(2026, 9, 30), Date(2031, 9, 30), 2, "ijara")
cfs = payment_schedule(t)          # 10 dated cash flows
y = ytm_from_price(cfs, 1000.0, Date(2026, 10, 10))
macaulay_duration(cfs, y, Date(2026, 10, 10))   # 4.4541 years
```

Clone the repo (`git clone https://github.com/FaiyazEnayet/sukuklab.git`), then `] instantiate` in Julia 1.10 or newer. `] test` runs the suite. `julia --project=. examples/demo.jl` runs the full demo on real published terms.

Run a single-command smoke test from the repository root:

```bash
julia --project=. -e 'using SukukLab, Dates; t = SukukTerms("UAE retail T-Sukuk 2031", 1000.0, 0.0506, Date(2026, 9, 30), Date(2031, 9, 30), 2, "ijara"); cfs = payment_schedule(t); settle = Date(2026, 10, 10); y = ytm_from_price(cfs, 1000.0, settle); println("YTM: ", round(100y; digits=4), "%  MacD: ", round(macaulay_duration(cfs, y, settle); digits=4), "y  ModD: ", round(modified_duration(cfs, y, settle); digits=4), "y  DV01: ", round(dv01(cfs, y, settle); digits=4))'
```

## Live interactive demo

`notebook.jl` is a Pluto notebook that tours the toolkit: sliders for profit rate, market yield, maturity and face value with live price and YTM; an ijara/murabaha/wakala picker showing each cash-flow schedule; a bootstrapped curve plot that updates as you move the auction rates.

```julia
using Pluto
Pluto.run(notebook="notebook.jl")
```

No Julia handy? [Open the dashboard](https://faiyazenayet.github.io/sukuklab/docs/dashboard.html). It presents the sourced IILM series record, calibrated short curve, and the UAE retail T-Sukuk's dated cash-flow valuation. Its yield control reprices the recorded cash flows locally. Serve the `docs/` folder from any static host (GitHub Pages works) to put it online.

Rebuild the README animation with `python examples/make_presentation_gif.py` after installing `portfolio_ui/requirements-gif.txt`. It reads the canonical Julia price sweep and shows full price, accrued profit and clean price at the recorded settlement.

## How the pieces fit

```mermaid
flowchart LR
    A["SukukTerms<br/>face, profit rate, dates, structure"] --> B["cashflows.jl<br/>payment_schedule()"]
    B --> C["CashFlow list"]
    C --> D["analytics.jl<br/>price, YTM, duration,<br/>convexity, DV01, shifts"]
    E["IILM auction JSON<br/>sourced series record"] --> M["marketdata.jl<br/>load_auction_record()"]
    M --> F["curve.jl<br/>bootstrap()"]
    F --> G["ZeroCurve<br/>discount, forwards, par rates"]
    C --> H["portfolio.jl<br/>value-weighted yield,<br/>duration, convexity"]
```

| File | What it does |
|---|---|
| `src/SukukLab.jl` | Package entry point. Re-exports everything. |
| `src/sukuk.jl` | Closed-form pricing and yield to maturity for plain fixed-profit-rate sukuk. |
| `src/cashflows.jl` | Distribution schedules for ijara, murabaha and wakala structures, bullet and installment shapes, generated from the contractual anchor with explicit regular and stub periods, 30/360 and Actual/365 day counts, accrued profit. |
| `src/curve.jl` | Zero profit-rate curves, discount factors, forward rates, par rates, bootstrapping from market instruments. |
| `src/marketdata.jl` | Validated loader for published auction records: series and ISIN identifiers, actual issue and maturity dates, provenance and quotes, and model pricing under the record's named rate convention. |
| `src/analytics.jl` | Yield to maturity, full/accrued/clean price decomposition, current yield, Macaulay and modified duration, convexity, DV01, parallel shift repricing, and Z-spread over the curve from a full or clean price. |
| `src/portfolio.jl` | Market-value-weighted yield, duration and convexity across holdings, plus the position layer: dated cash-flow aggregation, portfolio full value and IRR, curve exposures and exact zero-curve scenario repricing, with sourced currency conversion. |
| `src/immunization.jl` | Liability immunization: cheapest long-only portfolio funding dated liabilities, matching present value and parallel DV01 exactly, key-rate DV01 within a stated tolerance band per pillar, and dollar convexity at or above the liability convexity, solved by a primal-dual interior-point quadratic program on LinearAlgebra alone, with exact repricing surplus under parallel shifts and twists and named infeasibility when no shelf portfolio can match. |
| `src/ladder.jl` | Portfolio ladder over named long holdings: maturity buckets by calendar year including empty years, a dated cash-flow calendar splitting profit from principal, annual receipt totals, concentration by issuer and by bucket with HHI and effective count, and a yield, duration, convexity, weighted average maturity and weighted average life summary reconciled to the same per-holding receipts. |
| `src/numerics.jl` | Reliable root solvers with typed outcomes and BigFloat reference prices and yields. |
| `src/interpolation.jl` | Interpolation methods as explicit types: linear zero rates, linear log discounts and the Hagan-West monotone-convex forward challenger. |
| `src/curve_models.jl` | Curve models pairing pillars with an interpolation method, and the curve family comparison across methods. |
| `src/quote_risk.jl` | Quote-aware risk: calibration residual Jacobians and sensitivities through recalibration. |
| `src/curve_risk.jl` | Curve-node risk attribution with analytic node sensitivities checked against the full reprice. |
| `src/reports.jl` | Calibration consistency reporting: a reproducible text, CSV and JSON evidence ledger separating fitted instruments from unobserved maturities. |
| `src/provenance.jl` | Convention uncertainty: source terms with observed, assumed and unknown fields, per-instrument data lineage, ambiguity inventory, and a sensitivity study that separates numerical tolerance from the assumption-driven output range. |

Ijara, murabaha and wakala are named here as financial mechanics. An ijara sukuk pays lease-based periodic distributions with principal at maturity. A murabaha sukuk reflects a deferred sale: cost plus agreed profit, paid as a bullet or in installments. A wakala sukuk pays distributions from an agency-managed pool. The library models the cash-flow shapes that follow from each structure, keeping each structure tied directly to the cash flows it creates.

## Measured results

Every number here is computed by the package from the archived inputs and recorded in the canonical results file `examples/results.json`; the test suite recomputes them and checks the quoted values against it.

One file carries all of it. The canonical results file follows the versioned schema `sukuklab/results/1` and is computed by the Julia package alone, so Julia is the single analytics authority for both renderers: the dashboard snapshot and the price chart are rendered from its exported values rather than recomputed. Alongside the curve and valuation values it exports the playground pricing, the three cash-flow structures (ijara, murabaha and wakala schedules), and the UAE price sweep, and it records the generating Julia version (1.13) and the IILM source dates.

Real published data from a bootstrapped short end zero curve: the IILM short-term sukuk auction of January 2026, clearing at 3.81% (1m), 3.84% (3m), 3.82% (6m) and 3.45% (12m). The four series were issued on 2026-01-15 and mature on their actual published dates, so the curve anchors on the issue date and each pillar sits at its real time to maturity. The curve recovers every auction point exactly, as a bootstrap should:

| Pillar | Zero rate |
|---|---|
| 0.112y | 3.8019% |
| 0.230y | 3.8231% |
| 0.518y | 3.7827% |
| 0.997y | 3.3920% |

The 6m to 12m forward rate is 2.9987%. The published 12m clearing rate sat below the 6m rate, and the curve keeps that shape.

The analytics run on real published terms: the UAE sovereign retail T-Sukuk, 5-year, 5.06% annual, semi-annual, maturing 2031-09-30. Valued at settlement 2026-10-10, ten days after the 2026-09-30 distribution: the full price is 1000 on 1000 face, of which 1.41 is profit accrued since that distribution, so the clean price is 998.59. YTM 5.089%, Macaulay duration 4.4541y, modified duration 4.3436y, convexity 22.3272, DV01 0.4344 per 1000 face. A 100bp parallel rise reprices the full price to 957.66.

The portfolio demo uses three illustrative holdings and is labeled synthetic in the script: value 99,800, weighted YTM 5.8005%, weighted duration 2.762y, weighted convexity 10.5031.

The portfolio ladder turns named holdings into the maturity and receipt view of the same portfolio. On the three-holding illustrative fixture in the test suite (16,000 face across 2027, 2028 and 2030 maturities, quoted values summing to 15,820), the buckets run contiguously through the empty 2029 year, remaining receipts split into 1,600 profit and 16,000 principal, the portfolio yield from the aggregate receipts is 4.8129% against a value-weighted average yield of 5.0521%, weighted average maturity is 2.3757y against a weighted average life of 2.3442y, and issuer concentration is an HHI of 0.7772, an effective count of 1.29 issuers. Bucket sums, calendar sums and portfolio totals reconcile exactly, in the tests and by construction.

Liability immunization runs the portfolio question in reverse: given dated payments that must be made and a shelf of candidate sukuk, `immunize` builds the cheapest long-only portfolio funding them. Present value and parallel DV01 match the liabilities exactly, key-rate DV01 at every pillar matches within a stated tolerance band (exact pillar equality is generally impossible, since coupon candidates always carry short-pillar exposure a bullet liability does not), and dollar convexity sits at or above the liability convexity so large parallel moves leave a surplus. On the illustrative fixture in the test suite, liabilities of 20,000 in three years and 30,000 in five years (present value 41,529) against a six-name shelf from one to ten years fund at 28.9% in the three-year, 67.2% in the five-year, 1.2% in the seven-year and 2.7% in the ten-year, with the largest key-rate residual 8.4% of parallel DV01 and exact repricing surplus positive under parallel shifts of 50 to 200 basis points in both directions. A five-year candidate quoted 40 per 1,000 face cheap to the curve cuts the funding cost to 40,407, a saving of 1,122 against liability value. When no long-only portfolio on the shelf can match, the result reports infeasibility with the blocking condition named instead of relaxing a constraint quietly.

<p align="center"><img src="docs/immunization.png" alt="Liability immunization optimal shelf weights and parallel shift repricing surplus" width="900"></p>

```julia
using SukukLab, Dates

settle = Date(2026, 1, 15)
curve = ZeroCurve(settle, [0.5, 1.0, 2.0, 3.0, 5.0, 7.0, 10.0],
                  [0.038, 0.039, 0.041, 0.043, 0.045, 0.047, 0.048])
ctx = ValuationContext(settle, curve)
shelf = [Position(SukukTerms("$(y)y", 1000.0, c, settle, settle + Year(y), 2, "ijara"), 1.0, settle, "USD")
         for (y, c) in [(1, 0.04), (2, 0.04), (3, 0.045), (5, 0.045), (7, 0.05), (10, 0.05)]]
liabilities = [CashFlow(settle + Year(3), 20000.0), CashFlow(settle + Year(5), 30000.0)]

res = immunize(liabilities, shelf, ctx)   # :optimal, PV 41,529, max KR-DV01 residual 8.4%
```

The full suite is 2416 tests, all passing: pricing and yield roundtrips, schedule shapes and day counts, anchor-generated month-end and leap-day schedules with explicit stub periods, the bond-basis 30/360 reference values (including a February-end to February-end span across a leap day), a seven-month semiannual instrument whose one-month final stub pays its 30/360 fraction, full/accrued/clean price decomposition and clean-price yield roundtrips, accrued profit running to the adjusted payment date under declared business-day conventions so the clean price stays continuous across a payment weekend, curve interpolation and bootstrap recovery on a synthetic flat curve, bootstrap on the real IILM auction, curve pillar and quote validation with calibration diagnostics (flat, non-flat, between-pillar, steep and infeasible quote sets repriced against independently computed prices), the published-terms IILM reconstruction fixture with its loader validation, duration against finite differences, convexity sign, DV01 against a 1bp reprice, settlement-aware pricing through a typed valuation context with key-rate DV01 by pillar bumps, batched curve pricing with preallocated schedules cross-checked against an independent high-precision oracle, portfolio weighting, the portfolio cash-flow engine with single-instrument identities, dated receipt aggregation, portfolio IRR against the labeled value-weighted average yield, quantity and sourced-currency valuation identities, curve exposures, and adverse and beneficial zero-curve scenarios checked against independent discounting, and portfolio stress scenarios under curve twists and a stylized hazard/recovery overlay, with losses attributed to the curve move, the modeled credit component and their interaction, and curve-node risk attribution from full cash flows with analytic node sensitivities checked against central finite differences and the full reprice kept as ground truth for finite shocks, and reliable root solvers with adaptive bracketing, typed solve outcomes and BigFloat reference checks, calibration consistency reporting with a reproducible text/CSV/JSON evidence ledger that separates fitted instruments from unobserved long maturities and tracks exact-fit infeasibility and quote conflicts, and the curve family comparison across linear-zero, log-discount and Hagan-West monotone-convex interpolation, checked against an independent oracle and published reference values, and convention uncertainty with per-instrument data lineage, an ambiguity inventory and an error budget that separates numerical tolerance from the assumption-driven range, including the zero-residual counterexample where two assumed conventions calibrate exactly and still price a target instrument differently, and finite-input refusal across pricing and the foundational constructors, where a NaN yield is refused instead of returning the overflow answer, and par-rate refusal of an off-grid maturity instead of a rounded period count that counts a distribution after maturity, and yield to call and yield to worst over a declared redemption schedule, where premium paper binds at the redemption date and par paper collapses to the maturity yield, and Z-spread over the curve checked against independent discounting on flat and sloped curves and on the real IILM curve, where the UAE T-Sukuk at par sits about 167 basis points over the extrapolated curve, and the portfolio ladder with contiguous maturity buckets including empty years, a profit and principal cash-flow calendar reconciled against per-holding receipts and the aggregate cash flows, issuer and bucket concentration with HHI, business-day adjustment across year boundaries, and liability immunization matching present value and parallel DV01 exactly with key-rate tolerance bands, a convexity floor, cheapest funding at market quotes, share caps, sourced-currency candidates and named infeasibility, and audit regressions refusing non-finite curve times, an empty curve and caller mutation of curve pillars, and non-finite holdings, non-positive clean quotes, duplicated currency conversions and silent type coercion in the foundational constructors. The suite also guards the scope of the library itself: every source file under `src/` must be included by the package entry point, the package version must match the latest CHANGELOG release heading, and the canonical results file must match a fresh recomputation.

## Reproducing the results

From a clean checkout, with Julia 1.13 (the version pinned in CI and recorded in `examples/results.json`; the package declares compatibility with Julia 1.10 and newer):

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
julia --project=. examples/demo.jl
julia --project=. examples/make_results.jl
julia --project=. examples/make_dashboard.jl
julia --project=. examples/make_iilm_residuals.jl
julia --project=. examples/make_consistency_report.jl
julia --project=. examples/make_curve_family_report.jl
python3 test/check_parity.py
```

The demo recomputes every number in Measured results from the archived inputs. `make_results.jl` regenerates the canonical results file (`examples/results.json`) and the shared valuation fixtures (`test/fixtures/valuation_parity.json`) from the package alone; CI fails if the checked-in files differ from a fresh regeneration. `make_dashboard.jl` renders the playground snapshot from the canonical results file and then runs the Python presentation step that produces `docs/dashboard.html`. `make_iilm_residuals.jl` regenerates the IILM pricing-residual report (`examples/iilm_residuals.json` and `examples/iilm_residuals.csv`): each series' model price under the documented convention against its curve repricing, recorded with the SHA-256 of the source data file. `make_consistency_report.jl` regenerates the calibration consistency ledger (`examples/consistency_report.txt`, `.csv` and `.json`) and `make_curve_family_report.jl` regenerates the curve family comparison (`examples/curve_family_report.txt`), each recorded with the SHA-256 of the source data file. `check_parity.py` is a standard-library-only Python implementation of the same documented pricing formulas, and verifies that Julia and Python valuations agree to within 1e-8 per 1,000 face on the shared fixtures, printing the measured maximum price error.

## Real data

Two public sources feed the demo. The IILM record in `data/iilm_2026-01.json` reconstructs the January 2026 auction from its published series terms: series and ISIN identifiers, amounts, clearing profit rates, and the actual issue (2026-01-15) and maturity dates, taken from the IILM press release and auction results table and the Fitch Ratings Japan register, with the auction date (2026-01-13) stored separately as the observation time and the verbatim press-release quote kept for each series. A validated loader in the package reads that record; the demo, the notebook, the dashboard builder and the results generator all consume it instead of deriving dates from tenor labels. The package treats the published rates as simple annualized discount rates (Actual/365), a documented modeling choice stated separately from any quoted convention; no clearing prices are recorded, because none are published with the rates. The UAE retail sukuk terms (5.06%, semi-annual, 2031-09-30 maturity) come from Nasdaq Dubai listing reports. Everything else in the demo is synthetic and labeled so, keeping the published cases distinct and ready to extend with new sources.

## References

IILM short-term sukuk auction results, January 2026. Nasdaq Dubai sukuk listing announcements. Standard fixed-income texts for duration and convexity arithmetic.

## Scope and conventions

The IILM curve covers the short end with four dated instruments from one auction, as a primary-market observation distinct from a live secondary curve. Different credits sit at different levels, so these pillars apply to this auction and stay separate from other issuers' paper. The UAE example uses published issuance terms, with its risk numbers computed at par, ready to update when secondary prices are added. Day-count and compounding conventions are documented choices, ready to check against a given market. The dashboard explores the recorded curve and reprices the UAE example by yield; Pluto includes the broader instrument controls. This is analytics code, not investment advice.
