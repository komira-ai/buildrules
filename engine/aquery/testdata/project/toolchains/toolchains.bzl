# The fake tools of the toolchains cell: a tool is the command line of the word that names it and the arguments it is given, a program no
# fixture action runs.
load("@prelude//csharp:toolchain.bzl", "CSharpToolchainInfo")
load("@prelude//haskell:toolchain.bzl", "HaskellPlatformInfo", "HaskellToolchainInfo")
load("@prelude//java:java_toolchain.bzl", "AbiGenerationMode", "DepFiles", "JavaPlatformInfo", "JavaTestToolchainInfo", "JavaToolchainInfo")
load("@prelude//julia:julia_info.bzl", "JuliaToolchainInfo")
load("@prelude//kotlin:kotlin_toolchain.bzl", "KotlinToolchainInfo")
load("@prelude//matlab:matlab_info.bzl", "MatlabToolchainInfo")
load("@prelude//tests:test_listing.bzl", "TestListingInfo")
load("@prelude//toolchains/conan:defs.bzl", "ConanToolchainInfo")
load("@prelude//zip_file:zip_file_toolchain.bzl", "ZipFileToolchainInfo")

def _fake_tool_impl(ctx):
    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.attrs.tool, ctx.attrs.args))]

fake_tool = rule(
    impl = _fake_tool_impl,
    attrs = {
        # Arguments the tool's command line holds after its name.
        "args": attrs.list(attrs.string(), default = []),
        "tool": attrs.string(),
    },
)

def _fake_zip_file_toolchain_impl(ctx):
    return [DefaultInfo(), ZipFileToolchainInfo(create_zip = ctx.attrs.create_zip[RunInfo])]

fake_zip_file_toolchain = rule(
    impl = _fake_zip_file_toolchain_impl,
    attrs = {
        "create_zip": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The Conan toolchain of the prelude's Conan rules: the prelude's own system_conan_toolchain names its tool by one path string, so this
# rule gives the same provider over a fake tool (whose arguments the Conan actions hold). The tool is a `dep`, so the target platform
# selects its arguments.
def _fake_conan_toolchain_impl(ctx):
    return [DefaultInfo(), ConanToolchainInfo(conan = ctx.attrs.conan[RunInfo])]

fake_conan_toolchain = rule(
    impl = _fake_conan_toolchain_impl,
    attrs = {
        "conan": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The C# toolchain of the prelude's C# rules: the prelude's own system_csharp_toolchain fails unless the host is Windows, so this rule gives
# the same provider over a fake compiler, with the framework directories as words.
def _fake_csharp_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        CSharpToolchainInfo(
            csc = ctx.attrs.csc[RunInfo],
            framework_dirs = {
                "net35": "fake-net35",
                "net40": "fake-net40",
                "net45": "fake-net45",
                "net46": "fake-net46",
            },
        ),
    ]

fake_csharp_toolchain = rule(
    impl = _fake_csharp_toolchain_impl,
    attrs = {
        "csc": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The Julia toolchain of the prelude's Julia rules, which the prelude has no rule for: the interpreter and the command processor over fake
# tools, with an environment of one variable.
def _fake_julia_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        JuliaToolchainInfo(
            julia = ctx.attrs.julia[RunInfo],
            env = {"FAKE_JULIA": "1"},
            cmd_processor = ctx.attrs.cmd_processor[RunInfo],
        ),
    ]

fake_julia_toolchain = rule(
    impl = _fake_julia_toolchain_impl,
    attrs = {
        "cmd_processor": attrs.dep(providers = [RunInfo]),
        "julia": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The MATLAB toolchain of matlab_program, which the prelude has no rule for: the executable over a fake tool.
def _fake_matlab_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        MatlabToolchainInfo(matlab_exe = ctx.attrs.matlab_exe[RunInfo]),
    ]

fake_matlab_toolchain = rule(
    impl = _fake_matlab_toolchain_impl,
    attrs = {
        "matlab_exe": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The Java test toolchain of the prelude's java_test and kotlin_test: the prelude's own java_test_toolchain names its test runner and
# runner library by targets of the prelude's Android tools, which a fixture does not build, so this rule gives the same providers over
# the prelude's list_class_names tool and a runner library jar of this cell.
def _fake_java_test_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        JavaTestToolchainInfo(
            junit5_test_runner_main_class_args = ctx.attrs.junit5_test_runner_main_class_args,
            junit_test_runner_main_class_args = ctx.attrs.junit_test_runner_main_class_args,
            jvm_args = ctx.attrs.jvm_args,
            list_class_names = ctx.attrs.list_class_names,
            test_runner_library_jar = ctx.attrs.test_runner_library_jar,
            testng_test_runner_main_class_args = ctx.attrs.testng_test_runner_main_class_args,
        ),
        TestListingInfo(list_tests = None),
    ]

fake_java_test_toolchain = rule(
    impl = _fake_java_test_toolchain_impl,
    attrs = {
        "junit5_test_runner_main_class_args": attrs.list(attrs.string()),
        "junit_test_runner_main_class_args": attrs.list(attrs.string()),
        "jvm_args": attrs.list(attrs.string(), default = []),
        "list_class_names": attrs.exec_dep(default = "prelude//java/tools:list_class_names", providers = [RunInfo]),
        "test_runner_library_jar": attrs.source(),
        "testng_test_runner_main_class_args": attrs.list(attrs.string()),
    },
    is_toolchain_rule = True,
)

# The Kotlin toolchain of the prelude's kotlin rules: the prelude's own system_kotlin_bootstrap_toolchain names its compiler, standard
# library and annotation processor by targets of the prelude's Android tools, which a fixture does not build, so this rule gives the same
# provider over the prelude's compile_kotlin tool, fake tools, and prebuilt jars of this cell.
def _fake_kotlin_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        KotlinToolchainInfo(
            annotation_processing_jar = ctx.attrs.annotation_processing_jar,
            compile_kotlin = ctx.attrs.compile_kotlin,
            dep_files = DepFiles("none"),
            kapt_base64_encoder = ctx.attrs.kapt_base64_encoder,
            kotlinc = ctx.attrs.kotlinc,
            kotlin_stdlib = ctx.attrs.kotlin_stdlib,
            kotlin_version = ctx.attrs.kotlin_version,
            kotlin_home_libraries = [],
            enable_incremental_compilation = False,
            kotlinc_protocol = "classic",
            kotlincd_jvm_args = [],
            kotlincd_jvm_args_target = [],
            track_files_which_skipped_compilation = False,
        ),
    ]

fake_kotlin_toolchain = rule(
    impl = _fake_kotlin_toolchain_impl,
    attrs = {
        "annotation_processing_jar": attrs.dep(),
        "compile_kotlin": attrs.dep(default = "prelude//kotlin/tools/compile_kotlin:compile_kotlin", providers = [RunInfo]),
        "kapt_base64_encoder": attrs.dep(providers = [RunInfo]),
        "kotlin_stdlib": attrs.dep(),
        "kotlin_version": attrs.string(),
        "kotlinc": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)

# The Java toolchain of the prelude's Android rules: they compile through the Java compiler daemon's protocol (javacd), whose tools the
# prelude's own javacd toolchain builds from its Java sources, so this rule gives the provider over the fake java and jars of this cell.
def _fake_android_java_toolchain_impl(ctx):
    java = ctx.attrs.java[RunInfo]
    return [
        DefaultInfo(),
        JavaPlatformInfo(name = ctx.label.name),
        JavaToolchainInfo(
            abi_generation_mode = AbiGenerationMode("none"),
            class_abi_generator = ctx.attrs.tool,
            class_loader_bootstrapper = ctx.attrs.class_loader_bootstrapper,
            compile_and_package = ctx.attrs.tool,
            compiler_class_to_source_map = ctx.attrs.tool,
            cp_snapshot_generator = None,
            dep_files = None,
            fat_jar = ctx.attrs.tool,
            gen_class_to_source_map = ctx.attrs.tool,
            gen_class_to_source_map_debuginfo = None,
            gen_class_to_source_map_include_sourceless_compiled_packages = [],
            global_code_config = {},
            is_bootstrap_toolchain = True,
            jar_builder = RunInfo(args = cmd_args(java, "-jar", ctx.attrs.jar_builder)),
            java = ctx.attrs.java,
            java_for_tests = java,
            javac_protocol = "javacd",
            javacd = ctx.attrs.javacd,
            javacd_jvm_args = [],
            javacd_jvm_args_target = [],
            javacd_main_class = "com.facebook.buck.jvm.java.stepsbuilder.javacd.main.JavaCDMain",
            merge_class_to_source_maps = ctx.attrs.tool,
            source_level = "8",
            target_level = "8",
            track_class_usage = False,
            uses_content_based_paths = False,
            zip_scrubber = RunInfo(args = cmd_args(java, "-jar", ctx.attrs.zip_scrubber)),
        ),
    ]

fake_android_java_toolchain = rule(
    impl = _fake_android_java_toolchain_impl,
    attrs = {
        "class_loader_bootstrapper": attrs.source(),
        "jar_builder": attrs.source(),
        "java": attrs.exec_dep(providers = [RunInfo]),
        "javacd": attrs.source(),
        "tool": attrs.exec_dep(providers = [RunInfo]),
        "zip_scrubber": attrs.source(),
    },
    is_toolchain_rule = True,
)

# The Haskell toolchain of the prelude's Haskell rules: the fields the prelude's own system_haskell_toolchain gives (the words `ghc`,
# `ghc-pkg` and `haddock`, no flags), plus the GHCi fields that rule leaves unset and haskell_ghci reads, over template files, the files
# of the GHCi installation and a fake template processor of this cell.
def _fake_haskell_toolchain_impl(ctx):
    return [
        DefaultInfo(),
        HaskellToolchainInfo(
            compiler = "ghc",
            packager = "ghc-pkg",
            linker = "ghc",
            haddock = "haddock",
            compiler_flags = [],
            linker_flags = [],
            ghci_script_template = ctx.attrs.ghci_script_template,
            ghci_iserv_template = ctx.attrs.ghci_iserv_template,
            ghci_binutils_path = "fake-binutils",
            ghci_lib_path = ctx.attrs.ghci_lib_path,
            ghci_ghc_path = ctx.attrs.ghci_ghc_path,
            ghci_iserv_path = ctx.attrs.ghci_iserv_path,
            ghci_iserv_prof_path = ctx.attrs.ghci_iserv_path,
            ghci_cxx_path = "fake-cxx",
            ghci_cc_path = "fake-cc",
            ghci_cpp_path = "fake-cpp",
            ghci_packager = ctx.attrs.ghci_packager,
            script_template_processor = ctx.attrs.script_template_processor,
        ),
        HaskellPlatformInfo(name = host_info().arch),
    ]

fake_haskell_toolchain = rule(
    impl = _fake_haskell_toolchain_impl,
    attrs = {
        "ghci_ghc_path": attrs.dep(),
        "ghci_iserv_path": attrs.dep(),
        "ghci_iserv_template": attrs.source(),
        "ghci_lib_path": attrs.dep(),
        "ghci_packager": attrs.dep(),
        "ghci_script_template": attrs.source(),
        "script_template_processor": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)
