export @objc, @objcwrapper, @objcproperties, @objcblock, Out


# `Object` is parameterized by its `Kind` (declared in primitives.jl). Each
# `@objcwrapper Foo <: Bar` emits an abstract `FooKind <: BarKind`, a concrete
# `struct Foo <: Object{FooKind}` (or `mutable struct` for managed wrappers),
# and a `const FooLike = Object{<:FooKind}` alias. Polymorphic methods are
# written `f(x::FooLike) = …` — ordinary Julia
# subtyping then matches `Foo` and every wrapped subclass.

# The traits of a wrapper class. `@objcwrapper` defines one `objc_traits` method per class,
# returning all of them, instead of a method per trait, because every method a package
# defines adds to the time it takes to load that package. Code should use the functions
# below, which can also be overridden for individual classes.
objc_traits(::Type) = (parent=nothing, unavailable=nothing, comparison=false)

# `objc_parent` walks the wrapper hierarchy for `@objcproperties`'s property
# chain (which inherits ancestors' getters/setters).
objc_parent(T::Type{<:Object}) = objc_traits(T).parent

# `managed=true` wrappers participate in explicit ownership helpers and in
# ARC-style `@objc` managed returns. `@objcwrapper` makes them mutable with an `owned::Bool`
# field, which `checked_release` relies on and the default derives the trait from instead
# of `objc_traits`. That way, the trait of a wrapper whose type is only known at run time,
# as in the finalizer `release`, is known without a dynamic call (which `juliac --trim`
# rejects).
is_managed_wrapper(T::Type) =
    T isa DataType && ismutabletype(T) && hasfield(T, :owned) && fieldtype(T, :owned) === Bool

# wrappers for unavailable classes throw when constructed; `@objc` checks this before
# pushing an autorelease pool, as wrapping the result happens while the pool is active.
function check_available(T::Type)
    unavailable = objc_traits(T).unavailable
    unavailable === nothing || throw(UnavailableError(nameof(T), unavailable))
    return
end

# wrappers declared with `comparison=true` compare and hash by object identity. this is a
# trait used by the generic `==` and `hash` below, because defining those methods for every
# wrapper class makes loading packages with many wrappers slow.
compare_by_pointer(T::Type) = objc_traits(T).comparison

# fallback for objects of different classes, or without `comparison`;
# NSObject overrides this with `isEqual:`
objc_isequal(a::Object, b::Object) = a === b


# Method Calling

"""
    Out{T}()

An object out-parameter, such as an `NSError **` argument. Pass it to `@objc` as
`name:out::Out{T}`; once the call returns, `out[]` is either `nothing` or the object the
callee stored, retained as a managed `T`.

The callee is expected to store an autoreleased (+0) object, as Cocoa methods do for
`NSError **` arguments. `T` must be a managed wrapper type.
"""
mutable struct Out{T<:Object}
    # the slot passed to Objective-C; must be the first field
    ptr::id{T}
    value::Union{Nothing,T}

    function Out{T}() where {T<:Object}
        is_managed_wrapper(T) ||
            throw(ArgumentError("Out{$T} requires a managed wrapper type"))
        check_available(T)
        new{T}(id{T}(0), nothing)
    end
end

Base.getindex(out::Out) = out.value

Base.cconvert(::Type{Ptr{id{T}}}, out::Out{T}) where {T} = out
Base.unsafe_convert(::Type{Ptr{id{T}}}, out::Out{T}) where {T} =
    Ptr{id{T}}(pointer_from_objref(out))

# called from within the send's autorelease pool, so must not throw
function claim_out!(out::Out{T}) where {T}
    out.value = out.ptr == nil ? nothing : Foundation.retain(T, out.ptr)
    out.ptr = id{T}(0)
    return
end


callerror(msg) = error("""ObjectiveC call: $msg
                          Use [obj method]::typ or [obj method :param::typ ...]::typ""")

# convert a vcat to a hcat so that we can split the @objc expressions into multiple lines
function flatvcat(ex::Expr)
    any(ex->Meta.isexpr(ex, :row), ex.args) || return ex
    flat = Expr(:hcat)
    for row in ex.args
        Meta.isexpr(row, :row) ?
            push!(flat.args, row.args...) :
            push!(flat.args, row)
    end
    return flat
end

function objc_selector_expr(msg)
    name = String(msg)
    @static if VERSION >= v"1.12"
        ref = SelRef(name)
        return :(($ref)())
    else
        return :(Selector($name))
    end
end

function objc_class_expr(class_name)
    name = String(class_name)
    @static if VERSION >= v"1.12"
        ref = ClassRef(name)
        return quote
            class = ($ref)()
            class == C_NULL && error($("Couldn't find class $name"))
            class
        end
    else
        return :(Class($name))
    end
end

# A best-effort, compile-time class label for tracing: `id{MTLFoo}` becomes :MTLFoo,
# and a plain wrapper type becomes its name. Only used to annotate trace records.
function objc_label(typ)
    Meta.isexpr(typ, :escape) && return objc_label(typ.args[1])
    if Meta.isexpr(typ, :curly) && typ.args[1] === :id && length(typ.args) >= 2
        inner = typ.args[2]
        Meta.isexpr(inner, :escape) && (inner = inner.args[1])
        return inner isa Symbol ? inner : Symbol(string(inner))
    elseif typ isa Symbol
        return typ
    else
        return Symbol(string(typ))
    end
end

# Resolve common type expressions without lowering top-level code.
function try_resolve_type(mod::Module, @nospecialize(ex))::Union{Nothing, Some{Any}}
    if ex isa Symbol
        return Some{Any}(getglobal(mod, ex))
    elseif ex isa GlobalRef
        return Some{Any}(getglobal(ex.mod, ex.name))
    elseif ex isa QuoteNode
        return Some{Any}(ex.value)
    elseif Meta.isexpr(ex, :.) && length(ex.args) == 2 && ex.args[2] isa QuoteNode
        parent = try_resolve_type(mod, ex.args[1])
        parent === nothing && return nothing
        val = something(parent)
        val isa Module || return nothing
        return Some{Any}(getglobal(val, ex.args[2].value))
    elseif Meta.isexpr(ex, :curly)
        args = Vector{Any}(undef, length(ex.args))
        for i in 1:length(ex.args)
            arg = try_resolve_type(mod, ex.args[i])
            arg === nothing && return nothing
            args[i] = something(arg)
        end
        return Some{Any}(Core.apply_type(args...))
    elseif !(ex isa Expr)
        return Some{Any}(ex)
    else
        return nothing
    end
end

function resolve_type(mod::Module, ex)
    if Meta.isexpr(ex, :escape) || Meta.isexpr(ex, :var"hygienic-scope")
        return resolve_type(mod, ex.args[1])
    end
    typ = try_resolve_type(mod, ex)
    return typ === nothing ? Base.eval(mod, ex) : something(typ)
end

function method_family(sel::AbstractString)
    head = replace(first(split(sel, ':'; limit=2)), r"^_+" => "")
    for family in ("alloc", "new", "copy", "mutableCopy", "init")
        startswith(head, family) || continue
        family_end = ncodeunits(family)
        if ncodeunits(head) == family_end
            return Symbol(family)
        end
        next = head[family_end + 1]
        'a' <= next <= 'z' || return Symbol(family)
    end
    return nothing
end

function nullable_object(rettyp)
    rettyp isa Union || return nothing
    typs = Base.uniontypes(rettyp)
    length(typs) == 2 || return nothing
    if typs[1] === Nothing
        objtyp = typs[2]
    elseif typs[2] === Nothing
        objtyp = typs[1]
    else
        return nothing
    end
    objtyp <: Object || return nothing
    return objtyp
end

function objc_ccall_rettyp(rettyp)
    objtyp = nullable_object(rettyp)
    objtyp !== nothing && return id{objtyp}
    return rettyp <: Object ? id{rettyp} : rettyp
end

# How to wrap the raw result of a send: `:none` for non-object results, and otherwise
# `:retain` or `:adopt` to take ownership as a managed wrapper (depending on the selector's
# method family), or `:borrow` for an unmanaged wrapper.
function objc_wrap_kind(rettyp, sel)
    objtyp = something(nullable_object(rettyp), rettyp)
    objtyp <: Object || return :none
    family = method_family(sel)
    if is_managed_wrapper(objtyp)
        return family === nothing ? :retain : :adopt
    else
        family === nothing || error("ObjectiveC call: owned-family selector `$sel` cannot return unmanaged wrapper $objtyp; use `::id{$objtyp}` and release manually, or declare the wrapper with `managed=true`")
        return :borrow
    end
end

# Wrap the raw result of a send. This runs while the send's autorelease pool is still active,
# so it must not throw: a `nil` result for a non-nullable object type is returned as
# `nothing` here, and rejected once the pool has been popped.
@inline function objc_wrap_object(::Val{W}, ::Type{O}, raw) where {W, O}
    W === :retain && return Foundation.retain(O, raw)
    W === :adopt && return Foundation.adopt(O, raw)
    return O(raw)
end

@inline objc_wrap_result(::Val{:none}, ::Type, raw) = raw
@inline objc_wrap_result(w::Val, ::Type{O}, raw) where {O} =
    raw == nil ? nothing : objc_wrap_object(w, O, raw)

function objc_wrap_return(ret, rettyp, sel)
    kind = objc_wrap_kind(rettyp, sel)
    kind === :none && return ret
    objtyp = something(nullable_object(rettyp), rettyp)
    return :($ret == $ObjectiveC.nil ? nothing :
             $ObjectiveC.objc_wrap_object($(Val(kind)), $objtyp, $ret))
end

@inline objc_check_result(::Val{false}, ret) = ret
@inline objc_check_result(::Val{true}, ret) = ret === nothing ? throw(UndefRefError()) : ret

function objc_check_return(ret, rettyp)
    rettyp <: Object || return ret
    return :($ret === nothing ? throw(UndefRefError()) : $ret)
end

# Sends returning a raw pointer at +0 are not pooled: the pointer is typically only valid
# until the enclosing autorelease pool drains, so the caller has to provide that pool.
function objc_pooled(rettyp, sel)
    method_family(sel) === nothing || return true
    return !(rettyp <: id || rettyp <: Ptr)
end

function objcm(mod, ex)
    # handle a single call, [dst method: param::typ]::typ

    # parse the call return type
    Meta.isexpr(ex, :(::)) || callerror("missing return type")
    call, rettyp = ex.args

    # we need the return type at macro definition time in order to determine the ABI
    rettyp = resolve_type(mod, rettyp)::Type

    # parse the call
    if Meta.isexpr(call, :vcat)
        call = flatvcat(call)
    end
    Meta.isexpr(call, :hcat) || return esc(call)
    obj, method, args... = call.args

    # argument should be typed expressions
    argnames, argvals, argtyps = [], [], []
    function parse_argument(arg; named=true)
        # name before the parameter (name:value::type) is optional
        if Meta.isexpr(arg, :call) && arg.args[1] == :(:)
            # form: name:value::typ
            name = String(arg.args[2])
            arg = arg.args[3]
        else
            name = nothing
        end
        push!(argnames, name)

        Meta.isexpr(arg, :(::)) || callerror("missing argument type")
        local value, typ = arg.args
        if value isa QuoteNode
            # nameless params are parsed as a symbol
            # (there's an edge case when using e.g. `:length(x)::typ`, causing the `length`
            #  to be parsed as a symbol, but you should just use a param name in that case)
            value = value.value
        end
        push!(argvals, value)
        push!(argtyps, typ)
    end

    # the method may be a plain symbol, or already contain the first arg
    if Meta.isexpr(method, :call) && method.args[1] == :(:)
        _, method, arg = method.args
        isa(method, Symbol) || callerror("method name must be a literal symbol")
        parse_argument(arg)
    elseif !isa(method, Symbol)
        callerror("method name must be a literal")
    end

    # deconstruct the remaining arguments
    for arg in args
        # first arg should always be part of the method
        isempty(argnames) && callerror("first argument should be part of the method (i.e., don't use a space between the method and :param)")

        parse_argument(arg)
    end

    # with the method and all args known, we can determine the selector
    sel = String(method) * join(map(name->something(name,"")*":", argnames))

    # the object should be a class (single symbol) or an instance (var + typeassert)
    ex = if obj isa Symbol
        # class
        class_message(obj, sel, rettyp, argtyps, argvals)
    elseif Meta.isexpr(obj, :(::))
        # instance
        value, typ = obj.args
        label = objc_label(typ)
        if value isa Expr
            # possibly dealing with a nested expression, so recurse
            quote
                obj = $(objcm(mod, obj))
                $(instance_message(:obj, esc(typ), sel, rettyp, argtyps, argvals, label))
            end
        else
            instance_message(esc(value), esc(typ), sel, rettyp, argtyps, argvals, label)
        end
    else
        callerror("object must be a class or typed instance")
    end

    return ex
end

# argument renderers, for tracing functionality
render(io, obj) = Core.print(io, repr(obj))
# `Object` is a UnionAll (`Object{K}`), so `id{Object}` has `T === Object` as a
# UnionAll value without a `.name` slot. Strip to the underlying DataType where
# possible, otherwise fall back to `nameof`.
type_short_name(T::DataType) = String(T.name.name)
type_short_name(T::UnionAll) = type_short_name(Base.unwrap_unionall(T))
type_short_name(T) = string(nameof(T))
function render(io, ptr::id{T}) where T
    Core.print(io, "(id<", type_short_name(T), ">)0x", string(UInt(ptr), base=16, pad = Sys.WORD_SIZE>>2))
end
function render(io, ptr::Ptr{T}) where T
    Core.print(io, "(", type_short_name(T), "*)0x", string(UInt(ptr), base=16, pad = Sys.WORD_SIZE>>2))
end
## mimic ccall's conversion
function render_c_arg(io, obj, typ)
    GC.@preserve obj begin
        ptr = Base.unsafe_convert(typ, Base.cconvert(typ, obj))
        render(io, ptr)
    end
end

# `Out{T}` arguments are passed to Objective-C as a pointer to an object slot.
function is_out_type(typ)
    Meta.isexpr(typ, :curly) || return false
    head = typ.args[1]
    return head === :Out || head == :(ObjectiveC.Out) || head === GlobalRef(ObjectiveC, :Out)
end
objc_ccall_argtyp(typ) = is_out_type(typ) ?
    :(Ptr{$ObjectiveC.id{$(esc(typ.args[2]))}}) : esc(typ)

# Emit a message send as a self-contained operation, evaluating to the wrapped result.
#
# The send, and taking ownership of its result and `Out` arguments, happens in its own
# autorelease pool. Objects the callee autoreleases are thus released when the call
# returns, and the pool doesn't span a task switch, which could make pools pop out of order
# (that is, unless the callee calls back into Julia code that yields, which `@objcblock`
# callables are not allowed to do).
# Argument conversion and checks happen before pushing the pool, and wrapping the result
# cannot throw, so the pool is always popped without needing an exception handler.
#
# The send itself is GC-safe, so that the GC can run during long-running calls.
function emit_send(receiver, receiver_typ, rettyp, sel, argtyps, argvals)
    ccall_rettyp = objc_ccall_rettyp(rettyp)
    msgsend_fn = ABI.use_stret(ccall_rettyp) ? :objc_msgSend_stret : :objc_msgSend

    vals = Any[receiver, :sel, map(esc, argvals)...]
    typs = Any[receiver_typ, :(Ptr{Cvoid}), map(objc_ccall_argtyp, argtyps)...]
    outs = [false, false, map(is_out_type, argtyps)...]
    converted = [Symbol("converted_arg$i") for i in 1:length(vals)]
    unsafe = [Symbol("unsafe_arg$i") for i in 1:length(vals)]

    send = @static if VERSION >= v"1.12"
        argpairs = Any[Expr(:(::), val, typ) for (val, typ) in zip(unsafe, typs)]
        Expr(:macrocall, GlobalRef(Base, Symbol("@ccall")), LineNumberNode(0, :none),
             Expr(:(=), :gc_safe, true),
             Expr(:(::), Expr(:call, msgsend_fn, argpairs...), ccall_rettyp))
    else
        # Julia 1.10/1.11 lack `gc_safe`, so transition manually. That is only safe
        # because callbacks into Julia transition back to GC-unsafe, and because no GC
        # operations (like argument conversion) happen while in the GC-safe region.
        quote
            gc_state = ccall(:jl_gc_safe_enter, Int8, ())
            ret = ccall($(QuoteNode(msgsend_fn)), $ccall_rettyp, ($(typs...),), $(unsafe...))
            ccall(:jl_gc_safe_leave, Cvoid, (Int8,), gc_state)
            ret
        end
    end

    pooled = objc_pooled(rettyp, sel)
    body = quote
        $((:($u = Base.unsafe_convert($t, $c)) for (u, t, c) in zip(unsafe, typs, converted))...)
        $(pooled ? :(pool = ccall(:objc_autoreleasePoolPush, Ptr{Cvoid}, ())) : nothing)
        raw_ret = $send
        $((:($ObjectiveC.claim_out!($c)) for (c, out) in zip(converted, outs) if out)...)
        wrapped_ret = $(objc_wrap_return(:raw_ret, rettyp, sel))
        $(pooled ? :(ccall(:objc_autoreleasePoolPop, Cvoid, (Ptr{Cvoid},), pool)) : nothing)
        wrapped_ret
    end

    objtyp = something(nullable_object(rettyp), rettyp)
    quote
        $(objtyp <: Object ? :($ObjectiveC.check_available($objtyp)) : nothing)
        $((:($c = Base.cconvert($t, $v)) for (c, t, v) in zip(converted, typs, vals))...)
        ret = GC.@preserve $(converted...) $body
        $(objc_check_return(:ret, rettyp))
    end
end

# `@objc` is often the whole body of tiny wrapper/property methods. The inline
# gc-safe transition enlarged that body enough to miss the inliner in loops, so
# mark the generated expression inline while keeping the traced send emitted once.
function class_message(class_name, msg, rettyp, argtyps, argvals)
    # We follow Julia's ABI implementation, so ccall/@ccall will handle the sret box.
    send = emit_send(:class, :(Ptr{Cvoid}), rettyp, msg, argtyps, argvals)

    quote
        $(Expr(:meta, :inline))
        class = $(objc_class_expr(class_name))
        sel = $(objc_selector_expr(msg))
        @static if $tracing
            io = Core.stderr
            Core.print(io, "+ [", $(String(class_name)), " ", $(String(msg)))
            for (arg, typ) in zip([$(map(esc, argvals)...)], [$(map(esc, argtyps)...)])
                Core.print(io, " ")
                render_c_arg(io, arg, typ)
            end
            Core.println(io, "]")
        end
        # Runtime tracing hook (see tracing.jl): one global read + predicted branch when off.
        obj_sub = tracing_subscriber[]
        obj_t0 = obj_sub == C_NULL ? UInt64(0) : tracing_clock()
        ret = $send
        obj_sub == C_NULL || tracing_dispatch(obj_sub, $(QuoteNode(Symbol(class_name))),
                                              $(QuoteNode(Symbol(msg))), obj_t0, tracing_clock())
        @static if $tracing
            if $rettyp !== Nothing
                Core.print(io, "  ")
                render(io, ret)
                Core.println(io)
            end
        end
        ret
    end
end

# Shared implementations of the most common instance sends, with zero arguments (e.g.
# property getters) or one (setters). Expanding the argument conversion, autorelease pool,
# tracing hook and result wrapping at every call site makes methods that contain many sends,
# like the `objc_getproperty` methods generated by `@objcproperties`, large. That is costly:
# loading a package image decompresses the source of every method that references bindings
# of other packages. These helpers implement the same steps as `emit_send` and
# `instance_message`, in the same order, and are inlined into the call site. The call site
# passes the result of `objc_send_begin` and then the converted argument, so the argument
# is evaluated after the steps that precede it in `emit_send`. As there, arguments are
# converted before pushing the autorelease pool, and wrapping the result cannot throw.
#
# `wrap` is how to wrap the result (see `objc_wrap_kind`), `P` whether to push an
# autorelease pool, `O` the object type of the result, and `check` whether a `nil` result
# is an error.
@inline function objc_send_begin(::Type{O}, sel, instance) where {O}
    selptr = sel()
    sub = tracing_subscriber[]
    t0 = sub == C_NULL ? UInt64(0) : tracing_clock()
    O <: Object && check_available(O)
    return selptr, sub, t0, Base.cconvert(id{Object}, instance)
end
@inline function objc_send(::Type{CR}, wrap::Val, ::Val{P}, ::Type{O}, check::Val,
                           (selptr, sub, t0, c1), label::Symbol, msg::Symbol) where {CR, P, O}
    ret = GC.@preserve c1 begin
        u1 = Base.unsafe_convert(id{Object}, c1)
        pool = P ? ccall(:objc_autoreleasePoolPush, Ptr{Cvoid}, ()) : C_NULL
        raw = objc_msgsend(CR, Tuple{id{Object}, Ptr{Cvoid}}, u1, selptr)
        wrapped = objc_wrap_result(wrap, O, raw)
        P && ccall(:objc_autoreleasePoolPop, Cvoid, (Ptr{Cvoid},), pool)
        wrapped
    end
    ret = objc_check_result(check, ret)
    sub == C_NULL || tracing_dispatch(sub, label, msg, t0, tracing_clock())
    return ret
end
@inline function objc_send(::Type{CR}, wrap::Val, ::Val{P}, ::Type{O}, check::Val,
                           (selptr, sub, t0, c1), label::Symbol, msg::Symbol,
                           ::Type{A1}, c2) where {CR, P, O, A1}
    ret = GC.@preserve c1 c2 begin
        u1 = Base.unsafe_convert(id{Object}, c1)
        u2 = Base.unsafe_convert(A1, c2)
        pool = P ? ccall(:objc_autoreleasePoolPush, Ptr{Cvoid}, ()) : C_NULL
        raw = objc_msgsend(CR, Tuple{id{Object}, Ptr{Cvoid}, A1}, u1, selptr, u2)
        wrapped = objc_wrap_result(wrap, O, raw)
        P && ccall(:objc_autoreleasePoolPop, Cvoid, (Ptr{Cvoid},), pool)
        wrapped
    end
    ret = objc_check_result(check, ret)
    sub == C_NULL || tracing_dispatch(sub, label, msg, t0, tracing_clock())
    return ret
end

@static if VERSION >= v"1.12"
    # `ccall` only accepts literal types (or type parameters nested in them), so generate the
    # GC-safe `objc_msgSend` call for every signature the helpers above need. Expanding
    # `@ccall` in the generator would compile the macro in every session that needs a new
    # signature, so substitute the types into expansions made when compiling this package,
    # stored as immutable trees so that generated code can't depend on mutated state.
    struct ExprTemplate
        head::Symbol
        args::Core.SimpleVector
    end
    freeze(ex::Expr) = ExprTemplate(ex.head, Core.svec(map(freeze, ex.args)...))
    freeze(ex) = ex

    const msgsend_templates = map((2, 3)) do nargs
        argpairs = [:($(Symbol(:arg, i))::$(Symbol(:T, i))) for i in 1:nargs]
        freeze(macroexpand(@__MODULE__, :(@ccall gc_safe=true objc_msgSend($(argpairs...))::R)))
    end

    substitute(ex::ExprTemplate, subs) =
        Expr(ex.head, Any[substitute(arg, subs) for arg in ex.args]...)
    substitute(ex::Symbol, subs) = get(subs, ex, ex)
    substitute(ex, subs) = ex

    function msgsend_expr(@nospecialize(rettyp), argtyps::Core.SimpleVector)
        subs = Dict{Symbol,Any}(:R => rettyp)
        for i in 1:length(argtyps)
            subs[Symbol(:T, i)] = argtyps[i]
            subs[Symbol(:arg, i)] = :(args[$i])
        end
        send = substitute(msgsend_templates[length(argtyps) - 1], subs)
        return Expr(:block, Expr(:meta, :inline), send)
    end
    # the generator runs whenever a new signature is inferred, so don't compile it then
    precompile(msgsend_expr, (Any, Core.SimpleVector))

    @generated objc_msgsend(::Type{CR}, ::Type{AT}, args...) where {CR, AT<:Tuple} =
        msgsend_expr(CR, AT.parameters)
end

# Emit a call to `objc_send` for the sends it supports, or return `nothing` to have
# `instance_message` expand the send. That covers sends with more arguments, with `Out`
# arguments (which need to be claimed), or returning a struct through `objc_msgSend_stret`
# (on x86_64), as well as compile-time tracing (which prints the arguments) and Julia
# versions without `gc_safe` calls or `SelRef`.
function shared_instance_message(instance, msg, rettyp, argtyps, argvals, class_label)
    @static VERSION >= v"1.12" || return nothing
    tracing && return nothing
    length(argvals) <= 1 || return nothing
    any(is_out_type, argtyps) && return nothing
    ccall_rettyp = objc_ccall_rettyp(rettyp)
    ABI.use_stret(ccall_rettyp) && return nothing

    objtyp = something(nullable_object(rettyp), rettyp)
    begun = Expr(:call, GlobalRef(ObjectiveC, :objc_send_begin), objtyp,
                 SelRef(String(msg)), instance)
    args = Any[ccall_rettyp, Val(objc_wrap_kind(rettyp, msg)), Val(objc_pooled(rettyp, msg)),
               objtyp, Val(rettyp <: Object), begun,
               QuoteNode(class_label), QuoteNode(Symbol(msg))]
    if length(argvals) == 1
        argtyp = objc_ccall_argtyp(argtyps[1])
        push!(args, argtyp, :(Base.cconvert($argtyp, $(esc(argvals[1])))))
    end
    return quote
        $(Expr(:meta, :inline))
        $(Expr(:call, GlobalRef(ObjectiveC, :objc_send), args...))
    end
end

function instance_message(instance, typ, msg, rettyp, argtyps, argvals, class_label=:id)
    shared = shared_instance_message(instance, msg, rettyp, argtyps, argvals, class_label)
    shared === nothing || return shared

    # TODO: use the instance type `typ` to verify when in validation mode?
    # We follow Julia's ABI implementation, so ccall/@ccall will handle the sret box.
    send = emit_send(instance, :(id{Object}), rettyp, msg, argtyps, argvals)

    quote
        $(Expr(:meta, :inline))
        sel = $(objc_selector_expr(msg))
        @static if $tracing
            io = Core.stderr
            Core.print(io, "- [")
            render_c_arg(io, $instance, $typ)
            Core.print(io, " ", $(String(msg)))
            for (arg, typ) in zip([$(map(esc, argvals)...)], [$(map(esc, argtyps)...)])
                Core.print(io, " ")
                render_c_arg(io, arg, typ)
            end
            Core.println(io, "]")
        end
        # Runtime tracing hook (see tracing.jl): one global read + predicted branch when off.
        obj_sub = tracing_subscriber[]
        obj_t0 = obj_sub == C_NULL ? UInt64(0) : tracing_clock()
        ret = $send
        obj_sub == C_NULL || tracing_dispatch(obj_sub, $(QuoteNode(class_label)),
                                              $(QuoteNode(Symbol(msg))), obj_t0, tracing_clock())
        @static if $tracing
            if $rettyp !== Nothing
                Core.print(io, "  ")
                render(io, ret)
                Core.println(io)
            end
        end
        ret
    end
end

# TODO: support availability
macro objc(ex)
    objcm(__module__, ex)
end

# Wrapper Classes

wrappererror(msg) = error("""ObjectiveC wrapper: $msg
                             Use `@objcwrapper Class` or `Class <: SuperType`; see `?@objcwrapper` for more details.""")

"""
    @objcwrapper [kwargs] name [<: super]

Define a Julia struct that wraps an Objective-C object pointer.

Each declaration generates three names:

  * an abstract `nameKind <: superKind` in a parallel lattice mirroring the
    ObjC class hierarchy;
  * a concrete `struct name <: Object{nameKind}` (or `mutable struct` when
    `managed=true`) holding a `ptr::id{name}` field; managed wrappers also
    carry an atomic ownership flag used by eager `release`;
  * a `const nameLike = Object{<:nameKind}` alias for use in polymorphic
    method signatures (not exported — it's a tool for writing methods, not
    part of the user-facing API).

Methods on the concrete leaf are monomorphic: `f(x::name)` will *not* match a
later `@objcwrapper Sub <: name`. Write polymorphic methods against the
`Like` alias instead:

```julia
is_kind_of(obj::NSObjectLike, cls::Class) =
    @objc [obj::id{NSObject} isKindOfClass:cls::Class]::Bool
```

Plain leaf methods are appropriate when the class has no wrapped subclasses,
or when you specifically want to refuse them.

Keyword arguments:

  * `managed`: if `true` (the default), define the wrapper as a mutable struct
    that can participate in explicit Objective-C ownership via `adopt(T, ptr)`
    and `retain(T, ptr)`. The bare `T(ptr)` constructor never takes ownership
    or attaches a finalizer; creation sites must choose `adopt` for +1 pointers
    from `new`/`alloc`/`copy`/`mutableCopy` families, or `retain` for borrowed
    +0 pointers. `@objc [...]::T` does this automatically for managed
    wrappers, using the selector's method family to choose `adopt` or `retain`.
  * `managed=false`: opt out of ownership. The wrapper is immutable and
    `isbits`, so values are cheap to pass and store densely, but they never
    retain or release the underlying Objective-C object. `T(ptr)` and
    `@objc [...]::T` produce borrowed references; `adopt(T, ptr)` and
    `retain(T, ptr)` throw. Owned-family methods such as `new`, `alloc`,
    `copy`, `mutableCopy`, and `init` must not return directly as an unmanaged
    wrapper, because that would leak the +1 object; use `::id{T}` and release
    manually or keep the wrapper managed.
    `::Union{Nothing,T}` is supported for both managed and unmanaged wrappers:
    non-`nil` managed results follow the same `adopt`/`retain` behavior as
    `::T`, while non-`nil` unmanaged results are borrowed wrappers.
    Since every `@objc` call drains its own autorelease pool before returning,
    nothing keeps a borrowed object alive except its other owners. Use
    `managed=false` only for objects whose lifetime is guaranteed otherwise:
    process-lifetime singletons, objects owned by another object that is kept
    alive, objects released manually, or special objects such as blocks and
    dispatch objects.
  * `availability`: a `PlatformAvailability` describing the OS/version
    availability of the class.
  * `comparison`: if `true` (default `managed`), `==` and `hash` compare objects of
    the wrapper class by identity, i.e., by their pointer.
"""
macro objcwrapper(ex...)
    def = ex[end]
    kwargs = ex[1:end-1]

    # parse kwargs
    comparison = nothing
    managed = nothing
    availability = nothing
    for kw in kwargs
        if kw isa Expr && kw.head == :(=)
            kw, value = kw.args
            if kw == :comparison
                value isa Bool || wrappererror("comparison keyword argument must be a literal boolean")
                comparison = value
            elseif kw == :managed
                value isa Bool || wrappererror("managed keyword argument must be a literal boolean")
                managed = value
            elseif kw == :availability
                availability = get_avail_exprs(__module__, value)
            else
                wrappererror("unrecognized keyword argument: $kw")
            end
        else
            wrappererror("invalid keyword argument: $kw")
        end
    end
    managed = something(managed, true)
    comparison = something(comparison, managed)

    # parse class definition
    if Meta.isexpr(def, :(<:))
        name, super = def.args
    elseif def isa Symbol
        name = def
        # qualified so `@objcwrapper Foo` works even without `using ObjectiveC`
        super = :($ObjectiveC.Object)
    else
        wrappererror()
    end

    # The parallel `${name}Kind` lives *next to* the struct (rather than as a
    # separate trait function): the struct's supertype embeds it directly via
    # `Object{$kindname}`. The Kind type itself must be declared before the
    # struct because the supertype clause references it; the super's Kind has
    # to exist already (same ordering rule the old design imposed via
    # `<:Object`).
    kindname = Symbol(name, "Kind")
    likename = Symbol(name, "Like")

    # Define the concrete struct and check availability during expansion.
    avail_check = if is_available(availability)
        nothing
    else
        :(throw($UnavailableError(Symbol($(QuoteNode(name))), $availability)))
    end
    structbody = if managed
        quote
            ptr::$ObjectiveC.id{$name}
            @atomic owned::Bool
            function $name(ptr::$ObjectiveC.id)
                $avail_check
                ptr == $ObjectiveC.nil && throw(UndefRefError())
                new(ptr, false)
            end
        end
    else
        quote
            ptr::$ObjectiveC.id{$name}
            function $name(ptr::$ObjectiveC.id)
                $avail_check
                ptr == $ObjectiveC.nil && throw(UndefRefError())
                new(ptr)
            end
        end
    end
    structdef = Expr(:struct, managed, :($name <: $ObjectiveC.Object{$kindname}), structbody)

    ex = quote
        # Kind has to come *before* the struct definition so the supertype
        # clause `Object{$kindname}` can resolve it.
        abstract type $kindname <: $ObjectiveC.classkind($super) end

        $structdef

        # Polymorphic alias: `Object{<:$kindname}` matches the concrete leaf
        # and every wrapped subclass via native Julia subtyping. Not
        # exported — like `$kindname`, it's an implementation aid for
        # *writing* methods, not part of the user-facing API.
        const $likename = $ObjectiveC.Object{<:$kindname}

        # `classkind(::Type{$name})` falls through to the generic
        # `classkind(::Type{<:Object{K}})` method declared in syntax.jl; no
        # per-class definition needed.

        $ObjectiveC.objc_traits(::Type{$name}) =
            (parent=$super,
             unavailable=$(is_available(availability) ? nothing : availability),
             comparison=$comparison)
    end

    esc(ex)
end

# Use `getfield` to bypass any user-defined `getproperty` (e.g., from
# `@objcproperties`) when accessing the pointer slot.
Base.pointer(obj::Object) = getfield(obj, :ptr)

function Base.:(==)(a::Object, b::Object)
    T = typeof(a)
    if T === typeof(b) && compare_by_pointer(T)
        pointer(a) == pointer(b)
    else
        objc_isequal(a, b)
    end
end

Base.hash(obj::Object, h::UInt) =
    compare_by_pointer(typeof(obj)) ? hash(pointer(obj), h) :
                                      invoke(hash, Tuple{Any,UInt}, obj, h)

# when passing a single object, we automatically convert it to an object pointer
Base.unsafe_convert(T::Type{<:id}, obj::Object) = convert(T, pointer(obj))

# when passing an array of objects, perform recursive conversion to object pointers
# this is similar to Base.RefArray, which is used for conversion to regular pointers.
struct idArray{T}
    ids::Vector{id{T}}
    roots::Vector{<:Object}
end
Base.cconvert(T::Type{<:id}, objs::Vector{<:Object}) =
    idArray{eltype(T)}([pointer(obj) for obj in objs], objs)
Base.unsafe_convert(T::Type{<:id}, arr::idArray) =
    reinterpret(T, pointer(arr.ids))


# Property Accessors

# Property access dispatches through the wrapper hierarchy.
Base.getproperty(object::Object, field::Symbol) =
    objc_getproperty(typeof(object), object, field)
Base.setproperty!(object::Object, field::Symbol, value::Any) =
    objc_setproperty!(typeof(object), object, field, value)
Base.propertynames(object::Object) = objc_propertynames(typeof(object))

# Default `objc_propertynames` walks the ObjC parent chain. `@objcproperties`
# emits a more specific method per class that merges the class's own list
# with the parent's; without that method, this fallback ensures a child
# wrapper still surfaces its ancestor's properties.
@inline objc_propertynames(::Type{T}) where {T<:Object} =
    objc_propertynames(objc_parent(T))
@inline objc_propertynames(::Nothing) = Symbol[]

# Generic property accessors used by `@objcproperties`-generated dispatch.
# When a class has no override, walk the Objective-C parent chain. The chain
# bottoms out at `nothing` (the sentinel returned by `objc_parent(::Type{Object})`),
# at which point we fall back to the default `getfield`/`setfield!`.
@inline objc_getproperty(::Nothing, obj, field::Symbol) = getfield(obj, field)
@inline objc_getproperty(::Type{T}, obj, field::Symbol) where {T<:Object} =
    objc_getproperty(objc_parent(T), obj, field)
@inline objc_setproperty!(::Nothing, obj, field::Symbol, value) =
    setfield!(obj, field, value)
@inline objc_setproperty!(::Type{T}, obj, field::Symbol, value) where {T<:Object} =
    objc_setproperty!(objc_parent(T), obj, field, value)

propertyerror(s::String) = error("""Objective-C property declaration: $s.
                                    Refer to the @objcproperties docstring for more details.""")

function process_property!(properties, mod, ex)
    isa(ex, LineNumberNode) && return
    Meta.isexpr(ex, :macrocall) || propertyerror("invalid property declaration $ex")

    # split the contained macrocall into its parts
    cmd = ex.args[1]
    args = []
    kwargs = Dict()
    for arg in ex.args[2:end]
        isa(arg, LineNumberNode) && continue
        if isa(arg, Expr) && arg.head == :(=)
            kwargs[arg.args[1]] = arg.args[2]
        else
            push!(args, arg)
        end
    end

    # if we're dealing with `@static`, so recurse into the block
    # TODO: liberally support all unknown macros?
    if cmd == Symbol("@static")
        ex = macroexpand(mod, ex; recursive=false)
        if ex !== nothing
            for arg in ex.args
                process_property!(properties, mod, arg)
            end
        end
    else
        push!(properties, (; cmd, args, kwargs))
    end
end

"""
    @objcproperties ObjCType begin
        @autoproperty myProperty::ObjCType [type=JuliaType] [setter=setMyProperty] [getter=getMyProperty] [availability::PlatformAvailability]

        @getproperty myProperty function(obj)
            ...
        end
        @setproperty! myProperty function(obj, value)
            ...
        end
    end

Helper macro for automatically generating definitions for the `propertynames`,
`getproperty`, and `setproperty!` methods for an Objective-C type. The first argument
`ObjCType` is the Julia type corresponding to the Objective-C type, and following block
contains a series of property declarations:

- `@autoproperty myProperty::ObjCType`: automatically generate a definition for accessing
  property `myProperty` that has Objective-C type `ObjCType` (typically a pointer type like
  `id{AnotherObjCType}`). Several keyword arguments are supported:
  - `type`: specifies the Julia type that the property value should be converted to by
    calling `convert(type, value)`. Note that this is not needed for `id{ObjCType}`
    properties, which are automatically converted to `ObjCType` objects (after a `nil`
    check, returning `nothing` if the check fails).
  - `setter`: specifies the name of the Objective-C setter method. Without this, no
    `setproperty!` definition will be generated.
  - `getter`: specifies the name of the Objective-C getter method. Without this, the
    getter method is assumed to be identical to the property.
  - `availability`: A `PlatformAvailability` object that represents the availability of the property.
- `@getproperty myProperty function(obj) ... end`: define a custom getter for the property.
  The function should take a single argument `obj`, which is the object that the property is
  being accessed on. The function should return the property value.
- `@setproperty! myProperty function(obj, value) ... end`: define a custom setter for the
  property. The function should take two arguments, `obj` and `value`, which are the object
  that the property is being set on, and the value that the property is being set to,
  respectively.
"""
macro objcproperties(typ, ex)
    isa(typ, Symbol) || propertyerror("expected a type name")
    Meta.isexpr(ex, :block) || propertyerror("expected a block of property declarations")

    propertynames = Set{Symbol}()
    read_properties = Dict{Symbol,Expr}()
    write_properties = Dict{Symbol,Expr}()

    # collect property declarations
    properties = []
    for arg in ex.args
        process_property!(properties, __module__, arg)
    end

    for (cmd, args, kwargs) in properties
        # there should only be a single positional argument,
        # containing the property name (and optionally its type)
        length(args) >= 1 || propertyerror("$cmd requires a positional argument")
        property_arg = popfirst!(args)
        if property_arg isa Symbol
            property = property_arg
            srcTyp = nothing
        elseif Meta.isexpr(property_arg, :(::))
            property = property_arg.args[1]
            srcTyp = property_arg.args[2]
        else
            propertyerror("invalid property specification $(property_arg)")
        end
        push!(propertynames, property)

        # handle the various property declarations. this assumes :object and :value symbol
        # names for the arguments to `getproperty` and `setproperty!`, as generated below.
        if cmd == Symbol("@autoproperty")
            srcTyp === nothing && propertyerror("missing type for property $property")
            dstTyp = get(kwargs, :type, nothing)

            # for getproperty, we call the code generator directly to avoid the need to
            # escape the return type, breaking `@objc`s ability to look up the type in the
            # caller's module and decide on the appropriate ABI. that necessitates use of
            # :hygienic-scope to handle the mix of esc/hygienic code.

            availability = nothing
            if haskey(kwargs, :availability)
                availability = get_avail_exprs(__module__, kwargs[:availability])
            end
            availability = something(availability, PlatformAvailability[])

            getterproperty = if haskey(kwargs, :getter)
                kwargs[:getter]
            else
                property
            end
            if Meta.isexpr(srcTyp, :curly) && srcTyp.args[1] == :id
                objTyp = srcTyp.args[2]
                # object properties of a concrete wrapper type return that wrapper, which
                # for managed wrappers retains the object before the call's pool drains.
                # other object properties return a raw pointer, wrapped below.
                resolvedTyp = resolve_type(__module__, objTyp)
                retTyp = if isconcretetype(resolvedTyp) && resolvedTyp <: Object
                    :(Union{Nothing, $objTyp})
                else
                    srcTyp
                end
            else
                objTyp = nothing
                retTyp = srcTyp
            end

            avail_check = if is_available(availability)
                nothing
            else
                :(throw($UnavailableError(Symbol($(esc(typ)), ".", field), $availability)))
            end

            getproperty_ex = objcm(__module__, :([object::id{$(esc(typ))} $getterproperty]::$retTyp))
            getproperty_ex = quote
                $avail_check
                value = $(Expr(:var"hygienic-scope", getproperty_ex, @__MODULE__, __source__))
            end

            # if we're dealing with a raw object pointer, do a nil check and wrap it.
            if objTyp !== nothing && retTyp === srcTyp
                append!(getproperty_ex.args, (quote
                    value == nil && return nothing
                    value = $(esc(objTyp))(value)
                end).args)
            end

            # convert the value, if necessary
            if dstTyp !== nothing
                if objTyp !== nothing && retTyp !== srcTyp
                    append!(getproperty_ex.args, (quote
                        value === nothing && return nothing
                    end).args)
                end
                append!(getproperty_ex.args, (quote
                    value = convert($(esc(dstTyp)), value)
                end).args)
            end

            push!(getproperty_ex.args, :(return value))

            haskey(read_properties, property) && propertyerror("duplicate property $property")
            read_properties[property] = getproperty_ex

            if haskey(kwargs, :setter)
                setproperty_ex = objcm(__module__,
                    :([object::id{$(esc(typ))} $(kwargs[:setter]):value::$(esc(srcTyp))]::Nothing))
                setproperty_ex = Expr(:var"hygienic-scope", setproperty_ex,
                                      @__MODULE__, __source__)

                haskey(write_properties, property) && propertyerror("duplicate property $property")
                write_properties[property] = setproperty_ex
            end
        elseif cmd == Symbol("@getproperty")
            haskey(read_properties, property) && propertyerror("duplicate property $property")
            function_arg = popfirst!(args)
            read_properties[property] = quote
                f = $(esc(function_arg))
                f(object)
            end
        elseif cmd == Symbol("@setproperty!")
            haskey(write_properties, property) && propertyerror("duplicate property $property")
            function_arg = popfirst!(args)
            write_properties[property] = quote
                f = $(esc(function_arg))
                f(object, value)
            end
        else
            propertyerror("unrecognized property declaration $cmd")
        end

        isempty(args) || propertyerror("too many positional arguments")
    end

    # Generate the per-class `objc_propertynames`. `Base.propertynames` is
    # already emitted by `@objcwrapper` and routes through this method.
    propertynames_ex = quote
        function $ObjectiveC.objc_propertynames(::Type{$(esc(typ))})
            properties = [$(map(QuoteNode, collect(propertynames))...)]
            parent = $ObjectiveC.objc_parent($(esc(typ)))
            if parent !== nothing
                properties = union(properties, $ObjectiveC.objc_propertynames(parent))
            end
            return properties
        end
    end

    # generate `Base.getproperty` / `objc_getproperty` definitions. We define
    # `objc_getproperty(::Type{T}, obj, field)` rather than `Base.getproperty` directly, so
    # the ObjC parent chain can be walked at runtime via `objc_parent`. The wrapper
    # `Base.getproperty(obj::T, field) = objc_getproperty(T, obj, field)` is the user-facing
    # entry. The per-class method is `@inline`d so a literal `obj.length` propagates the
    # field symbol through both forwarders, letting Julia fold the `if field === :length`
    # cascade and infer the precise return type (without it, the body's return type degrades
    # to the Union of every property type in the ancestor chain).
    #
    # `object` is intentionally left untyped. The parent-chain walk forwards a subclass
    # instance to the parent's `objc_getproperty(::Type{Parent}, object, field)`, but the
    # concrete wrappers are flat leaves, so the subclass is *not* `<:Parent` — typing the
    # slot on `Parent` would fail to dispatch.
    getproperties_ex = quote end
    if !isempty(read_properties)
        current = nothing
        for (property, body) in read_properties
            test = :(field === $(QuoteNode(property)))
            if current === nothing
                current = Expr(:if, test, body)
                getproperties_ex = current
            else
                new = Expr(:elseif, test, body)
                push!(current.args, new)
                current = new
            end
        end

        # fall through to the ObjC parent chain
        final = :(return $ObjectiveC.objc_getproperty(
                    $ObjectiveC.objc_parent($(esc(typ))), object, field))
        push!(current.args, final)
        getproperties_ex = quote
            @inline function $ObjectiveC.objc_getproperty(::Type{$(esc(typ))}, object, field::Symbol)
                $getproperties_ex
            end
        end
    end

    # generate `Base.setproperty!` / `objc_setproperty!` definitions
    setproperties_ex = quote end
    if !isempty(write_properties)
        current = nothing
        for (property, body) in write_properties
            test = :(field === $(QuoteNode(property)))
            if current === nothing
                current = Expr(:if, test, body)
                setproperties_ex = current
            else
                new = Expr(:elseif, test, body)
                push!(current.args, new)
                current = new
            end
        end

        # fall through to the ObjC parent chain
        final = :(return $ObjectiveC.objc_setproperty!(
                    $ObjectiveC.objc_parent($(esc(typ))), object, field, value))
        push!(current.args, final)
        setproperties_ex = quote
            @inline function $ObjectiveC.objc_setproperty!(::Type{$(esc(typ))}, object,
                                                            field::Symbol, value::Any)
                $setproperties_ex
            end
        end
    end

    return quote
        $(propertynames_ex.args...)
        $(getproperties_ex.args...)
        $(setproperties_ex.args...)
    end
end
