# The fake tools of the toolchains cell: a tool is the command line of the word that names it and the arguments it is given, a program no
# fixture action runs.
load("@prelude//java:java_toolchain.bzl", "AbiGenerationMode", "DepFiles", "JavaPlatformInfo", "JavaTestToolchainInfo", "JavaToolchainInfo")
load("@prelude//kotlin:kotlin_toolchain.bzl", "KotlinToolchainInfo")
load("@prelude//tests:test_listing.bzl", "TestListingInfo")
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
