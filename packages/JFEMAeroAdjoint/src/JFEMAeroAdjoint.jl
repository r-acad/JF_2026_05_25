# SPDX-License-Identifier: AGPL-3.0
"""Implicit derivatives of steady, symmetric vortex-lattice loads for JFEM."""
module JFEMAeroAdjoint

using LinearAlgebra
using StaticArrays
import ForwardDiff
import VortexLattice

include("lattice.jl")
include("loads.jl")
include("linearization.jl")
include("adjoint.jl")

end
