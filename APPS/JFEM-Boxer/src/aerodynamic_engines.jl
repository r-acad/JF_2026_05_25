# Open nacelle sheets. Each ring has eight edges and a shared seam. X runs
# nose to tail, and X cross the clockwise perimeter tangent points outwards.
is_engine_panel(p) = hasproperty(p, :engine_name)

function engine_aerodynamic_patches(w, engines, nc; full=false)
    patches = NamedTuple[]
    for row in normalize_engines(engines)
        diameter = row["aerodynamic_diameter"]
        row["enabled"] && diameter > 0 || continue
        name, len, radius = row["name"], row["length"], diameter/2
        offset = row["y"] - w.root_ref_y
        offset > radius*cosd(22.5) || throw(ArgumentError(
            "$name: the engine tube must lie entirely on the right of the wing symmetry plane. Check BASIC Y and aerodynamic diameter."))
        for side in (full ? ("right", "left") : ("right",))
            center = (row["x"], side=="right" ? row["y"] : w.root_ref_y-offset, row["z"])
            grid = Array{Float64}(undef, 3, nc+1, 9)
            xis = range(0., 1.; length=nc+1)
            for j in 1:8
                s,c = sincosd(22.5 - 45*(j-1))
                for (i,xi) in enumerate(xis)
                    grid[:,i,j] .= center .+ (len*(xi-.5), radius*c, radius*s)
                end
            end
            grid[:,:,9] .= view(grid,:,:,1)
            metrics = validate_vlm_grid(grid; spanwise=false)
            etas = abs.(grid[2,1,:] .- w.root_ref_y) ./ w.semispan
            push!(patches, (; grid, metrics, etas, xis, active=(), side, name="Engine / $name",
                element_name="engine / $name / $side", engine_name=name, engine_center=center,
                diameter, engine_length=len))
        end
    end
    patches
end

function engine_aerodynamic_result(patch, force, moment)
    Dict{String,Any}("name"=>patch.engine_name, "side"=>patch.side,
        "center_m"=>collect(patch.engine_center), "aerodynamic_diameter_m"=>patch.diameter,
        "length_m"=>patch.engine_length, "panels"=>length(patch.metrics),
        "force_N"=>collect(force), "moment_Nm"=>collect(moment))
end
