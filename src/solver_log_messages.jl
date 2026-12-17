# Short explanations of observed operations. A phase may be nested, repeated
# or skipped, so describe its purpose without inventing a percentage or ETA.
const _SOLVER_GOALS = Dict(
    "101"=>("SOL101 is calculating how the structure deflects under the applied loads.",
        "After finding equilibrium, JFEM will recover element forces, stresses and support reactions."),
    "103"=>("SOL103 is finding the structure's natural frequencies and vibration shapes.",
        "JFEM will combine stiffness and mass, then check the candidate modes against the original equations."),
    "105"=>("SOL105 is estimating the load multipliers at which the structure can buckle.",
        "JFEM first solves the preload case, then uses its stresses to find buckling factors and shapes."),
    "106"=>("SOL106 is following the nonlinear response as the load increases.",
        "Each step must reach equilibrium before its load can be accepted. A smaller retry is possible."),
    "200"=>("SOL200 is evaluating the requested design responses.",
        "JFEM uses the underlying structural analysis to assess the design and any requested changes."))

const _SOLVER_OPERATIONS = Dict(
    "parse"=>("Reading the input deck and identifying the analysis, load cases and model definitions.",
        "JFEM will use those definitions to build the finite element model."),
    "card_inventory"=>("Saving a list of the input cards so you can check what JFEM read.",""),
    "build_model"=>("Connecting nodes, elements, properties and materials in the analysis model.",
        "JFEM will resolve coordinate systems before solving."),
    "model_export"=>("Saving the interpreted model so you can compare it with the original input.",""),
    "assembly"=>("Combining the stiffness of individual elements into the equations for the whole structure.",
        "These equations describe how the connected structure resists movement."),
    "loads"=>("Combining the selected loads into forces and moments at the nodes.",
        "JFEM will use them to check equilibrium."),
    "constraints"=>("Applying supports and connections to identify which motions are free to respond.",""),
    "constraints_linear_solve"=>("Solving for displacements that balance the loads while satisfying the supports and connections.",
        "The solution supplies the displacements used to recover forces and reactions."),
    "factorization"=>("Reorganizing the matrix so JFEM can solve the equations efficiently.",
        "This step can use substantial memory and may run quietly until it finishes."),
    "mass_assembly"=>("Combining the distributed and concentrated masses into the model's mass matrix.",
        "JFEM uses this inertia together with stiffness to find the vibration modes."),
    "geometric_assembly"=>("Calculating how the current stresses change the structure's stiffness.",""),
    "nonlinear_solve"=>("Adjusting the displacement at each load step until internal and applied forces balance.",
        "Watch the accepted load to see how far the analysis has converged."),
    "modal_mass_metrics"=>("Calculating how much of the structure's mass participates in each vibration mode.",""),
    "modal_output"=>("Preparing the frequencies and mode shapes for the results files.",""),
    "element_energy"=>("Recovering deformation energy to show which elements contribute most to each shape.",""),
    "export"=>("Writing the analysis results in the requested file formats.",
        "Keep the solver running until it finishes writing the files."),
    "report"=>("Writing the analysis report with the recovered results and timing information.",""),
    "adjoint"=>("Evaluating how the requested responses change when design variables change.",""),
    "adjoint_export"=>("Saving the sensitivity results for the design variables.",""))

function _solver_phase_guide(phase,solution,label)
    if phase=="solve"
        return get(_SOLVER_GOALS,solution=="63" ? "103" : solution,
            ("Solving the equations for the analysis selected in the input deck.",""))
    elseif phase=="static_case"
        return solution=="105" ?
            ("Solving the static preload to find stresses before buckling.","These stresses determine the geometric stiffness.") :
            ("Finding the static response for this load case.","JFEM will recover the forces and reactions from the displacements.")
    elseif phase=="eigensolve"
        return solution=="105"||occursin("Buckling",label) ?
            ("Searching for buckling factors and the corresponding deformation shapes.",
             "The factors multiply the reference load pattern.") :
            ("Searching for natural frequencies and their vibration shapes.",
             "The candidates still need to pass the solver's accuracy checks.")
    elseif phase=="recovery"
        return solution=="105" ?
            ("Recovering the preload response for the buckling analysis.","") :
            ("Using the displacements to calculate element forces, stresses and support reactions.","")
    end
    get(_SOLVER_OPERATIONS,phase,("",""))
end
