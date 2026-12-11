# A tiny Julia child owns the native modal. The HTTP server remains responsive,
# cancellation is explicit, and no unsigned PowerShell script is executed.
function native_windows_dialog_command(mode;name="",initial="",format="auto")
    executable=joinpath(Sys.BINDIR,Sys.iswindows() ? "julia.exe" : "julia")
    script=joinpath(@__DIR__,"native_windows_dialog.jl")
    command=`$executable --startup-file=no --history-file=no --compile=min -O0 --project=@stdlib $script $(string(mode)) $name $initial $format`
    Sys.iswindows() ? Cmd(command;windows_hide=true) : command
end
function native_windows_dialog_result(output)
    value=strip(String(output))
    value=="CANCEL"&&return Dict("ok"=>true,"cancelled"=>true)
    startswith(value,"PATH\t")||throw(ErrorException("The native file dialog returned an invalid response"))
    path=value[6:end];isempty(path)&&throw(ErrorException("No file was selected"))
    Dict("ok"=>true,"path"=>path)
end
function native_windows_file_dialog(mode;name="",initial="",format="auto")
    Sys.iswindows()||throw(ArgumentError("This file dialog requires Windows"))
    command=native_windows_dialog_command(mode;name,initial,format)
    mktemp() do _,io
        errors=IOBuffer();process=run(pipeline(command;stdout=io,stderr=errors);wait=false)
        started=time()
        while process_running(process)&&time()-started<300;sleep(.1);end
        if process_running(process)
            kill(process);wait(process)
            throw(ErrorException("File selection timed out after five minutes. Choose the file command again."))
        end
        flush(io);seekstart(io);output=read(io,String);detail=String(take!(errors))
        success(process)||throw(ErrorException(isempty(detail) ? "Windows file selection failed" : detail))
        native_windows_dialog_result(output)
    end
end

function macos_path_command(mode,title,folder,name)
    operation=mode===:folder ? "choose folder" : mode===:save ? "choose file name" : "choose file"
    suggested=mode===:save ? " default name (item 3 of argv)" : ""
    script="on run argv\nreturn POSIX path of ($operation with prompt (item 1 of argv)$suggested default location (POSIX file (item 2 of argv)))\nend run"
    Cmd(["/usr/bin/osascript","-e",script,title,folder,name])
end
# Use the native desktop chooser. Host paths are passed as argv, never as script source.
function desktop_path_dialog(mode; name="",initial="",format="auto")
    mode in (:open,:folder,:save) || throw(ArgumentError("Unknown selector mode"))
    Sys.iswindows() && return native_windows_file_dialog(mode;name,initial,format)
    if Sys.islinux() && isempty(get(ENV,"DISPLAY","")) && isempty(get(ENV,"WAYLAND_DISPLAY",""))
        return Dict("ok"=>true,"available"=>false,"reason"=>"No desktop display is available. Enter a local path.")
    end
    folder=isdir(initial) ? abspath(initial) : isfile(initial) ? dirname(abspath(initial)) : homedir()
    title=mode===:folder ? "Choose a model folder" : mode===:save ? "Save JFEM-Boxer file" : "Open model deck"
    initial_file=mode===:save ? joinpath(folder,basename(name)) : isfile(initial) ? abspath(initial) : joinpath(folder,"")
    kde=Sys.which("kdialog"); gtk=Sys.which("zenity")
    if Sys.isapple()
        command=macos_path_command(mode,title,folder,name)
    elseif kde!==nothing && (gtk===nothing || occursin("kde",lowercase(get(ENV,"XDG_CURRENT_DESKTOP",""))))
        action=mode===:folder ? "--getexistingdirectory" : mode===:save ? "--getsavefilename" : "--getopenfilename"
        command=Cmd([kde,"--title",title,action,initial_file])
    elseif gtk!==nothing
        args=[gtk,"--file-selection","--title="*title,"--filename="*initial_file]
        mode===:folder && push!(args,"--directory")
        mode===:save && append!(args,["--save","--confirm-overwrite"])
        command=Cmd(args)
    else
        return Dict("ok"=>true,"available"=>false,"reason"=>"No desktop file chooser is installed (Zenity or KDialog).")
    end
    mktemp() do _,io
        errors=IOBuffer();process=run(pipeline(command;stdout=io,stderr=errors);wait=false)
        started=time()
        while process_running(process) && time()-started<300;sleep(.1);end
        if process_running(process)
            kill(process);wait(process);throw(ArgumentError("File selection timed out."))
        end
        flush(io);seekstart(io);path=chomp(read(io,String));detail=String(take!(errors))
        if !success(process)
            (Sys.isapple() ? occursin("-128",detail) : process.exitcode==1 && !occursin(r"(?i)cannot open display|failed to initialize|unknown option",detail)) && return Dict("ok"=>true,"cancelled"=>true)
            throw(ErrorException("System file selection failed: "*detail))
        end
        isempty(path) ? Dict("ok"=>true,"cancelled"=>true) : Dict("ok"=>true,"path"=>path)
    end
end
