using Test
include(joinpath(@__DIR__, "../src/native_dialogs.jl"))
@testset "Desktop path dialogs" begin
    if Sys.isapple()
        mktempdir() do folder
            for mode in (:open, :folder, :save)
                command = macos_path_command(mode, "Choose file", folder, "study 'one'.json")
                # Compile the actual program with the system's Standard Additions dictionary.
                # User filenames are separate command arguments, including apostrophes.
                @test command.exec[end] == "study 'one'.json"
                @test !occursin(command.exec[end], command.exec[3])
                compiled = joinpath(folder, string(mode) * ".scpt")
                run(`/usr/bin/osacompile -o $compiled -e $(command.exec[3])`)
                @test isfile(compiled)
            end
        end
    elseif Sys.islinux()
        # The CI runner supplies a private X display, GTK and a keyboard driver.
        # Each dialog belongs to this single test process.
        mktempdir() do folder
            initial = joinpath(folder, "chosen directory")
            mkdir(initial)
            task = @async desktop_path_dialog(:folder; initial)
            window = readchomp(`timeout 30 xdotool search --sync --onlyvisible --name "Choose a model folder"`)
            id = first(split(window))
            run(`xdotool windowfocus $id`)
            run(`xdotool key Escape`)
            @test fetch(task) == Dict("ok"=>true, "cancelled"=>true)
        end
    else
        include(joinpath(@__DIR__, "native_windows_dialog_test.jl"))
    end
end
