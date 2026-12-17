    @testset "stage3_p0_5_scope_and_claims" begin
        # Scope cleanup guards (P0/5): first-party text and build paths are
        # repository-specific, the README describes the package that ships,
        # and the parity checker reports its measured error, not only a
        # pass. The dashboard snapshot and its data payloads are presentation
        # artifacts and stay out of this scan.
        repo = joinpath(@__DIR__, "..")
        readme = read(joinpath(repo, "README.md"), String)

        first_party = String[]
        for name in ("README.md", "APPLY.md", "notebook.jl", ".gitattributes",
                     joinpath("portfolio_ui", "README.md"))
            push!(first_party, joinpath(repo, name))
        end
        for dir in ("src", "examples", "portfolio_ui")
            for f in sort(readdir(joinpath(repo, dir)))
                if endswith(f, ".jl") || endswith(f, ".py")
                    push!(first_party, joinpath(repo, dir, f))
                end
            end
        end
        # No other project may be named in first-party text or code: the
        # presentation layer once carried branches for sibling projects.
        other_projects = r"toxicflow|flowforge|wattwise|deeparcade|neural-cppi|formulaforge|freefood|grind-bandit|studyforge|efficient-frontier|volkit"i
        for path in first_party
            @test !occursin(other_projects, read(path, String))
        end

        # APPLY.md is repository documentation, not generator handoff text,
        # and it carries the clean-checkout rebuild path.
        apply = read(joinpath(repo, "APPLY.md"), String)
        @test !occursin("Copy the contents of this folder", apply)
        @test !occursin("did not modify any existing checkout", apply)
        @test occursin("julia --project=. examples/make_dashboard.jl", apply)
        @test occursin("python3 test/check_parity.py", apply)

        # The README file table names every source file that ships, so a
        # new module cannot land undocumented.
        for f in sort(readdir(joinpath(repo, "src")))
            endswith(f, ".jl") || continue
            @test occursin("src/$f", readme)
        end

        # The quoted suite count tracks the suite that ships: the stale
        # 1266 count (before the curve family work) must not return, and
        # the suite description names that work.
        @test !occursin("is 1266 tests", readme)
        @test occursin("curve family comparison", readme)
        @test occursin("Hagan-West", readme)

        # Clean-checkout reproducibility covers every checked-in report
        # generator, not only the demo and dashboard.
        for script in ("examples/demo.jl", "examples/make_results.jl",
                       "examples/make_dashboard.jl",
                       "examples/make_iilm_residuals.jl",
                       "examples/make_consistency_report.jl",
                       "examples/make_curve_family_report.jl",
                       "test/check_parity.py")
            @test occursin(script, readme)
        end

        # Version and compatibility descriptions agree across the package
        # metadata and the README: Julia 1.10+ declared, 1.13 pinned for
        # the recorded results.
        proj = read(joinpath(repo, "Project.toml"), String)
        @test occursin("julia = \"1.10\"", proj)
        @test occursin("Julia-1.10%2B", readme)
        @test occursin("Julia 1.13", readme)

        # Prominently quoted demo numbers that the canonical-results
        # testset does not already pin: the IILM clearing rates, and the
        # UAE full/accrued/clean split at the recorded settlement.
        results = read(joinpath(repo, "examples", "results.json"), String)
        rates = parse.(Float64,
                       split(match(r"\"iilm_rates\":\s*\[([^\]]*)\]",
                                   results).captures[1], ","))
        for r in rates
            @test occursin(string(round(100 * r; digits=2)) * "%", readme)
        end
        accrued = parse(Float64,
                        match(r"\"uae_accrued\":\s*([-0-9.eE+]+)",
                              results).captures[1])
        @test occursin(string(round(1000 - accrued; digits=2)), readme)

        # The presentation scripts stay inside this repository: extracted
        # fonts go to a cache directory, never the repository root, and
        # the renderer is specific to this repository.
        gif = read(joinpath(repo, "examples", "make_presentation_gif.py"),
                   String)
        @test !occursin("base/(family", gif)
        gitattributes = read(joinpath(repo, ".gitattributes"), String)
        @test !occursin("internal/dashboard", gitattributes)
        renderer = read(joinpath(repo, "portfolio_ui", "renderer.py"),
                        String)
        @test occursin("sukuklab", renderer)
        @test !occursin("--repo NAME", renderer)

        # Parity is measured, not only asserted: the checker prints the
        # largest price error it saw, and it sits inside the acceptance
        # bar of 1e-8 per 1,000 face.
        py = Sys.which("python3")
        if py === nothing
            @test_skip "python3 not available in this environment"
        else
            out = read(`$py $(joinpath(@__DIR__, "check_parity.py"))`,
                       String)
            m = match(r"max price error ([0-9.eE+-]+) per 1,000 face", out)
            @test m !== nothing
            if m !== nothing
                @test parse(Float64, m.captures[1]) <= 1e-8
            end
        end
    end
