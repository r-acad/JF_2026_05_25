# Windows Common Item Dialog. Executed by the isolated, single-threaded picker helper.
module JFEMWindowsDialog

wide(s) = transcode(UInt16, String(s) * "\0")
const COMPtr = Ptr{Cvoid}
function check(hr)
    hr < 0 && error("Windows file selection failed (HRESULT 0x$(string(reinterpret(UInt32, hr),base=16)))")
end
function guid(s)
    value = Ref{NTuple{16,UInt8}}()
    check(ccall((:CLSIDFromString,"ole32"), Int32, (Cwstring,Ref{NTuple{16,UInt8}}), s,value))
    value
end
# IUnknown, IModalWindow, IFileDialog and IShellItem slots are zero-based in the Windows SDK.
method(p, slot) = unsafe_load(unsafe_load(Ptr{Ptr{COMPtr}}(p)), slot+1)
release(p) = p == C_NULL || (ccall(method(p,2),UInt32,(COMPtr,),p); true)

function choices(mode,name,format)
    if mode===:save
        if occursin(r"(?i)\.(bdf|dat|nas)$",name)
            extension=lowercase(last(split(name,'.')))
            return (filter="Nastran model (*.bdf;*.dat;*.nas)\0*.bdf;*.dat;*.nas\0All files (*.*)\0*.*\0",extension=extension,
                title="Save edited Nastran model - choose a folder and filename")
        end
        extension=endswith(lowercase(name),".toml") ? "toml" : "json"
        label=extension=="toml" ? "JFEM-Boxer parameters (*.toml)" : "JFEM-Boxer Study (*.wingfem.json;*.json)"
        pattern=extension=="toml" ? "*.toml" : "*.wingfem.json;*.json"
        return (filter=label*"\0"*pattern*"\0All files (*.*)\0*.*\0",extension=extension,
            title="Save JFEM-Boxer file - choose a folder and filename")
    end
    format in ("auto","reference","abaqus")||throw(ArgumentError("Unknown input format"))
    filter=format=="abaqus" ? "Abaqus inputs (*.inp;*.inp.gz)\0*.inp;*.inp.gz\0All files (*.*)\0*.*\0" :
        "Model inputs (*.bdf;*.dat;*.nas;*.inp;*.inp.gz)\0*.bdf;*.dat;*.nas;*.bulk;*.blk;*.inp;*.inp.gz\0All files (*.*)\0*.*\0"
    (filter=filter,extension="",title="Open model deck - INCLUDE files are read automatically")
end

function display_path(dialog)
    item = Ref{COMPtr}(C_NULL); value = Ref{Ptr{UInt16}}(C_NULL)
    check(ccall(method(dialog,20),Int32,(COMPtr,Ref{COMPtr}),dialog,item))
    try
        check(ccall(method(item[],5),Int32,(COMPtr,UInt32,Ref{Ptr{UInt16}}),item[],0x80058000,value))
        n=ccall((:lstrlenW,"kernel32"),Cint,(Ptr{UInt16},),value[])
        return transcode(String,unsafe_wrap(Vector{UInt16},value[],n))
    finally
        ccall((:CoTaskMemFree,"ole32"),Cvoid,(Ptr{Cvoid},),value[])
        release(item[])
    end
end

show_dialog(p, owner) = ccall(method(p,3),Int32,(COMPtr,COMPtr),p,owner)

function choose(mode::Symbol; name="Study.wingfem.json",initial="",format="auto",present=show_dialog)
    mode in (:open,:save,:folder) || throw(ArgumentError("Unknown selector mode"))
    (occursin('\0',initial)||occursin('\0',name)) && throw(ArgumentError("Invalid path"))
    info=mode===:folder ? (title="Choose a model folder",filter="",extension="") : choices(mode,name,format)
    check(ccall((:CoInitializeEx,"ole32"),Int32,(COMPtr,UInt32),C_NULL,2))
    dialog=Ref{COMPtr}(C_NULL); folder=Ref{COMPtr}(C_NULL)
    try
        clsid=guid(mode===:save ? "{C0B4E2F3-BA21-4773-8DBA-335EC946EB8B}" : "{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}")
        iid=guid("{42F85136-DB7E-439C-85F1-E4075D135FC8}")
        check(ccall((:CoCreateInstance,"ole32"),Int32,(Ref{NTuple{16,UInt8}},COMPtr,UInt32,Ref{NTuple{16,UInt8}},Ref{COMPtr}),clsid,C_NULL,1,iid,dialog))
        p=dialog[]; flags=Ref{UInt32}()
        check(ccall(method(p,10),Int32,(COMPtr,Ref{UInt32}),p,flags))
        # Filesystem and existing parent; do not change cwd or create test files.
        opts=flags[] | UInt32(0x40|0x800|0x8|0x10000) | UInt32(mode===:folder ? 0x20 : mode===:save ? 0x2 : 0x1000)
        check(ccall(method(p,9),Int32,(COMPtr,UInt32),p,opts))
        dir=isdir(initial) ? abspath(initial) : isfile(initial) ? dirname(abspath(initial)) : ""
        if !isempty(dir)
            shelliid=guid("{43826D1E-E718-42EE-BC55-A1E261C37BFE}")
            check(ccall((:SHCreateItemFromParsingName,"shell32"),Int32,(Cwstring,COMPtr,Ref{NTuple{16,UInt8}},Ref{COMPtr}),dir,C_NULL,shelliid,folder))
            check(ccall(method(p,12),Int32,(COMPtr,COMPtr),p,folder[]))
        end
        check(ccall(method(p,17),Int32,(COMPtr,Cwstring),p,info.title))
        labels=wide.(split(info.filter,'\0';keepempty=false))
        specs=[(pointer(labels[i]),pointer(labels[i+1])) for i in 1:2:length(labels)]
        GC.@preserve labels specs begin
            isempty(specs) || check(ccall(method(p,4),Int32,(COMPtr,UInt32,Ptr{Cvoid}),p,length(specs),specs))
            if mode===:save
                check(ccall(method(p,15),Int32,(COMPtr,Cwstring),p,basename(name)))
                check(ccall(method(p,22),Int32,(COMPtr,Cwstring),p,info.extension))
            elseif mode===:open && isfile(initial)
                check(ccall(method(p,15),Int32,(COMPtr,Cwstring),p,basename(initial)))
            end
            owner=ccall((:GetForegroundWindow,"user32"),COMPtr,())
            hr=present(p,owner)
            reinterpret(UInt32,hr)==0x800704c7 && return nothing
            check(hr)
            return display_path(p)
        end
    finally
        release(folder[]);release(dialog[])
        ccall((:CoUninitialize,"ole32"),Cvoid,())
    end
end
if abspath(PROGRAM_FILE)==abspath(@__FILE__)
    try
        mode,name,initial,format=ARGS
        result=choose(Symbol(mode);name,initial,format)
        println(isnothing(result) ? "CANCEL" : "PATH\t"*result)
    catch e
        showerror(stderr,e);exit(1)
    end
end
end
