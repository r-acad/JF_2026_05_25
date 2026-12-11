using Test
include(joinpath(@__DIR__,"../src/native_windows_dialog.jl"))
include(joinpath(@__DIR__,"../src/native_dialogs.jl"))
const D=JFEMWindowsDialog
@testset "Script-free native dialog ABI and safe capability selection" begin
    @test D.choices(:save,"Test.toml","auto").extension=="toml"
    @test D.choices(:save,"airframe.bdf","auto").extension=="bdf"
    @test occursin("*.inp.gz",D.choices(:open,"","abaqus").filter)
    @test_throws ArgumentError D.choose(:bad)
    @test_throws ArgumentError D.choose(:save;name="bad\0name")
    selected=joinpath(tempdir(),"Chosen folder","β.wingfem.json")
    if Sys.iswindows()
        mktempdir() do directory
            for mode in (:open,:save,:folder)
                inspect=(dialog,owner)->begin
                    options=Ref{UInt32}()
                    D.check(ccall(D.method(dialog,10),Int32,(Ptr{Cvoid},Ref{UInt32}),dialog,options))
                    @test !iszero(options[] & 0x40)
                    @test !iszero(options[] & 0x20)==(mode===:folder)
                    return reinterpret(Int32,0x800704c7)
                end
                @test isnothing(D.choose(mode;initial=directory,name="unicode β.json",present=inspect))
            end
        end
    end
    @test native_windows_dialog_result("CANCEL\r\n")["cancelled"]
    @test native_windows_dialog_result("PATH\t"*selected*"\r\n")["path"]==selected
    @test_throws ErrorException native_windows_dialog_result("unexpected response")
    command=native_windows_dialog_command(:save;name="Study file.wingfem.json",initial="Chosen folder")
    @test command.exec[end-3:end]==["save","Study file.wingfem.json","Chosen folder","auto"]
    @test any(endswith("native_windows_dialog.jl"),command.exec)
    @test !occursin("powershell",lowercase(join(command.exec," ")))
    @test !occursin("executionpolicy",lowercase(join(command.exec," ")))
end
