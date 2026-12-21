# an application that depends on ObjectiveC.jl, compiled into a trimmed executable
# (`juliac --trim`). Every call it makes has to be statically resolvable, including the
# ones in the code that `@objc` and `@objcblock` generate.
module TrimTest

using ObjectiveC
using ObjectiveC.Foundation

const COUNTER = Ref{Int}(0)

function bump(x::Int)::Int
    COUNTER[] += x
    return COUNTER[]
end

# the block ABI: isa, flags and reserved fields, followed by the invoke function pointer
const BLOCK_INVOKE_OFFSET = 16

function @main(args::Vector{String})
    sends = Ref(0)
    ObjectiveC.tracing_subscribe((class, sel, t0, t1) -> (sends[] += 1; nothing))
    str = NSString("Hello")
    ObjectiveC.tracing_unsubscribe()
    sends[] > 0 || return 1
    length(str) == 5 || return 1
    String(str) == "Hello" || return 1

    block = @objcblock(bump, Int, (Int,))
    ptr = reinterpret(Ptr{Cvoid}, Base.unsafe_convert(id{NSBlock}, block))
    invoke = unsafe_load(Ptr{Ptr{Cvoid}}(ptr + BLOCK_INVOKE_OFFSET))
    ccall(invoke, Int, (Ptr{Cvoid}, Int), ptr, 42) == 42 || return 1
    COUNTER[] == 42 || return 1
    release(block)

    println(Core.stdout, "Hello from a trimmed executable!")
    return 0
end

end
