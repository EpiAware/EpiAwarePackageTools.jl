# A compat audit over a workspace's shared manifest.
#
# Two failure modes are invisible to Dependabot and to downgrade-compat:
#
#   - a dependency resolves below the highest version its declared compat
#     permits, because a workspace member or another package caps it. The
#     declared bound already admits the newer version, so Dependabot never
#     opens a PR.
#   - a workspace member declares a higher floor than the root. The shared
#     resolve takes the tightest floor, so downgrade-compat never tests the
#     root's declared floor.
#
# Registry access goes through a small lookup object (see `_depot_registry`)
# so the audit can be tested with a fake registry and no network.

# Julia's own UUID: Pkg keys a registry's `julia` compat entry by it on
# newer Julia versions and by name on older ones.
const _JULIA_UUID = Base.UUID("1222c4b2-2114-5bfd-aeef-88e4692bbb3e")

@doc raw"""
A dependency that resolves below the highest registered version its declared
compat permits.

Built by [`compat_audit`](@ref).

# Fields

  - `name`: the dependency's name.
  - `project`: the `Project.toml` whose compat entry was audited, relative to
    the root.
  - `compat`: the declared compat entry, as written.
  - `resolved`: the version resolved in the shared manifest.
  - `permitted`: the highest registered version the declared compat permits.
  - `held_by`: what the audit found holding the dependency back, empty if it
    found nothing.
"""
struct HeldBackDependency
    name::String
    project::String
    compat::String
    resolved::VersionNumber
    permitted::VersionNumber
    held_by::Vector{String}
end

@doc raw"""
A dependency whose floor in a workspace member is above the root's floor, so
the shared resolve never tests the root's floor.

Built by [`compat_audit`](@ref).

# Fields

  - `name`: the dependency's name.
  - `member`: the workspace member, as listed in the root `[workspace]` table.
  - `member_compat`: the member's compat entry, as written.
  - `member_floor`: the lowest version the member's compat admits.
  - `root_compat`: the root's compat entry, as written.
  - `root_floor`: the lowest version the root's compat admits.
"""
struct RaisedFloor
    name::String
    member::String
    member_compat::String
    member_floor::VersionNumber
    root_compat::String
    root_floor::VersionNumber
end

@doc raw"""
The result of [`compat_audit`](@ref).

It prints as a readable report. `isempty` on it is `true` when the audit found
nothing to report.

# Fields

  - `package`: the package name from the root `Project.toml`.
  - `manifest`: the shared manifest the audit read, relative to the root.
  - `held_back`: dependencies resolved below their declared compat, as
    [`HeldBackDependency`](@ref) values.
  - `raised_floors`: floors raised by workspace members, as
    [`RaisedFloor`](@ref) values.
"""
struct CompatAudit
    package::String
    manifest::String
    held_back::Vector{HeldBackDependency}
    raised_floors::Vector{RaisedFloor}
end

Base.isempty(a::CompatAudit) = isempty(a.held_back) && isempty(a.raised_floors)

# The manifest a project resolves to, in the order Julia looks for one.
function _find_manifest(root::AbstractString)
    v = "v$(VERSION.major).$(VERSION.minor)"
    for f in (
            "JuliaManifest-$v.toml", "Manifest-$v.toml",
            "JuliaManifest.toml", "Manifest.toml",
        )
        isfile(joinpath(root, f)) && return f
    end
    return nothing
end

# name => (uuid, version, deps, tracked) for every versioned manifest entry.
# `tracked` marks a path or repo entry, whose compat comes from its own
# Project.toml rather than the registry. Format 2 keeps entries under `deps`;
# format 1 keeps them at the top level.
function _manifest_entries(file::AbstractString)
    toml = Pkg.TOML.parsefile(file)
    pkgs = haskey(toml, "manifest_format") ? get(toml, "deps", Dict()) : toml
    out = Dict{
        String,
        @NamedTuple{
            uuid::Base.UUID, version::VersionNumber, deps::Vector{String},
            tracked::Bool,
        },
    }()
    for (name, entries) in pkgs
        entries isa AbstractVector || continue
        for e in entries
            haskey(e, "version") && haskey(e, "uuid") || continue
            ds = get(e, "deps", String[])
            deps = ds isa AbstractDict ? collect(String, keys(ds)) :
                collect(String, ds)
            out[name] = (
                uuid = Base.UUID(e["uuid"]),
                version = VersionNumber(e["version"]), deps = deps,
                tracked = haskey(e, "path") || haskey(e, "repo-url"),
            )
        end
    end
    julia = get(toml, "julia_version", nothing)
    return out, julia === nothing ? VERSION : VersionNumber(julia)
end

# Registry compat is keyed by name on older Julia versions and by UUID on
# newer ones.
function _spec_for(d::AbstractDict, name::AbstractString, uuid::Base.UUID)
    haskey(d, name) && return d[name]
    haskey(d, uuid) && return d[uuid]
    return nothing
end

_spec_string(s) = join((string(r) for r in s.ranges), ", ")

function _bound_version(b)
    t = b.t
    return VersionNumber(
        b.n >= 1 ? t[1] : 0, b.n >= 2 ? t[2] : 0, b.n >= 3 ? t[3] : 0
    )
end

# The lowest version a compat spec admits.
function _floor(spec)
    isempty(spec.ranges) && return nothing
    return minimum(_bound_version(r.lower) for r in spec.ranges)
end

function _parse_spec(c)
    c isa AbstractString || return nothing
    return try
        Pkg.Types.semver_spec(c)
    catch
        nothing
    end
end

_project_label(p::AbstractString) = p == "." ? "Project.toml" :
    p * "/Project.toml"

# The registry lookup used by default: the registries already installed in
# the depot, read without updating them. Returns a named tuple of two
# functions:
#   versions(name, uuid) -> sorted unyanked versions, or `nothing`
#   compat(name, uuid, version) -> that version's compat, keyed by dependency
#     name or UUID
function _depot_registry()
    regs = Pkg.Registry.reachable_registries()
    cache = Dict{Base.UUID, Any}()
    function info(uuid)
        return get!(cache, uuid) do
            for r in regs
                haskey(r, uuid) || continue
                e = r[uuid]
                # `registry_info` takes the registry too on newer Pkg.
                return applicable(Pkg.Registry.registry_info, r, e) ?
                    Pkg.Registry.registry_info(r, e) :
                    Pkg.Registry.registry_info(e)
            end
            return nothing
        end
    end
    function versions(name, uuid)
        i = info(uuid)
        i === nothing && return nothing
        return sort!([v for (v, vi) in i.version_info if !vi.yanked])
    end
    function compat(name, uuid, v)
        out = Dict{Any, Any}()
        i = info(uuid)
        i === nothing && return out
        for (range, d) in i.compat
            v in range && merge!(out, d)
        end
        return out
    end
    return (; versions, compat)
end

@doc raw"""
    compat_audit(project_root = "."; registry)

Audit a package's declared compat against its shared workspace manifest.

It reports two things Dependabot and the downgrade-compat job cannot see.

  - **Held-back dependencies.** A dependency whose version in the shared
    manifest is below the highest registered version its declared compat
    permits. For each, the audit names what it found holding it back: a
    workspace member whose own compat excludes that version, a package in the
    manifest whose registered compat excludes it, a dependency of that version
    the manifest resolves outside its compat, or the manifest's Julia version.
  - **Raised floors.** A dependency whose floor in a workspace member's
    `Project.toml` is above the root's floor. The shared resolve takes the
    tightest floor, so the root's declared floor is never tested.

Each compat entry is audited once, from the root `Project.toml` first and
then from each project listed in its `[workspace]` table. Dependencies the
registry does not know, such as most standard libraries, are skipped.

`registry` defaults to the registries already installed in the depot. They
are read as they are, so run `Pkg.Registry.update()` first for an up-to-date
answer. Any object with `versions(name, uuid)` and
`compat(name, uuid, version)` functions can stand in for testing.

The manifest must exist, so instantiate the project first.

Returns a [`CompatAudit`](@ref). It prints as a readable report, and
`isempty` on it is `true` when there is nothing to report.

# Example

```julia
using EpiAwarePackageTools
compat_audit(".")
```
"""
function compat_audit(
        project_root::AbstractString = ".";
        registry = _depot_registry()
    )
    root = abspath(project_root)
    root_toml = Pkg.TOML.parsefile(joinpath(root, "Project.toml"))
    manifest = _find_manifest(root)
    manifest === nothing && throw(
        ArgumentError(
            "no manifest found in $root; instantiate the project first"
        )
    )
    resolved, julia_version = _manifest_entries(joinpath(root, manifest))
    members = get(get(root_toml, "workspace", Dict()), "projects", String[])
    projects = Pair{String, Dict{String, Any}}["." => root_toml]
    for m in members
        f = joinpath(root, m, "Project.toml")
        isfile(f) && push!(projects, m => Pkg.TOML.parsefile(f))
    end
    held = _held_back(projects, resolved, julia_version, registry)
    raised = _raised_floors(projects)
    return CompatAudit(
        get(root_toml, "name", basename(root)), manifest, held, raised
    )
end

function _held_back(projects, resolved, julia_version, registry)
    uuid_names = Dict(e.uuid => n for (n, e) in resolved)
    seen = Set{String}()
    out = HeldBackDependency[]
    for (label, toml) in projects
        for (name, c) in get(toml, "compat", Dict())
            name == "julia" && continue
            (name in seen || !haskey(resolved, name)) && continue
            push!(seen, name)
            spec = _parse_spec(c)
            spec === nothing && continue
            entry = resolved[name]
            entry.tracked && continue
            vs = registry.versions(name, entry.uuid)
            vs === nothing && continue
            permitted = filter(in(spec), vs)
            isempty(permitted) && continue
            p = maximum(permitted)
            p > entry.version || continue
            # A manifest older than the compat says nothing about what holds
            # the dependency back.
            holders = entry.version in spec ? _holders(
                    name, entry.uuid, p, label, projects, resolved,
                    uuid_names, julia_version, registry
                ) : [
                    "a stale manifest: $(entry.version) is outside this " *
                    "compat, so run `Pkg.resolve()`",
                ]
            push!(
                out,
                HeldBackDependency(
                    name, _project_label(label), c, entry.version, p, holders
                )
            )
        end
    end
    return sort!(out; by = h -> h.name)
end

function _holders(
        name, uuid, p, label, projects, resolved, uuid_names, julia_version,
        registry
    )
    holders = String[]
    # A workspace member's own compat.
    for (other, toml) in projects
        other == label && continue
        c = get(get(toml, "compat", Dict()), name, nothing)
        s = _parse_spec(c)
        s === nothing || p in s ||
            push!(holders, "$(_project_label(other)) ($name = \"$c\")")
    end
    # A package in the manifest whose registered compat excludes `p`.
    for (n, e) in sort!(collect(resolved); by = first)
        (e.tracked || !(name in e.deps)) && continue
        s = _spec_for(registry.compat(n, e.uuid, e.version), name, uuid)
        s === nothing || p in s || push!(
            holders, "$n $(e.version) ($name = \"$(_spec_string(s))\")"
        )
    end
    # What `p` itself needs: Julia, and dependencies the manifest pins.
    needs = registry.compat(name, uuid, p)
    js = _spec_for(needs, "julia", _JULIA_UUID)
    js === nothing || julia_version in js || push!(
        holders,
        "julia $julia_version ($name $p needs julia = \"$(_spec_string(js))\")"
    )
    for (key, s) in needs
        dep = key isa Base.UUID ? get(uuid_names, key, nothing) : key
        (dep === nothing || dep == "julia" || !haskey(resolved, dep)) &&
            continue
        v = resolved[dep].version
        v in s || push!(
            holders,
            "$dep $v ($name $p needs $dep = \"$(_spec_string(s))\")"
        )
    end
    return holders
end

function _raised_floors(projects)
    root_compat = get(last(first(projects)), "compat", Dict())
    out = RaisedFloor[]
    for (label, toml) in projects[2:end]
        for (name, c) in get(toml, "compat", Dict())
            name == "julia" && continue
            rc = get(root_compat, name, nothing)
            rs, ms = _parse_spec(rc), _parse_spec(c)
            (rs === nothing || ms === nothing) && continue
            rf, mf = _floor(rs), _floor(ms)
            (rf === nothing || mf === nothing) && continue
            mf > rf && push!(out, RaisedFloor(name, label, c, mf, rc, rf))
        end
    end
    return sort!(out; by = r -> (r.name, r.member))
end

# A widely used dependency can be capped by dozens of packages, so the
# printed report lists the first few and counts the rest.
const _MAX_HOLDERS_SHOWN = 5

function Base.show(io::IO, ::MIME"text/plain", a::CompatAudit)
    println(io, "Compat audit for ", a.package, " (", a.manifest, ")")
    println(io)
    if isempty(a.held_back)
        println(io, "No dependency resolves below its compat.")
    else
        println(io, "Resolved below the declared compat:")
        for h in a.held_back
            println(
                io, "  ", h.name, ": resolved ", h.resolved, ", compat \"",
                h.compat, "\" in ", h.project, " permits ", h.permitted
            )
            if isempty(h.held_by)
                println(io, "    no holder found; try `Pkg.update()`")
            else
                for b in first(h.held_by, _MAX_HOLDERS_SHOWN)
                    println(io, "    held back by ", b)
                end
                more = length(h.held_by) - _MAX_HOLDERS_SHOWN
                more > 0 && println(
                    io, "    and ", more, " more (see the `held_by` field)"
                )
            end
        end
    end
    println(io)
    if isempty(a.raised_floors)
        print(io, "No workspace member raises a floor.")
    else
        print(io, "Floors raised by workspace members:")
        for r in a.raised_floors
            print(
                io, "\n  ", r.name, ": ", r.member, "/Project.toml floor ",
                r.member_floor, " (\"", r.member_compat,
                "\") is above the root floor ", r.root_floor, " (\"",
                r.root_compat, "\"), so the root floor is never tested"
            )
        end
    end
    return nothing
end
