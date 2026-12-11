# `compat_audit` reads a workspace's Project.toml files and shared manifest,
# then asks a registry what versions exist and what each version's compat
# says. The tests build a small workspace on disk and pass a fake registry,
# so no network or real registry is touched.

@testsnippet CompatAuditFixture begin
    using EpiAwarePackageTools
    using EpiAwarePackageTools: Pkg

    const UUIDS = Dict(
        n => string(Base.UUID(i)) for (i, n) in enumerate(
                ["A", "B", "C", "D", "E", "G", "Unreg"]
            )
    )

    function write_workspace(dir; root_compat, docs, test, manifest)
        deps(names) = join(("$n = \"$(UUIDS[n])\"" for n in names), "\n")
        compat(pairs) = join(("$n = \"$c\"" for (n, c) in pairs), "\n")
        write(
            joinpath(dir, "Project.toml"),
            """
            name = "Foo"
            uuid = "00000000-0000-0000-0000-0000000000ff"
            version = "0.1.0"

            [deps]
            $(deps(first.(root_compat)))

            [compat]
            julia = "1.10"
            $(compat(root_compat))

            [workspace]
            projects = ["docs", "test"]
            """
        )
        for (sub, decl) in (("docs", docs), ("test", test))
            mkpath(joinpath(dir, sub))
            write(
                joinpath(dir, sub, "Project.toml"),
                "[deps]\n$(deps(first.(decl)))\n\n[compat]\n$(compat(decl))\n"
            )
        end
        entries = map(manifest) do (n, v, ds)
            dl = isempty(ds) ? "" :
                "deps = [" * join(("\"$d\"" for d in ds), ", ") * "]\n"
            "[[deps.$n]]\n$(dl)uuid = \"$(UUIDS[n])\"\nversion = \"$v\"\n"
        end
        write(
            joinpath(dir, "Manifest.toml"),
            "julia_version = \"1.11.0\"\nmanifest_format = \"2.0\"\n\n" *
                join(entries, "\n")
        )
        return dir
    end

    # Registered versions and, per version, the compat a package declares.
    const VERSIONS = Dict(
        "A" => [v"0.10.6", v"0.10.7", v"0.11.0", v"0.12.0"],
        "B" => [v"1.4.0", v"1.5.0", v"2.0.0"],
        "C" => [v"2.1.0", v"2.5.0"],
        "D" => [v"0.5.24"],
        "E" => [v"1.0.0"],
        "G" => [v"1.2.0", v"2.0.0"],
    )
    const COMPAT = Dict(
        ("D", v"0.5.24") => Dict("A" => Pkg.Types.semver_spec("0.10")),
        ("E", v"1.0.0") => Dict("B" => Pkg.Types.semver_spec("1")),
        # A 0.11 needs a newer C than the manifest holds, and G 2 a newer
        # Julia than the manifest was resolved with.
        ("A", v"0.11.0") => Dict("C" => Pkg.Types.semver_spec("2.6")),
        ("G", v"2.0.0") => Dict("julia" => Pkg.Types.semver_spec("1.12")),
    )
    const FAKE_REGISTRY = (
        versions = (name, uuid) -> get(VERSIONS, name, nothing),
        compat = (name, uuid, v) -> get(COMPAT, (name, v), Dict{String, Any}()),
    )

    # A holds back through D (a docs-only dependency), B is behind with
    # nothing capping it, C is current but test/ raises its floor, and G is
    # capped by test/'s own compat. Unreg is not in the registry.
    function held_back_workspace(dir)
        return write_workspace(
            dir;
            root_compat = [
                "A" => "0.10.5, 0.11", "B" => "1", "C" => "2.1",
                "G" => "1, 2", "Unreg" => "3",
            ],
            docs = ["A" => "0.10, 0.11", "D" => "0.5"],
            test = ["B" => "1", "C" => "2.3", "G" => "1"],
            manifest = [
                ("A", "0.10.7", String[]), ("B", "1.4.0", String[]),
                ("C", "2.5.0", String[]), ("D", "0.5.24", ["A"]),
                ("E", "1.0.0", ["B"]), ("G", "1.2.0", String[]),
                ("Unreg", "3.0.0", String[]),
            ]
        )
    end
end

@testitem "compat_audit: dependencies resolved below their compat" setup = [
    CompatAuditFixture,
] begin
    mktempdir() do dir
        held_back_workspace(dir)
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        @test audit isa CompatAudit
        @test !isempty(audit)
        byname = Dict(h.name => h for h in audit.held_back)
        @test sort(collect(keys(byname))) == ["A", "B", "G"]

        a = byname["A"]
        @test a.compat == "0.10.5, 0.11"
        @test a.resolved == v"0.10.7"
        @test a.permitted == v"0.11.0"
        @test length(a.held_by) == 2
        @test any(h -> occursin("D 0.5.24", h), a.held_by)
        @test any(h -> occursin("A 0.11.0 needs C", h), a.held_by)

        # Nothing caps B, so the audit says it cannot tell.
        @test isempty(byname["B"].held_by)
        @test byname["B"].permitted == v"1.5.0"

        # A workspace member's own compat is a holder too.
        g = byname["G"]
        @test g.permitted == v"2.0.0"
        @test any(h -> occursin("test/Project.toml", h), g.held_by)
        @test any(h -> occursin("julia 1.11.0", h), g.held_by)
    end
end

@testitem "compat_audit: floors raised by workspace members" setup = [
    CompatAuditFixture,
] begin
    mktempdir() do dir
        held_back_workspace(dir)
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        @test length(audit.raised_floors) == 1
        r = only(audit.raised_floors)
        @test r.name == "C"
        @test r.member == "test"
        @test r.member_floor == v"2.3.0"
        @test r.root_floor == v"2.1.0"
    end
end

@testitem "compat_audit: readable printing" setup = [CompatAuditFixture] begin
    mktempdir() do dir
        held_back_workspace(dir)
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        text = sprint(show, MIME"text/plain"(), audit)
        @test occursin("Foo", text)
        @test occursin("A: resolved 0.10.7", text)
        @test occursin("permits 0.11.0", text)
        @test occursin("D 0.5.24", text)
        @test occursin("no holder found", text)
        @test occursin("C: test/Project.toml floor 2.3.0", text)
        @test occursin("root floor 2.1.0", text)
    end
end

@testitem "compat_audit: a clean workspace" setup = [CompatAuditFixture] begin
    mktempdir() do dir
        write_workspace(
            dir;
            root_compat = ["C" => "2.1"],
            docs = ["D" => "0.5"],
            test = ["C" => "2"],
            manifest = [
                ("C", "2.5.0", String[]), ("D", "0.5.24", String[]),
            ]
        )
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        @test isempty(audit)
        text = sprint(show, MIME"text/plain"(), audit)
        @test occursin("No dependency resolves below its compat", text)
        @test occursin("No workspace member raises a floor", text)
    end
end

@testitem "compat_audit: tracked and stale manifest entries" setup = [
    CompatAuditFixture,
] begin
    mktempdir() do dir
        held_back_workspace(dir)
        # A path-tracked D takes its compat from its own Project.toml, so its
        # registered compat no longer holds A back.
        mf = joinpath(dir, "Manifest.toml")
        write(
            mf,
            replace(read(mf, String), "[[deps.D]]\n" => "[[deps.D]]\npath = \"D\"\n")
        )
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        a = only(filter(h -> h.name == "A", audit.held_back))
        @test !any(h -> occursin("D 0.5.24", h), a.held_by)
    end
    mktempdir() do dir
        # The manifest predates a compat bump, so A sits below the compat.
        write_workspace(
            dir;
            root_compat = ["A" => "0.11"], docs = String[], test = String[],
            manifest = [("A", "0.10.7", String[])]
        )
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        a = only(audit.held_back)
        @test occursin("stale manifest", only(a.held_by))
    end
end

@testitem "compat_audit: printing caps a long holder list" setup = [
    CompatAuditFixture,
] begin
    h = HeldBackDependency(
        "A", "Project.toml", "1", v"1.0.0", v"1.1.0",
        ["P$i 1.0.0 (A = \"1.0\")" for i in 1:8]
    )
    audit = CompatAudit("Foo", "Manifest.toml", [h], RaisedFloor[])
    text = sprint(show, MIME"text/plain"(), audit)
    @test occursin("P5 1.0.0", text)
    @test !occursin("P6 1.0.0", text)
    @test occursin("and 3 more", text)
end

@testitem "compat_audit: a missing manifest" setup = [CompatAuditFixture] begin
    mktempdir() do dir
        held_back_workspace(dir)
        rm(joinpath(dir, "Manifest.toml"))
        @test_throws ArgumentError compat_audit(dir; registry = FAKE_REGISTRY)
    end
end

@testitem "compat_audit: unparseable compat entry is skipped" setup = [
    CompatAuditFixture,
] begin
    mktempdir() do dir
        write_workspace(
            dir;
            root_compat = ["A" => "not-a-semver"],
            docs = String[],
            test = String[],
            manifest = [("A", "0.10.7", String[])]
        )
        audit = compat_audit(dir; registry = FAKE_REGISTRY)
        @test isempty(audit)
    end
end

@testitem "compat_audit: the default registry lookup" setup = [
    CompatAuditFixture,
] begin
    # Reads only the registries already in the depot, so no network. An
    # unknown UUID returns nothing whether or not General is installed.
    lookup = EpiAwarePackageTools._depot_registry()
    @test lookup.versions("NotAPackage", Base.UUID(12345)) === nothing
    @test isempty(lookup.compat("NotAPackage", Base.UUID(12345), v"1.0.0"))

    # A known registered package exercises the hit paths (versions and compat)
    # against the depot's installed General registry without network access.
    dse_uuid = Base.UUID("ffbed154-4ef7-542d-bbb7-c09d3a79fcae")
    vs = lookup.versions("DocStringExtensions", dse_uuid)
    @test vs isa Vector{VersionNumber}
    @test !isempty(vs)
    @test issorted(vs)
    c = lookup.compat("DocStringExtensions", dse_uuid, last(vs))
    @test c isa AbstractDict
    @test !isempty(c)
end
