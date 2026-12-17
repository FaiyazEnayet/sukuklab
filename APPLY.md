# Rebuilding the SukukLab dashboard

The dashboard in `docs/dashboard.html` is a standalone page: it needs no
Python, Julia, network or server to view. Rebuilding it from a clean
checkout takes two steps, run from the repository root.

First, regenerate the canonical results with the Julia package, which is
the single analytics authority for every quoted number:

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. examples/make_results.jl
```

Then render the dashboard. `examples/make_dashboard.jl` renders the
snapshot from the canonical results file and runs the Python presentation
step in `examples/make_dashboard.py`, which validates the dated auction
record, canonical results, valuation fixture and calibration residuals
before producing `docs/dashboard.html`. The presentation step uses only
the Python standard library.

```bash
julia --project=. examples/make_dashboard.jl
```

The presentation layer in `portfolio_ui/` can also rebuild the recorded
snapshot directly, after installing its one dependency with
`python3 -m pip install -r portfolio_ui/requirements.txt`:

```bash
python3 portfolio_ui/renderer.py --repo sukuklab --root . --input portfolio_ui/original-dashboard-snapshot.html --output docs/dashboard.html
```

Verify the rebuild the same way CI does: the full Julia suite recomputes
every quoted value against `examples/results.json`, and the independent
Python checker confirms Julia/Python valuation parity on the shared
fixtures.

```bash
julia --project=. -e 'using Pkg; Pkg.test()'
python3 test/check_parity.py
```
