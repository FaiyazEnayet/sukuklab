# Dashboard presentation layer

Install requirements.txt before running the dashboard generator. The original-dashboard-snapshot.html preserves committed chart arrays for a presentation-only rebuild. Research calculations remain in the Julia package and its canonical results file; see APPLY.md at the repository root for the rebuild steps.

The README animation is rebuilt with examples/make_presentation_gif.py, which reads the canonical Julia price sweep. examples/make_portfolio_gif.py animates the recorded cash-flow price curve from animation-data.json. Both need requirements-gif.txt and run from the repository root.
