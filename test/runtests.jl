using ObjectiveC
using Test

@testset "version" begin
    @test ObjectiveC.darwin_version() isa VersionNumber
    @test ObjectiveC.macos_version() isa VersionNumber
    @test ObjectiveC.is_macos(ObjectiveC.macos_version())
end

@testset "frameworks loaded" begin
    # Julia no longer links CoreFoundation (JuliaLang/julia#65577), so ObjectiveC.jl must
    # load the frameworks it wraps itself. Check in a fresh process, because anything else
    # in this test run may already have loaded them.
    script = """
        using ObjectiveC
        @assert ccall(:objc_getClass, Ptr{Cvoid}, (Cstring,), "NSString") != C_NULL
        @assert cglobal(:CFStringGetLength) != C_NULL
        """
    @test success(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $script`)
end

# Availability
@objcwrapper availability = macos(v"1000") TestWrapperNoIntro1 <: Object
@objcwrapper availability = macos(introduced = v"1000") TestWrapperNoIntro2 <: Object
@objcwrapper availability = test(introduced = v"1000") TestIgnore <: Object
@objcwrapper availability = macos(deprecated = v"1", obsoleted = v"2.3.4") TestWrapperObsolete <: Object
@objcwrapper availability = macos(introduced = v"1000", unavailable = true) TestWrapperUnavailable <: Object
@objcwrapper availability = macos(v"0") TestPropAvail <: Object
@objcproperties TestPropAvail begin
    @autoproperty length::Culong
    @autoproperty UTF8String::Ptr{Cchar} availability = macos(v"0")
    @autoproperty NoIntro1Property::Cint availability = macos(v"1000")
    @autoproperty NoIntro2Property::Cint availability = macos(introduced = v"1000")
    @autoproperty ObsoleteProperty::Cint availability = macos(deprecated = v"1", obsoleted = v"2.3")
    @autoproperty UnavailableProperty::Cint availability = macos(introduced = v"1000", unavailable = true)
end
@objcwrapper availability = [macos(v"1000")] TestVectUnavail <: Object
@objcwrapper availability = [macos(v"1000"), darwin(v"0")] TestVectMultiple1 <: Object
@objcwrapper availability = [macos(v"0"), darwin(v"1000")] TestVectMultiple2 <: Object
@objcwrapper availability = [macos(v"0"), darwin(v"0")] TestVectMultiple3 <: Object
@objcwrapper availability = [macos(v"0"), test(v"1000")] TestVectMultiple4 <: Object
@objcwrapper availability = [macos(v"0")] TestVectAvail <: Object
@objcproperties TestVectAvail begin
    @autoproperty length::Culong
    @autoproperty UTF8String::Ptr{Cchar} availability = [macos(v"0")]
    @autoproperty VectUnavailableProperty::Cint availability = [darwin(introduced = v"1000")]
end
@testset "availability" begin
    # wrapper
    let # not yet introduced arg version
        fakeidwrap = id{TestWrapperNoIntro1}(1)
        @test_throws "UnavailableError: `TestWrapperNoIntro1` was introduced on macOS v1000.0.0" TestWrapperNoIntro1(fakeidwrap)
    end
    let # not yet introduced kwarg version
        fakeidwrap = id{TestWrapperNoIntro2}(1)
        @test_throws "UnavailableError: `TestWrapperNoIntro2` was introduced on macOS v1000.0.0" TestWrapperNoIntro2(fakeidwrap)
    end
    let # Not-applicable platform ignored
        fakeidwrap = id{TestIgnore}(1)
        @test TestIgnore(fakeidwrap) isa TestIgnore
    end
    let # obsolete
        fakeidwrap = id{TestWrapperObsolete}(1)
        @test_throws "UnavailableError: `TestWrapperObsolete` is obsolete since macOS v2.3.4" TestWrapperObsolete(fakeidwrap)
    end
    let # unavailable
        fakeidwrap = id{TestWrapperUnavailable}(1)
        @test_throws "UnavailableError: `TestWrapperUnavailable` is not available on macOS" TestWrapperUnavailable(fakeidwrap)
    end
    let # not yet introduced in vector
        fakeidwrap = id{TestVectUnavail}(1)
        @test_throws "UnavailableError: `TestVectUnavail` was introduced on macOS v1000.0.0" TestVectUnavail(fakeidwrap)
    end
    let # not yet introduced in vector for multiple
        fakeidwrap = id{TestVectMultiple1}(1)
        @test_throws "UnavailableError: `TestVectMultiple1` was introduced on macOS v1000.0.0" TestVectMultiple1(fakeidwrap)
    end
    let # not yet introduced in vector for multiple
        fakeidwrap = id{TestVectMultiple2}(1)
        @test_throws "UnavailableError: `TestVectMultiple2` was introduced on Darwin v1000.0.0" TestVectMultiple2(fakeidwrap)
    end
    let # Make sure it does not error
        fakeidwrap = id{TestVectMultiple3}(1)
        @test TestVectMultiple3(fakeidwrap) isa TestVectMultiple3
    end
    let # Not-applicable platform ignored
        fakeidwrap = id{TestVectMultiple4}(1)
        @test TestVectMultiple4(fakeidwrap) isa TestVectMultiple4
    end

    # property
    str1 = "foo"
    prop = TestPropAvail(@objc [NSString stringWithUTF8String:str1::Ptr{UInt8}]::id{TestPropAvail})

    @test :length in propertynames(prop)
    @test :UTF8String in propertynames(prop)
    @test :NoIntro1Property in propertynames(prop)
    @test :NoIntro2Property in propertynames(prop)
    @test :ObsoleteProperty in propertynames(prop)
    @test :UnavailableProperty in propertynames(prop)

    @test prop.length == length(str1)
    @test unsafe_string(prop.UTF8String) == str1
    @test_throws "UnavailableError: `TestPropAvail.NoIntro1Property` was introduced on macOS v1000.0.0"  prop.NoIntro1Property
    @test_throws "UnavailableError: `TestPropAvail.NoIntro2Property` was introduced on macOS v1000.0.0"  prop.NoIntro2Property
    @test_throws "UnavailableError: `TestPropAvail.ObsoleteProperty` is obsolete since macOS v2.3.0" prop.ObsoleteProperty
    @test_throws "UnavailableError: `TestPropAvail.UnavailableProperty` is not available on macOS" prop.UnavailableProperty

    vectprop = TestVectAvail(@objc [NSString stringWithUTF8String:str1::Ptr{UInt8}]::id{TestVectAvail})
    @test_throws "UnavailableError: `TestVectAvail.VectUnavailableProperty` was introduced on Darwin v1000.0.0"  vectprop.VectUnavailableProperty

    @test_throws "`:templeos` is not a supported platform for `PlatformAvailability`" macroexpand(@__MODULE__, :(@objcwrapper availability = templeos(v"1000") TestBadAvail2 <: Object))
    @test_throws "`:templeos` is not a supported platform for `PlatformAvailability`" macroexpand(@__MODULE__, :(@objcwrapper availability = [templeos(v"1000")] TestBadAvail3 <: Object))
    @test_throws "`availability` keyword argument must be a valid `PlatformAvailability`" macroexpand(@__MODULE__, :(@objcwrapper availability = [6] TestBadAvail4 <: Object))
    @test_throws "`availability` keyword argument must be a valid `PlatformAvailability`" macroexpand(@__MODULE__, :(@objcwrapper availability = 6 TestBadAvail5 <: Object))
end

@testset "@objc macro" begin
    @test ObjectiveC.resolve_type(@__MODULE__, :(id{Object})) === id{Object}
    @test ObjectiveC.resolve_type(@__MODULE__, :(Type{<:Object})) == Type{<:Object}
    @test ObjectiveC.resolve_type(@__MODULE__, esc(:(Type{<:Object}))) == Type{<:Object}

    # class methods
    @objc [NSString new]::id{Object}
    data = "test"
    @objc [NSString stringWithUTF8String:data::Ptr{UInt8}]::id{Object}
    @objc [NSString stringWithUTF8String:"test"::Ptr{UInt8}]::id{Object}
    obj = @objc [NSString stringWithUTF8String:"test"::Ptr{UInt8}]::id{Object}

    # instance methods
    @objc [obj::id{Object} length]::UInt
    @objc [obj::id{Object} length]::UInt
    @test @objc [obj::id{Object} isEqualTo:obj::id{Object}]::Bool
    empty_str = @objc [NSString string]::id{Object}
    @objc [obj::id stringByReplacingOccurrencesOfString:empty_str::id{Object} withString:empty_str::id{Object}]::id{Object}

    # chained class + instance calls
    @objc [[NSString alloc]::id{Object} init]::id{Object}

    @test_throws "Couldn't find class ObjectiveCClassCacheRetry" (@objc [ObjectiveCClassCacheRetry new]::id{Object})
    ObjectiveC.createclass(:ObjectiveCClassCacheRetry, Class(:NSObject))
    retry_obj = @objc [ObjectiveCClassCacheRetry new]::id{Object}
    @test retry_obj != nil
end

@objcwrapper TestNSString <: Object
@testset "@objc calls" begin
    data = "test"
    ptr = @objc [NSString stringWithUTF8String:data::Ptr{UInt8}]::id{TestNSString}
    @test ptr isa id{TestNSString}
    @test class(ptr) isa Class
    @test "length" in methods(ptr)
    @test 4 == @objc [ptr::id length]::Culong

    obj = TestNSString(ptr)
    @test Base.unsafe_convert(id, obj) == ptr
    @test_throws UndefRefError TestNSString(nil)
end

# `@objcwrapper Foo` (no explicit parent) must work from a module that hasn't
# brought `Object` into scope; the default super has to be fully qualified.
module NoObjectImport
    import ..ObjectiveC
    import ..ObjectiveC: @objcwrapper
    @objcwrapper NoImportWrapper
end
@testset "@objcwrapper default super qualified" begin
    # `Object` is parametric on Kind, so the immediate supertype is a
    # parameterized `Object{NoImportWrapperKind}`. Subtyping into the
    # unparameterized umbrella still holds.
    @test NoObjectImport.NoImportWrapper <: ObjectiveC.Object
    @test ObjectiveC.objc_parent(NoObjectImport.NoImportWrapper) === ObjectiveC.Object
    @test ObjectiveC.is_managed_wrapper(NoObjectImport.NoImportWrapper)
    @test Base.ismutabletype(NoObjectImport.NoImportWrapper)
end

@objcproperties TestNSString begin
    @autoproperty length::Culong
    @static if true
        @autoproperty UTF8String::Ptr{Cchar}
    end
    @static if false
        @autoproperty NonExistingProperty::Cint
    end
end
@objcwrapper TestNSMutableString <: TestNSString
@objcproperties TestNSMutableString begin
    @setproperty! string function(obj, val)
        @objc [obj::id{TestNSMutableString} setString:val::id{TestNSString}]::Nothing
    end
end
@objcwrapper TestNSOperationQueue <: Object
@objcproperties TestNSOperationQueue begin
    @autoproperty name::id{TestNSString} setter=setName
end
# bare subclass: no `@objcproperties` of its own, used to verify that
# `propertynames` inherits the parent's property list.
@objcwrapper TestNSStringBareSub <: TestNSString
@testset "@objcproperties" begin
    # object with only read properties
    str1 = "foo"
    immut = TestNSString(@objc [NSString stringWithUTF8String:str1::Ptr{UInt8}]::id{TestNSString})

    @test :length in propertynames(immut)
    @test :UTF8String in propertynames(immut)
    @test :NonExistingProperty ∉ propertynames(immut)

    @test immut.length == length(str1)
    @test unsafe_string(immut.UTF8String) == str1

    # mutable object with a write property
    str2 = "barbar"
    mut = TestNSMutableString(@objc [NSMutableString stringWithUTF8String:str2::Ptr{UInt8}]::id{TestNSMutableString})

    @test :length in propertynames(mut)
    @test :UTF8String in propertynames(mut)
    @test :string in propertynames(mut)
    @test :NonExistingProperty ∉ propertynames(mut)

    @test mut.length == length(str2)
    @test unsafe_string(mut.UTF8String) == str2

    mut.string = immut
    @test mut.length == length(str1)
    @test unsafe_string(mut.UTF8String) == str1

    # mutable object using @autoproperty to generate a setter
    queue = TestNSOperationQueue(@objc [NSOperationQueue new]::id{TestNSOperationQueue})
    @test queue.name isa TestNSString
    @test unsafe_string(queue.name.UTF8String) != str1
    queue.name = immut
    @test unsafe_string(queue.name.UTF8String) == str1

    # subclass without its own @objcproperties block still surfaces the
    # parent's properties via propertynames.
    bare = TestNSStringBareSub(@objc [NSString stringWithUTF8String:str1::Ptr{UInt8}]::id{TestNSStringBareSub})
    @test :length in propertynames(bare)
    @test :UTF8String in propertynames(bare)
    @test bare.length == length(str1)

    # Const-prop on literal property access: `obj.length` must infer the
    # exact return type, not the Union of every property in the ancestor
    # chain. Regression guard for the `@inline objc_getproperty` cascade.
    get_len(s) = s.length
    @test Base.return_types(get_len, (TestNSString,))[1] === Culong
    @test Base.return_types(get_len, (TestNSStringBareSub,))[1] === Culong
end

@objcwrapper managed = false comparison = true TestTraitsChild <: TestNSString
# hand-written definitions of individual traits take precedence over `objc_traits`
@objcwrapper TestTraitsOverride <: Object
ObjectiveC.objc_parent(::Type{TestTraitsOverride}) = TestNSString
ObjectiveC.is_managed_wrapper(::Type{TestTraitsOverride}) = false
ObjectiveC.compare_by_pointer(::Type{TestTraitsOverride}) = false
ObjectiveC.check_available(::Type{TestTraitsOverride}) = error("TestTraitsOverride is unavailable")
@testset "@objcwrapper traits" begin
    @test ObjectiveC.objc_parent(TestNSString) === Object
    @test ObjectiveC.is_managed_wrapper(TestNSString)
    @test ObjectiveC.compare_by_pointer(TestNSString)
    @test ObjectiveC.check_available(TestNSString) === nothing

    @test ObjectiveC.objc_parent(TestTraitsChild) === TestNSString
    @test !ObjectiveC.is_managed_wrapper(TestTraitsChild)
    @test ObjectiveC.compare_by_pointer(TestTraitsChild)
    @test_throws UnavailableError ObjectiveC.check_available(TestWrapperNoIntro1)

    @test ObjectiveC.objc_parent(TestTraitsOverride) === TestNSString
    @test !ObjectiveC.is_managed_wrapper(TestTraitsOverride)
    @test !ObjectiveC.compare_by_pointer(TestTraitsOverride)
    @test_throws "TestTraitsOverride is unavailable" ObjectiveC.check_available(TestTraitsOverride)

    str = "foo"
    ptr = @objc [NSString stringWithUTF8String:str::Ptr{UInt8}]::id{TestTraitsOverride}
    obj = TestTraitsOverride(ptr)
    @test obj.length == length(str)
    @test :length in propertynames(obj)
    @test obj != TestTraitsOverride(ptr)
    ptr = reinterpret(id{TestNSString}, ptr)
    @test TestNSString(ptr) == TestNSString(ptr)
end

@testset "@objc blocks" begin
    # create a dummy class we'll register our blocks with
    # (no need to use @objcwrapper as we're not constructing an id{BlockWrapper})
    wrapper_class = ObjectiveC.createclass(:BlockWrapper, Class(:NSObject))
    ptr = @objc [BlockWrapper alloc]::id{Object}

    # use the same type signature for both methods
    types = (Cint, Object, Selector, Cint)
    typestr = ObjectiveC.encodetype(types...)

    @testset "simple" begin
        function addone(self, x::T) where T
            return x + one(T)
        end
        @assert sizeof(addone) == 0
        block = Foundation.@objcblock(addone, Cint, (id{Object}, Cint,))

        imp = ccall(:imp_implementationWithBlock, Ptr{Cvoid}, (id{Foundation.NSBlock},), block)
        @assert ccall(:class_addMethod, Bool,
                    (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cchar}),
                    wrapper_class, sel"invoke_simple:", imp, typestr)

        # create a wrapper instance and call our block
        ret = @objc [ptr::id{Object} invoke_simple:41::Cint]::Cint
        @test ret == 42
    end

    @testset "closure" begin
        val = Cint(2)
        function addbox(self, x::T) where T
            return x + val
        end
        @assert sizeof(addbox) != 0
        block = @objcblock(addbox, Cint, (id{Object}, Cint,))

        imp = ccall(:imp_implementationWithBlock, Ptr{Cvoid}, (id{Foundation.NSBlock},), block)
        @assert ccall(:class_addMethod, Bool,
                        (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cchar}),
                        wrapper_class, sel"invoke_closure:", imp, typestr)

        ret = @objc [ptr::id{Object} invoke_closure:40::Cint]::Cint
        @test ret == 42
    end

    @testset "async" begin
        val = Ref(0)
        cond = Base.AsyncCondition() do async_cond
            val[] += 1
            close(async_cond)
        end
        block = @objcasyncblock(cond)

        types = (Nothing, Selector)
        typestr = ObjectiveC.encodetype(types...)

        imp = ccall(:imp_implementationWithBlock, Ptr{Cvoid}, (id{Foundation.NSBlock},), block)
        @assert ccall(:class_addMethod, Bool,
                      (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cchar}),
                       wrapper_class, sel"invoke_async_condition", imp, typestr)

        ret = @objc [ptr::id{Object} invoke_async_condition]::Nothing
        retry(; delays=[0, 0.1, 1]) do
            # XXX: is there another wait? `wait(cond)` doesn't seem to work on 1.6
            val[] == 1 || error("val[] = $(val[])")
        end()
    end

    @testset "dispose on foreign threads" begin
        noop() = nothing
        before = length(ObjectiveC.julia_block_roots)

        # the last reference to each block is dropped on a libdispatch worker, so its dispose
        # helper runs there, while this task keeps creating and disposing blocks of its own
        queue = ccall(:dispatch_get_global_queue, Ptr{Cvoid}, (Clong, Culong), 0, 0)
        objc_release = cglobal(:objc_release)
        for _ in 1:100
            group = ccall(:dispatch_group_create, Ptr{Cvoid}, ())
            for _ in 1:2000
                block = @objcblock(noop, Nothing, ())
                ccall(:dispatch_group_async_f, Cvoid,
                      (Ptr{Cvoid}, Ptr{Cvoid}, id{Foundation.NSBlock}, Ptr{Cvoid}),
                      group, queue, block, objc_release)
            end
            # poll rather than block, so that this task stays at a GC safepoint
            while ccall(:dispatch_group_wait, Clong, (Ptr{Cvoid}, UInt64), group, 0) != 0
                Foundation.release(@objcblock(noop, Nothing, ()))
                yield()
            end
            ccall(:dispatch_release, Cvoid, (Ptr{Cvoid},), group)
        end
        @test length(ObjectiveC.julia_block_roots) == before
    end
end

# Polymorphic methods declared at top level: they should dispatch on
# subclasses declared later, even from outside the current testset.
open_len_kind(s::TestNSStringLike)::Int =
    Int(@objc [s::id{TestNSString} length]::Culong)
open_pair(a::TestNSStringLike, b::TestNSOperationQueueLike) =
    (typeof(a), typeof(b))
# Subclass declared *after* the methods above — Kind-lattice dispatch
# means it just works, with no warning, no registry, and no Union to
# refreeze.
@objcwrapper TestLateSub <: TestNSString

@testset "inheritance / Like aliases" begin
    # The existing @objcproperties fixture gives us a two-level hierarchy:
    #   TestNSMutableString <: TestNSString <: Object
    # plus a sibling TestNSOperationQueue <: Object.

    # Native subtyping on `Object{K}` mirrors the ObjC parent chain — there's
    # no bespoke `inherits_from` anymore, just `<:`.
    @test TestNSMutableString <: TestNSStringLike
    @test TestNSMutableString <: Object{<:ObjectiveC.classkind(Object)}
    @test !(TestNSString <: Object{<:ObjectiveC.classkind(TestNSMutableString)})
    @test !(TestNSOperationQueue <: TestNSStringLike)

    # The same relation viewed at the Kind level.
    @test ObjectiveC.classkind(TestNSMutableString) <: ObjectiveC.classkind(TestNSString)
    @test ObjectiveC.classkind(TestNSString) <: ObjectiveC.classkind(Object)
    @test !(ObjectiveC.classkind(TestNSOperationQueue) <: ObjectiveC.classkind(TestNSString))

    # id{Sub} ↔ id{Parent} conversion follows the Kind lattice
    raw = @objc [NSMutableString stringWithUTF8String:"abcd"::Ptr{UInt8}]::id{TestNSMutableString}
    @test raw isa id{TestNSMutableString}
    @test convert(id{TestNSString}, raw) isa id{TestNSString}
    @test convert(id{Object}, raw) isa id{Object}
    @test_throws ArgumentError convert(id{TestNSOperationQueue}, raw)
    # downcast is allowed through reinterpret only
    parent_ptr = convert(id{TestNSString}, raw)
    @test_throws ArgumentError convert(id{TestNSMutableString}, parent_ptr)
    @test reinterpret(id{TestNSMutableString}, parent_ptr) isa id{TestNSMutableString}

    mut = TestNSMutableString(raw)
    str = TestNSString(@objc [NSString stringWithUTF8String:"xyz"::Ptr{UInt8}]::id{TestNSString})
    queue = TestNSOperationQueue(@objc [NSOperationQueue new]::id{TestNSOperationQueue})

    # A method typed on `TestNSStringLike` dispatches across the Kind
    # lattice — parent and every subclass route to the same body.
    @test open_len_kind(mut) == 4    # subclass
    @test open_len_kind(str) == 3    # exact type
    # …including subclasses declared *after* the method site.
    late = TestLateSub(@objc [NSString stringWithUTF8String:"xyz"::Ptr{UInt8}]::id{TestLateSub})
    @test open_len_kind(late) == 3

    # non-conforming class → clean MethodError.
    @test_throws MethodError open_len_kind(queue)

    # the body sees the concrete subclass.
    concretetype(s::TestNSStringLike) = typeof(s)
    @test concretetype(mut) === TestNSMutableString
    @test concretetype(str) === TestNSString

    # property access works natively — no wrapper involved
    @test mut.length == 4
    @test unsafe_string(mut.UTF8String) == "abcd"

    # multiple `Like` slots: dispatch picks each concrete type
    # independently.
    pair_same(a::TestNSStringLike, b::TestNSStringLike) =
        (typeof(a), typeof(b))
    @test pair_same(mut, str) === (TestNSMutableString, TestNSString)
    @test pair_same(str, mut) === (TestNSString, TestNSMutableString)

    # different parents in a single signature — also covers the
    # cross-hierarchy method created at top level above (open_pair).
    @test open_pair(mut, queue) === (TestNSMutableString, TestNSOperationQueue)
    @test_throws MethodError open_pair(queue, queue)
    @test_throws MethodError open_pair(mut, mut)

    # other positional args may be anonymous-typed (`::SomeType`).
    with_anon(s::TestNSStringLike, ::Type{T}) where {T<:Integer} =
        (typeof(s), T)
    @test with_anon(mut, Int32) === (TestNSMutableString, Int32)

    # `Object{<:ObjectKind}` matches any wrapper, and a subclass declared
    # afterwards also routes through it.
    anyobj(x::Object{<:ObjectiveC.ObjectKind}) = typeof(x)
    @test anyobj(mut) === TestNSMutableString
    @test anyobj(queue) === TestNSOperationQueue
    @test_nowarn @eval @objcwrapper TestNSAnyObjSub <: Object

    # Constructor overloads via Like aliases compose normally: each is just
    # a plain Julia method, no entry/body forwarder to dedup.
    @eval @objcwrapper TestCtorTarget <: Object
    @eval TestCtorTarget(x::TestNSStringLike) =
        TestCtorTarget(reinterpret($id{TestCtorTarget}, $pointer(x)))
    @test_nowarn @eval TestCtorTarget(x::TestNSOperationQueueLike) =
        TestCtorTarget(reinterpret($id{TestCtorTarget}, $pointer(x)))
end

using .Foundation

@objcwrapper TestManagedNSObject <: NSObject
@objcwrapper managed = false TestUnmanagedNSObject <: NSObject
@objcwrapper TestUnsafeReleaseNSObject <: NSObject

@objcproperties TestManagedNSObject begin
    @autoproperty selfObject::id{TestManagedNSObject} getter = self
    @autoproperty copied::id{TestManagedNSObject} getter = mutableCopy
end

@objcproperties TestUnmanagedNSObject begin
    @autoproperty selfObject::id{TestUnmanagedNSObject} getter = self
end

function owned_object_ptr()
    @objc [NSObject new]::id{TestManagedNSObject}
end

function borrowed_object_ptr()
    ptr = owned_object_ptr()
    @objc [ptr::id{TestManagedNSObject} autorelease]::id{TestManagedNSObject}
end

const unsafe_release_calls = Ref(0)

function Foundation.unsafe_release(obj::TestUnsafeReleaseNSObject)
    unsafe_release_calls[] += 1
    @objc [obj::id{Object} release]::Cvoid
end

function release_stress(n)
    Base.Threads.@threads for _ in 1:n
        obj = @objc [NSObject new]::TestManagedNSObject
        release(obj)
        release(obj)
        finalize(obj)
    end
    return nothing
end

# properties of every kind of result and argument that instance sends support
@objcwrapper TestNSNumber <: NSObject
@objcproperties TestNSNumber begin
    @autoproperty boolValue::Bool
    @autoproperty charValue::Cchar
    @autoproperty intValue::Cint
    @autoproperty unsignedLongLongValue::Culonglong
    @autoproperty floatValue::Cfloat
    @autoproperty doubleValue::Cdouble
    @autoproperty stringValue::id{NSString}
    @autoproperty integerValue::NSInteger type = Int8
end
@objcwrapper TestNSValue <: NSObject
@objcproperties TestNSValue begin
    @autoproperty rangeValue::NSRange
    @autoproperty pointerValue::Ptr{Cvoid}
end
@objcwrapper TestNSQueue <: NSObject
@objcproperties TestNSQueue begin
    @autoproperty name::id{NSString} setter = setName
    @autoproperty maxConcurrentOperationCount::NSInteger setter = setMaxConcurrentOperationCount
    @autoproperty suspended::Bool getter = isSuspended setter = setSuspended
end

pool_token() = (pool = ccall(:objc_autoreleasePoolPush, Ptr{Cvoid}, ());
                ccall(:objc_autoreleasePoolPop, Cvoid, (Ptr{Cvoid},), pool);
                pool)

@testset "managed wrappers" begin
    @test_throws "unrecognized keyword argument: immutable" macroexpand(
        @__MODULE__, :(@objcwrapper immutable = false TestOldKeyword <: NSObject))
    @test Base.ismutabletype(TestManagedNSObject)
    @test fieldnames(TestManagedNSObject) == (:ptr, :owned)
    @test ObjectiveC.is_managed_wrapper(TestManagedNSObject)
    @test !Base.ismutabletype(TestUnmanagedNSObject)
    @test fieldnames(TestUnmanagedNSObject) == (:ptr,)
    @test isbitstype(TestUnmanagedNSObject)
    @test !ObjectiveC.is_managed_wrapper(TestUnmanagedNSObject)

    @test ObjectiveC.method_family("newSynchronizedEvent") === :new
    @test ObjectiveC.method_family("newsletter") === nothing
    @test ObjectiveC.method_family("initWithString:") === :init
    @test ObjectiveC.method_family("_initWithString:") === :init
    @test ObjectiveC.method_family("copyItemAtURL:toURL:error:") === :copy
    @test ObjectiveC.method_family("__copy") === :copy
    @test ObjectiveC.method_family("mutableCopyWithZone:") === :mutableCopy

    @test_throws "owned-family selector `new` cannot return unmanaged wrapper" macroexpand(
        @__MODULE__, :(@objc [NSObject new]::TestUnmanagedNSObject))
    @test_throws "owned-family selector `new` cannot return unmanaged wrapper" macroexpand(
        @__MODULE__, :(@objc [NSObject new]::Union{Nothing,TestUnmanagedNSObject}))

    obj = @objc [NSObject new]::TestManagedNSObject
    @test obj isa TestManagedNSObject
    @test obj.retainCount == 1
    finalize(obj)

    obj = @objc [NSObject new]::Union{Nothing,TestManagedNSObject}
    @test obj isa TestManagedNSObject
    @test obj.retainCount == 1
    finalize(obj)

    obj = @objc [[NSObject alloc]::id{TestManagedNSObject} init]::TestManagedNSObject
    @test obj isa TestManagedNSObject
    @test obj.retainCount == 1
    finalize(obj)

    ptr = owned_object_ptr()
    @test (@objc [ptr::id{TestManagedNSObject} self]::id{TestManagedNSObject}) isa id{TestManagedNSObject}
    raw = TestManagedNSObject(ptr)
    count = raw.retainCount
    obj = @objc [ptr::id{TestManagedNSObject} self]::TestManagedNSObject
    @test obj isa TestManagedNSObject
    @test obj.retainCount == count + 1
    finalize(obj)
    @test raw.retainCount == count

    obj = @objc [ptr::id{TestManagedNSObject} self]::Union{Nothing,TestManagedNSObject}
    @test obj isa TestManagedNSObject
    @test obj.retainCount == count + 1
    finalize(obj)
    @test raw.retainCount == count

    obj = raw.selfObject
    @test obj isa TestManagedNSObject
    @test pointer(obj) == pointer(raw)
    @test obj.retainCount == count + 1
    finalize(obj)
    @test raw.retainCount == count
    Foundation.unsafe_release(raw)

    ptr = owned_object_ptr()
    raw = TestManagedNSObject(ptr)
    unowned = TestUnmanagedNSObject(reinterpret(id{TestUnmanagedNSObject}, ptr))
    count = raw.retainCount
    obj = unowned.selfObject
    @test obj isa TestUnmanagedNSObject
    @test pointer(obj) == pointer(unowned)
    @test raw.retainCount == count
    obj = @objc [unowned::id{TestUnmanagedNSObject} self]::Union{Nothing,TestUnmanagedNSObject}
    @test obj isa TestUnmanagedNSObject
    @test pointer(obj) == pointer(unowned)
    @test raw.retainCount == count
    Foundation.unsafe_release(raw)

    str = @objc [NSString stringWithUTF8String:"managed"::Ptr{UInt8}]::TestNSString
    @test str isa TestNSString
    @test str.length == length("managed")
    str = @objc [NSString stringWithUTF8String:"nullable"::Ptr{UInt8}]::Union{Nothing,NSString}
    @test str isa NSString
    @test String(str) == "nullable"

    dict = NSDictionary()
    key = NSString("missing")
    @test (@objc [dict::id{NSDictionary} objectForKey:key::id{NSObject}]::Union{Nothing,TestManagedNSObject}) === nothing
    @test (@objc [dict::id{NSDictionary} objectForKey:key::id{NSObject}]::Union{Nothing,TestUnmanagedNSObject}) === nothing

    ptr = owned_object_ptr()
    raw = TestManagedNSObject(ptr)
    count = raw.retainCount
    obj = Foundation.adopt(TestManagedNSObject, ptr)
    @test obj.retainCount == count
    finalize(obj)

    ptr = owned_object_ptr()
    raw = TestManagedNSObject(ptr)
    try
        @test_throws ArgumentError Foundation.adopt(TestUnmanagedNSObject, ptr)
        @test_throws ArgumentError retain(TestUnmanagedNSObject, ptr)
    finally
        Foundation.unsafe_release(raw)
    end

    ptr = borrowed_object_ptr()
    raw = TestManagedNSObject(ptr)
    count = raw.retainCount
    obj = retain(TestManagedNSObject, ptr)
    @test obj.retainCount == count + 1
    @test obj == raw
    @test hash(obj) == hash(raw)
    finalize(obj)
    @test raw.retainCount == count

    ptr = owned_object_ptr()
    raw = TestManagedNSObject(ptr)
    retain(raw)
    count = raw.retainCount
    obj = Foundation.adopt(TestManagedNSObject, ptr)
    @test obj.retainCount == count
    release(obj)
    @test raw.retainCount == count - 1
    release(obj)
    @test raw.retainCount == count - 1
    finalize(obj)
    @test raw.retainCount == count - 1
    Foundation.unsafe_release(raw)

    ptr = owned_object_ptr()
    raw = TestManagedNSObject(ptr)
    count = raw.retainCount
    release(raw)
    @test raw.retainCount == count
    Foundation.unsafe_release(raw)

    unsafe_release_calls[] = 0
    obj = @objc [NSObject new]::TestUnsafeReleaseNSObject
    release(obj)
    @test unsafe_release_calls[] == 1
    release(obj)
    finalize(obj)
    @test unsafe_release_calls[] == 1

    @test_nowarn release_stress(32 * max(1, Base.Threads.nthreads()))
end

@testset "foundation" begin

# weak references let us observe deallocation without keeping objects alive
function weak_ref(obj)
    slot = Ptr{id{Object}}(Libc.malloc(sizeof(Ptr{Cvoid})))
    ccall(:objc_initWeak, id{Object}, (Ptr{id{Object}}, id{Object}), slot, obj)
    return slot
end
function is_deallocated(slot)
    obj = ccall(:objc_loadWeakRetained, id{Object}, (Ptr{id{Object}},), slot)
    obj == nil && return true
    ccall(:objc_release, Cvoid, (id{Object},), obj)
    return false
end
function free_weak_ref(slot)
    ccall(:objc_destroyWeak, Cvoid, (Ptr{id{Object}},), slot)
    Libc.free(slot)
end

@testset "autorelease pools" begin
    # calls drain their own pool, so autoreleased results are only kept alive by Julia
    arr = NSArray([NSString("Hello"), NSString("World")])
    slot = weak_ref(arr)
    release(arr)
    @test is_deallocated(slot)
    free_weak_ref(slot)

    # raw +0 results are left to the enclosing pool
    str = "a string that is too long for a tagged pointer"
    slot = @unsafe_autoreleasepool begin
        ptr = @objc [NSString stringWithUTF8String:str::Ptr{UInt8}]::id{NSString}
        slot = weak_ref(ptr)
        @test !is_deallocated(slot)
        slot
    end
    @test is_deallocated(slot)
    free_weak_ref(slot)

    obj = @objc [NSObject new]::TestManagedNSObject
    slot = weak_ref(obj)
    @unsafe_autoreleasepool begin
        retain(obj)
        autorelease(obj)
        release(obj)
        @test !is_deallocated(slot)
    end
    @test is_deallocated(slot)
    free_weak_ref(slot)
end

@testset "Out" begin
    err = Out{NSError}()
    @test err[] === nothing
    str = @objc [NSString stringWithContentsOfFile:"/nonexistent"::id{NSString}
                                          encoding:4::NSUInteger
                                             error:err::Out{NSError}]::Union{Nothing,NSString}
    @test str === nothing
    @test err[] isa NSError
    @test err[].code == 260 # NSFileReadNoSuchFileError
    @test contains(String(err[].domain), "Cocoa")

    @test_throws ArgumentError Out{TestUnmanagedNSObject}()
end

@testset "instance sends" begin
    # sends with up to one argument use shared helpers instead of being expanded
    @static if VERSION >= v"1.12" && !ObjectiveC.tracing
        expanded(ex) = string(macroexpand(@__MODULE__, ex))
        @test contains(expanded(:(@objc [obj::id{NSObject} hash]::NSUInteger)), "objc_send")
        @test contains(expanded(:(@objc [obj::id{NSObject} isEqual:x::id{NSObject}]::Bool)),
                       "objc_send")
        @test !contains(expanded(:(@objc [obj::id{NSObject} performSelector:x::Ptr{Cvoid}
                                                  withObject:y::id{NSObject}]::id{NSObject})),
                        "objc_send")
    end

    rewrap(T, obj) = retain(T, reinterpret(id{T}, pointer(obj)))
    num = rewrap(TestNSNumber, NSNumber(42))
    @test num.boolValue === true
    @test num.charValue === Cchar(42)
    @test num.intValue === Cint(42)
    @test num.unsignedLongLongValue === Culonglong(42)
    @test num.floatValue === Cfloat(42)
    @test num.doubleValue === Cdouble(42)
    @test num.stringValue isa NSString
    @test String(num.stringValue) == "42"
    @test num.integerValue === Int8(42)
    @unsafe_autoreleasepool begin
        @test (@objc [num::id{NSNumber} stringValue]::id{NSString}) isa id{NSString}
    end

    range = NSRange(3, 4)
    val = rewrap(TestNSValue, NSValue(range))
    @test val.rangeValue === range
    val = rewrap(TestNSValue, NSValue(Ptr{Cvoid}(42)))
    @test val.pointerValue === Ptr{Cvoid}(42)

    queue = @objc [NSOperationQueue new]::TestNSQueue
    @test queue.retainCount == 1
    queue.name = NSString("queue")
    @test String(queue.name) == "queue"
    queue.maxConcurrentOperationCount = 3
    @test queue.maxConcurrentOperationCount == 3
    @test !queue.suspended
    queue.suspended = true
    @test queue.suspended

    # owned results are adopted, borrowed ones retained
    str = @objc [[NSString alloc]::id{NSString} initWithUTF8String:("x"^40)::Ptr{UInt8}]::NSString
    @test String(str) == "x"^40
    obj = @objc [NSObject new]::TestManagedNSObject
    copied = @objc [str::id{NSString} mutableCopy]::TestManagedNSObject
    @test copied.retainCount == 1
    copied = rewrap(TestManagedNSObject, str).copied
    @test copied.retainCount == 1
    slot = weak_ref(copied)
    finalize(copied)
    @test is_deallocated(slot)
    free_weak_ref(slot)
    count = obj.retainCount
    same = obj.selfObject
    @test same.retainCount == count + 1
    finalize(same)
    @test obj.retainCount == count

    # the autorelease pool is balanced when a send throws
    token = pool_token()
    dict = NSDictionary()
    key = NSString("missing")
    @test (@objc [dict::id{NSDictionary} objectForKey:key::id{NSObject}]::Union{Nothing,NSObject}) === nothing
    @test_throws UndefRefError @objc [dict::id{NSDictionary} objectForKey:key::id{NSObject}]::NSObject
    @test pool_token() == token
    @test_throws MethodError @objc [dict::id{NSDictionary} objectForKey:"key"::id{NSObject}]::Union{Nothing,NSObject}
    @test pool_token() == token
end

@testset "unavailable return types" begin
    @test_throws UnavailableError @objc [NSObject new]::TestWrapperNoIntro1
    # availability is checked before evaluating arguments
    evaluated = Ref(false)
    obj = @objc [NSObject new]::TestManagedNSObject
    @test_throws UnavailableError @objc [obj::id{NSObject} isEqual:(evaluated[] = true; obj)::id{NSObject}]::TestWrapperNoIntro1
    @test !evaluated[]
    @test_throws UnavailableError Out{TestWrapperNoIntro1}()
end


@testset "NSString" begin
    str = NSString()
    @test is_kind_of(str, Class("NSString"))
    @test class(str) isa Class
    @test length(str) == 0
    @test String(str) == ""

    str = NSString("test")
    @test length(str) == 4
    @test String(str) == "test"

    @test NSString() == NSString()
    @test "" == NSString()
    @test NSString() == ""

    @test NSString("foo") != NSString("bar")
    @test "foo" != NSString("bar")
    @test NSString("foo") != "bar"
end

@testset "NSHost" begin
    @test hostname() == readchomp(`scutil --get ComputerName`)
end

@testset "NSBundle" begin
    load_framework("IOKit")
    @test_throws ErrorException load_framework("NonExistingFramework")
end

@testset "NSArray" begin
    str1 = NSString("Hello")
    str2 = NSString("World")
    arr1 = [str1, str2]
    arr2 = NSArray([str1, str2])
    @test length(arr2) == 2
    @test reinterpret(NSString, arr2[1]) == "Hello"
    @test reinterpret(NSString, arr2[2]) == "World"
    @test Vector{NSString}(arr2) == arr1
    @test convert(Vector{NSString}, arr2) == arr1
    @test_throws MethodError convert(Vector{UInt}, arr2)

    # converted elements are owned, so they outlive the array
    obj = @objc [NSObject new]::TestManagedNSObject
    arr3 = NSArray([obj])
    count = obj.retainCount
    elems = Vector{TestManagedNSObject}(arr3)
    @test elems[1].retainCount == count + 1
    release(elems[1])
    @test obj.retainCount == count

    @test_throws MethodError NSArray([NSUInteger(42)])
end

@testset "NSDictionary" begin
    str1 = NSString("Hello")
    str2 = NSString("World")
    dict1 = Dict(str1 => str2)
    dict2 = NSDictionary(dict1)
    @test length(dict2) == 1
    @test keys(dict2) == NSArray([str1])
    @test values(dict2) == NSArray([str2])
    @test reinterpret(NSString, dict2[str1]) == "World"
    @test_throws KeyError dict2[str2]
    @test Dict{NSString,NSString}(dict2) == dict1
    @test convert(Dict{NSString,NSString}, dict2) == dict1
    @test_throws MethodError convert(Dict{UInt,UInt}, dict2)
end

@testset "NSError" begin
    err = NSError("NSPOSIXErrorDomain", 1)
    @test isempty(err.userInfo)
    @test contains(err.localizedFailureReason, "Operation not permitted")

    info = NSDictionary(Dict{NSString,Object}(NSString("NSLocalizedDescription") => NSString("boom")))
    err = NSError("NSPOSIXErrorDomain", 1, info)
    @test err.localizedDescription == "boom"
    userInfo = err.userInfo
    @test userInfo isa Dict{NSString,NSObject}
    @test String(userInfo[NSString("NSLocalizedDescription")].description) == "boom"
    @test err.localizedRecoveryOptions === nothing

    options = NSArray([NSString("Retry"), NSString("Cancel")])
    info = NSDictionary(Dict{NSString,Object}(NSString("NSLocalizedRecoveryOptions") => options))
    err = NSError("NSPOSIXErrorDomain", 1, info)
    @test err.localizedRecoveryOptions == ["Retry", "Cancel"]
    @test contains(sprint(showerror, err), "Recovery Options:\n - Retry\n - Cancel")
end

@testset "NSValue" begin
    val1 = Ptr{Cvoid}(12345)
    val2 = NSValue(val1)
    @test val2.pointerValue == val1
    @test val2 == NSValue(val1)

    val3 = NSRange(1,2)
    val4 = NSValue(val3)
    @test val4.rangeValue == val3
    @test val4 != val2
end

@testset "NSRange" begin
    # test conversion from UnitRange
    val1 = UnitRange(2:20)
    val2 = NSValue(val1)
    @test first(val1) == first(val2.rangeValue)
    @test last(val1) == last(val2.rangeValue)
    @test length(val1) == length(val2.rangeValue)
end

@testset "NSNumber" begin
    @testset "bool" begin
        t = NSNumber(true)
        f = NSNumber(false)
        @test t == t
        @test t != f
        @test t.boolValue == true
        @test f.boolValue == false
        @test convert(NSNumber, true) == t
        @test convert(NSNumber, false) == f
    end

    @testset "int" begin
        i = NSNumber(123)
        j = NSNumber(456)
        @test i == i
        @test i != j
        @test i.intValue == 123
        @test j.intValue == 456
        @test convert(NSNumber, 123) == i
        @test convert(NSNumber, 456) == j
    end

    @testset "decimal" begin
        i = NSNumber(3.14)
        @test i.decimalValue == NSDecimal(NSDecimalNumber("3.14"))
    end
end

@testset "NSDecimal" begin
    @test zero(NSDecimalNumber) == zero(NSDecimalNumber)
    @test zero(NSDecimalNumber) != one(NSDecimalNumber)
    @test zero(NSDecimalNumber) < one(NSDecimalNumber)
    @test one(NSDecimalNumber) > zero(NSDecimalNumber)
    @test one(NSDecimalNumber) != NaNDecimalNumber()
    @test one(NSDecimalNumber) > typemin(NSDecimalNumber)
    @test one(NSDecimalNumber) < typemax(NSDecimalNumber)

    # –12.345, expressed as 12345x10^–3: mantissa 12345; exponent –3; isNegative YES
    num = NSDecimalNumber(mantissa=12345, exponent=-3, negative=true)
    @test num == NSDecimalNumber("-12.345")

    # conversion to raw NSDecimal
    dec = NSDecimal(num)
    @test dec.mantissa == 12345
    @test dec.exponent == -3
    @test dec.isNegative

    # conversion back to NSDecimalNumber
    @test NSDecimalNumber(dec) == num
end

@testset "NSURL" begin
    url = NSURL("https://julialang.org/downloads/")
    @test !url.isFileURL
    @test url.scheme == "https"
    @test url.host == "julialang.org"
    @test url.path == "/downloads"
    @test url == NSURL("https://julialang.org/downloads/")

    file = NSFileURL("/foo/bar/baz.qux")
    @test file.isFileURL
    @test file.path == "/foo/bar/baz.qux"
    @test file.lastPathComponent == "baz.qux"
    @test file.pathComponents == NSString["/", "foo", "bar", "baz.qux"]
    @test file != url
end

@testset "NSProcessInfo" begin
    info = NSProcessInfo()

    @test info.processIdentifier == ccall("getpid", Cint, ())

    @test info.operatingSystemVersion isa NSOperatingSystemVersion
end


end

@testset "dispatch" begin

using .Dispatch

@testset "dispatch_data" begin
    arr = [1]
    GC.@preserve arr begin
        data = dispatch_data(pointer(arr), sizeof(arr))

        retain(data)
        release(data)

        @test sizeof(data) == sizeof(arr)

        release(data)
    end
end

end

@testset "core foundation" begin

using .CoreFoundation

@testset "allocator" begin
    allocator = default_allocator()

    size = 100
    @test preferred_size(allocator, size) >= size
    mem = allocate!(allocator, size)
    mem = reallocate!(allocator, mem, size*2)
    deallocate!(allocator, mem)

    # other allocators aren't directly usable, but do test their constructors
    @test system_default_allocator() !== nothing
    @test malloc_allocator() !== nothing
    @test malloc_zone_allocator() !== nothing
    @test null_allocator() !== nothing
end

@testset "strings" begin
    str = CFString("foobar")
    @test str[1] == 'f'
    @test_throws BoundsError str[0]
    @test_throws BoundsError str[7]
    @test length(str) == 6
    @test String(str) == "foobar"
    @test string(str) == "foobar"
    @test sprint(show, str) == "CFString(\"foobar\")"
end

@testset "run loop" begin
    loop = current_loop()
    @test loop == main_loop()
    wake_loop(loop)
    stop_loop(loop)
    @test loop_waiting(loop) == false

    @test run_loop(0.1) == CoreFoundation.RunLoopRunTimedOut
end

@testset "notifications" begin
    # Drain pending sources after an async post. `run_loop(t;
    # return_after_source_handled=true)` returns after handling *one* source,
    # but each observer fire is its own source, so a single spin can leave
    # additional observers queued.
    drain() = while run_loop(0.1; return_after_source_handled=true) ==
                    CoreFoundation.RunLoopRunHandledSource
              end

    for (center, synchronous) in [(local_notify_center(), true),
                                  (darwin_notify_center(), false)]
        foo_calls = 0
        bar_calls = 0
        foobar_calls = 0
        foo_observer = CFNotificationObserver() do center, name, object, info
            foo_calls += 1
        end
        bar_observer = CFNotificationObserver() do center, name, object, info
            bar_calls += 1
        end
        foobar_observer = CFNotificationObserver() do center, name, object, info
            foobar_calls += 1
        end

        try
            add_observer!(center, foo_observer; name="foo")
            add_observer!(center, foobar_observer; name="foo")
            add_observer!(center, bar_observer; name="bar")
            add_observer!(center, foobar_observer; name="bar")

            post_notification!(center, "foo")
            synchronous || drain()
            @test foo_calls == 1
            @test foobar_calls == 1

            post_notification!(center, "bar")
            synchronous || drain()
            @test bar_calls == 1
            @test foobar_calls == 2

            # test unsubscribing from a specific notification
            remove_observer!(center, foobar_observer; name="foo")

            post_notification!(center, "foo")
            synchronous || drain()
            @test foo_calls == 2
            @test foobar_calls == 2

            post_notification!(center, "bar")
            synchronous || drain()
            @test bar_calls == 2
            @test foobar_calls == 3

            # test unsubscribing from all notifications
            remove_observer!(center, foobar_observer)

            post_notification!(center, "bar")
            synchronous || drain()
            @test bar_calls == 3
            @test foobar_calls == 3
        finally
            remove_observer!(center, foo_observer)
            remove_observer!(center, bar_observer)
            remove_observer!(center, foobar_observer)
        end
    end
end

end

using .OS
@testset "os" begin

@testset "log" begin

let logger = OSLog()
    logger("test")
    logger("test", type=OS.LOG_TYPE_INFO)
end

let logger = OSLog(enabled=false)
    logger("test")
    logger("test", type=OS.LOG_TYPE_INFO)
end

let logger = OSLog("org.juliainterop.objectivec", "test suite")
    logger("test")
    logger("test", type=OS.LOG_TYPE_INFO)

    log_message(logger) = logger("test")
    log_message(logger)
    @test @allocated(log_message(logger)) == 0
end

end

@testset "static strings" begin
    # strings of JIT-compiled code are not part of an image
    strings = OS.static_strings(Val(:test), OS.PUBLIC_STRING)
    @test strings.dso == C_NULL
    @test unsafe_string(strings.name) == "test"
    @test unsafe_string(strings.format) == "%{public}s"

    fallback = OS.fallback_strings()
    @test fallback.dso != C_NULL
    @test OS.shared_cache_strings().dso != C_NULL

    # code coverage (before Julia 1.14) and --pkgimages=no keep the native code of package
    # images from being used, so check the strings of precompiled code in a fresh process
    mktempdir() do dir
        pkg = joinpath(dir, "SignpostImageTest")
        mkpath(joinpath(pkg, "src"))
        write(joinpath(pkg, "Project.toml"), """
            name = "SignpostImageTest"
            uuid = "5f6ab2d4-42a3-4c8e-9a0b-0b8f3a6c7e21"

            [deps]
            ObjectiveC = "e86c9b32-1129-44ac-8ea0-90d5bb39ded9"
            """)
        write(joinpath(pkg, "src", "SignpostImageTest.jl"), """
            module SignpostImageTest
            using ObjectiveC.OS
            # never called during precompilation
            launch(log) = @signpost_event log=log "Launch" "message"
            # JIT-compiled and executed while generating the image
            @assert OS.static_strings(Val(:Precompile), OS.PUBLIC_STRING).dso == C_NULL
            end
            """)
        script = """
            using ObjectiveC, ObjectiveC.OS, SignpostImageTest, Test

            function in_cstrings(strings)
                size = Ref{Culong}(0)
                data = @ccall getsectiondata(strings.dso::Ptr{Cvoid}, "__TEXT"::Cstring,
                                             "__cstring"::Cstring,
                                             size::Ptr{Culong})::Ptr{UInt8}
                data != C_NULL && data <= strings.name < data + size[] &&
                                  data <= strings.format < data + size[]
            end

            # ObjectiveC.jl's own strings live in its image
            fallback = OS.fallback_strings()
            @test unsafe_string(fallback.name) == "Julia"
            @test in_cstrings(fallback)

            # strings of a call site in another package live in that package's image
            strings = OS.static_strings(Val(:Launch), OS.PUBLIC_STRING)
            @test strings.dso != C_NULL && strings.dso != fallback.dso
            @test unsafe_string(strings.name) == "Launch"
            @test in_cstrings(strings)
            """
        cmd = `$(Base.julia_cmd()) --code-coverage=none --pkgimages=yes
               --project=$(Base.active_project()) -e $script`
        cmd = addenv(cmd, "JULIA_LOAD_PATH" => join(["@", dir, "@stdlib"], ':'))
        @test success(pipeline(cmd; stdout, stderr))
    end

    # the interpreter does not support `llvmcall`, so it must not be used for these strings
    script = """
        using ObjectiveC, ObjectiveC.OS
        log = OSLog("org.juliainterop.objectivec", "test suite")
        @signpost_event log=log "Event" "message"
        """
    cmd = `$(Base.julia_cmd()) --compile=min --pkgimages=no
           --project=$(Base.active_project()) -e $script`
    @test success(pipeline(cmd; stdout, stderr))
end

@testset "instruments package" begin
    @test_throws ArgumentError OS.instruments_package(String[])
    @test_throws ArgumentError OS.instruments_package(["a\"b"])
    @test_throws ArgumentError OS.instruments_package(["a\rb"])
    if success(pipeline(`xcrun --find instrumentbuilder`; stdout=devnull, stderr=devnull))
        mktempdir() do dir
            path, instrument = OS.instruments_package(["org.juliainterop.objectivec", "a&b"]; dir)
            @test isdir(path)
            @test instrument isa String
        end
    end
end

struct UnprintableMessage end
Base.print(::IO, ::UnprintableMessage) = error("message was formatted")

@testset "signpost" begin

# signposts without a valid ID are dropped before formatting their message,
# while events get a valid ID
let log = OSLog("org.juliainterop.objectivec", "test suite")
    for signpost in (OS.OSSignpostNull(), OS.OSSignpostInvalid())
        @test OS.os_signpost_emit_with_type(log, signpost, OS.SIGNPOST_EVENT, "name",
                                            UnprintableMessage()) === nothing
    end
    @test_throws "message was formatted" @signpost_event log=log "name" UnprintableMessage()
end

# dynamic tracing categories are disabled unless Instruments asks for them
@test !OS.is_signpost_enabled(OSLog("org.juliainterop.objectivec", OS.CATEGORY_DYNAMIC_TRACING))

# names that are not literals
let name = "dynamic"
    @signpost_event log=OSLog("org.juliainterop.objectivec", "test suite") name "message"
    @signpost_interval log=OSLog("org.juliainterop.objectivec", "test suite") name begin end
end

# messages that are not strings, with and without static strings
let log = OSLog("org.juliainterop.objectivec", "test suite")
    for strings in (OS.fallback_strings(), OS.NO_STRINGS)
        OS.interval_begin(log, OSSignpost(log), strings, "name", :message)
    end
end

@testset "interval" begin
# basic usage
let
    @test @signpost_interval "test" begin
        true
    end
end

# scope handling
let
    foo = @signpost_interval "test" begin
        bar = 42
    end
    @test foo == 42
    @test bar == 42
end

# specifying a logger
let
    @signpost_interval log=OSLog() "test" begin end
end

# specifying begin and end messages
let
    foo = 41
    @signpost_interval start="begin $foo" stop="end $bar" "test" begin
        bar = 42
    end
end

# delayed evaluation of inputs
let
    @test @signpost_interval log=OSLog(enabled=false) start=error() stop=error() error() begin
        # the body should still be evaluated
        true
    end
end
end

@testset "event" begin

# basic usage
@signpost_event "test"
@signpost_event "test" "with details"

# specifying a logger
@signpost_event log=OSLog() "test" "with details"
end

# delayed evaluation
@signpost_event log=OSLog(enabled=false) error() error()

end

end

@testset "runtime tracing" begin
    ObjectiveC.tracing_unsubscribe()

    events = []
    callback = (class, selector, t0, t1) -> begin
        push!(events, (class, selector, t0, t1))
        return
    end

    @test ObjectiveC.tracing_subscribe(callback) === callback
    try
        String(NSString())
    finally
        ObjectiveC.tracing_unsubscribe()
    end

    @test any(event -> event[1] === :NSString && event[2] === :string, events)
    @test any(event -> event[2] === :UTF8String, events)
    @test all(event -> event[3] <= event[4], events)
    n_events = length(events)
    String(NSString())
    @test length(events) == n_events

    reentrant_events = []
    ObjectiveC.tracing_subscribe((class, selector, t0, t1) -> begin
        push!(reentrant_events, (class, selector))
        String(NSString())
        return
    end)
    try
        NSString()
    finally
        ObjectiveC.tracing_unsubscribe()
    end
    @test length(reentrant_events) == 1

    # a callback that throws is removed, and the error reported
    @test_logs (:error, r"tracing callback failed") match_mode=:any begin
        ObjectiveC.tracing_subscribe((class, selector, t0, t1) -> error("faulty callback"))
        String(NSString())
    end
    @test ObjectiveC.tracing_subscribe(callback) === callback
    ObjectiveC.tracing_unsubscribe()
end

@testset "tracing" begin
    ObjectiveC.enable_tracing(true)
    cmd = ```$(Base.julia_cmd()) --project=$(Base.active_project())
                                 --eval "using ObjectiveC; using .Foundation; String(NSString())"```

    out = Pipe()
    err = Pipe()
    proc = run(pipeline(cmd, stdout=out, stderr=err), wait=false)
    close(out.in)
    close(err.in)
    wait(proc)
    out = read(out, String)
    err = read(err, String)

    @test success(proc)
    @test isempty(out)
    @test contains(err, "+ [NSString string]")
    @test contains(err, r"- \[.+ UTF8String\]")
end

# captured variables that get boxed (`Core.Box`) lose their type
if isdefined(Test, :detect_closure_boxes)
    @testset "closure boxes" begin
        @test Test.detect_closure_boxes(ObjectiveC) == []
    end
end
