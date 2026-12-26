const std = @import("std");

/// Single source of truth for repository paths used by the build graph.
const Layout = struct {
    pub const build_zon = "build.zig.zon";
    pub const lib_root = "src/lib.zig";
    pub const lib_submodules = [_][]const u8{
        "src/lib/panic.zig",
        "src/lib/allocator.zig",
    };
    pub const cli_root = "src/cli.zig";
    pub const shim_header = "shim/cbmc.h";

    pub const install_lib_root = "share/ziguard/src/lib.zig";
    pub const install_shim_header = "share/ziguard/shim/cbmc.h";

    pub const cli_args = "src/cli/args.zig";
    pub const cli_pipeline = "src/cli/pipeline.zig";
    pub const cli_compile = "src/cli/pipeline/compile.zig";
    pub const cli_assets = "src/cli/pipeline/assets.zig";
    pub const cli_c_scan = "src/cli/pipeline/c_scan.zig";
    pub const cli_cover = "src/cli/pipeline/cover.zig";
    pub const cli_process = "src/cli/pipeline/process.zig";
    pub const cli_target = "src/cli/pipeline/target.zig";
    pub const cli_verdict = "src/cli/pipeline/verdict.zig";
    pub const cli_cbmc = "src/cli/cbmc.zig";
    pub const cli_cbmc_trace = "src/cli/cbmc/trace.zig";
    pub const cli_source_map = "src/cli/source_map.zig";
    pub const cli_source_map_index = "src/cli/source_map/index.zig";
    pub const cli_source_map_imports = "src/cli/source_map/imports.zig";
    pub const cli_counterexample = "src/cli/counterexample.zig";
    pub const cli_assert_msg = "src/cli/counterexample/assert_msg.zig";
    pub const cli_discover = "src/cli/discover.zig";

    pub const example_align_buggy = "examples/alignment/buggy.zig";
    pub const example_align_fixed = "examples/alignment/fixed.zig";
    pub const example_bounds_safe = "examples/safety/checked.zig";
    pub const example_bounds_buggy = "examples/safety/buggy.zig";
    pub const example_ring_buffer = "examples/loops/ring_buffer.zig";
    pub const example_vacuous_buggy = "examples/reachability/vacuous.zig";
    pub const example_reachable = "examples/reachability/branches.zig";
    pub const example_page_entry = "examples/structures/page_entry.zig";
    pub const example_alloc_checked = "examples/allocators/checked.zig";
    pub const example_alloc_buggy = "examples/allocators/buggy.zig";
    pub const example_union_commands = "examples/unions/commands.zig";
    pub const example_union_buggy = "examples/unions/buggy.zig";

    pub const showcase_zon = "examples/showcase/build.zig.zon";
    pub const showcase_build = "examples/showcase/build.zig";
    pub const showcase_range_alloc = "examples/showcase/src/range_alloc.zig";
    pub const showcase_main = "examples/showcase/src/main.zig";
    pub const showcase_verify = "examples/showcase/proofs/range_alloc.zig";
    pub const showcase_buggy = "examples/showcase/proofs/buggy_demo.zig";

    pub const proof_args = "proofs/args.zig";
    pub const proof_compile = "proofs/compile.zig";
    pub const proof_source_map = "proofs/source_map.zig";
    pub const proof_verdict = "proofs/verdict.zig";

    pub const self_test_script = "tests/run.sh";
    pub const self_test_runner = "tests/runner.py";
    pub const self_test_cases = "tests/cases.json";
    pub const test_integer_overflow = "tests/integer_overflow.zig";
    pub const test_slice_bounds = "tests/slice_bounds.zig";
    pub const test_runtime_panics = "tests/runtime_panics.zig";
    pub const test_cover_reachability = "tests/cover_reachability.zig";
    pub const test_unwind_bounds = "tests/unwind_bounds.zig";
    pub const test_pointers_and_structs = "tests/pointers_and_structs.zig";
    pub const test_allocators = "tests/allocators.zig";
    pub const test_tagged_unions = "tests/tagged_unions.zig";
    pub const test_atomics_and_crypto = "tests/atomics_and_crypto.zig";
    pub const cli_integration_script = "tests/cli.py";
    pub const hardening_integration_script = "tests/hardening.py";
    pub const release_integration_script = "tests/release_checks.py";
    pub const consumer_integration_script = "tests/consumer.py";
    pub const examples_integration_script = "tests/examples.py";
};

/// A production Zig module exposed to a proof harness via `--dep name=path`.
pub const ModuleImport = struct {
    name: []const u8,
    source_file: std.Build.LazyPath,
};

/// Configuration for `addVerifyRun` and `addVerifyStep`.
pub const VerifyOptions = struct {
    root_source_file: ?std.Build.LazyPath = null,
    root_source_files: []const std.Build.LazyPath = &.{},
    imports: []const ModuleImport = &.{},
    extra_inputs: []const std.Build.LazyPath = &.{},
    unwind: ?u32 = null,
    target: ?[]const u8 = null,
    optimize: ?[]const u8 = null,
    timeout_secs: ?u32 = null,
    object_bits: ?u32 = null,
    cover: bool = true,
    allow_no_cover: bool = false,
    filter: ?[]const u8 = null,
    json: bool = false,
    verbose: bool = false,
    passthru_args: bool = true,
};

fn submodulePaths(
    owner: anytype,
) [Layout.lib_submodules.len]std.Build.LazyPath {
    var out: [Layout.lib_submodules.len]std.Build.LazyPath = undefined;
    for (Layout.lib_submodules, 0..) |sub, i| out[i] = owner.path(sub);
    return out;
}

/// Creates a `Run` step executing `ziguard verify` for a downstream project.
pub fn addVerifyRun(
    b: *std.Build,
    ziguard_dep: *std.Build.Dependency,
    options: VerifyOptions,
) *std.Build.Step.Run {
    const cli_exe = ziguard_dep.artifact("ziguard");
    const lib_inputs = submodulePaths(ziguard_dep);
    return addVerifyRunInternal(
        b,
        cli_exe,
        ziguard_dep.path(Layout.lib_root),
        &lib_inputs,
        ziguard_dep.path(Layout.shim_header),
        options,
    );
}

/// Convenience helper returning the underlying `std.Build.Step` for CI wiring.
pub fn addVerifyStep(
    b: *std.Build,
    ziguard_dep: *std.Build.Dependency,
    options: VerifyOptions,
) *std.Build.Step {
    return &addVerifyRun(b, ziguard_dep, options).step;
}

fn addVerifyRunInternal(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
    ziguard_lib: std.Build.LazyPath,
    lib_inputs: []const std.Build.LazyPath,
    shim_header: std.Build.LazyPath,
    options: VerifyOptions,
) *std.Build.Step.Run {
    const run = b.addRunArtifact(cli_exe);
    run.addArg("verify");

    run.addArg("--ziguard-lib");
    run.addFileArg(ziguard_lib);
    for (lib_inputs) |inp| run.addFileInput(inp);

    run.addArg("--shim");
    run.addFileArg(shim_header);

    if (options.unwind) |u| run.addArgs(&.{ "--unwind", b.fmt("{d}", .{u}) });
    if (options.target) |t| run.addArgs(&.{ "--target", t });
    if (options.optimize) |opt| run.addArgs(&.{ "--optimize", opt });
    if (options.timeout_secs) |secs| {
        run.addArgs(&.{ "--timeout", b.fmt("{d}", .{secs}) });
    }
    if (options.object_bits) |bits| {
        run.addArgs(&.{ "--object-bits", b.fmt("{d}", .{bits}) });
    }
    if (!options.cover) run.addArg("--no-cover");
    if (options.allow_no_cover) run.addArg("--allow-no-cover");
    if (options.filter) |flt| run.addArgs(&.{ "--filter", flt });
    if (options.json) run.addArg("--json");
    if (options.verbose) run.addArg("--verbose");

    for (options.imports) |imp| {
        run.addArg("--dep");
        run.addPrefixedFileArg(b.fmt("{s}=", .{imp.name}), imp.source_file);
    }
    for (options.extra_inputs) |extra| run.addFileInput(extra);
    if (options.root_source_file) |f| run.addFileArg(f);
    for (options.root_source_files) |f| run.addFileArg(f);
    if (options.passthru_args) run.addPassthruArgs();

    return run;
}

fn addInternalVerify(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
    options: VerifyOptions,
) *std.Build.Step {
    const lib_inputs = submodulePaths(b);
    return &addVerifyRunInternal(
        b,
        cli_exe,
        b.path(Layout.lib_root),
        &lib_inputs,
        b.path(Layout.shim_header),
        options,
    ).step;
}

fn wireUnitTests(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    ziguard_mod: *std.Build.Module,
    cli_exe: *std.Build.Step.Compile,
) void {
    const test_step = b.step("test", "Run unit tests");

    const lib_tests = b.addTest(.{ .root_module = ziguard_mod });
    test_step.dependOn(&b.addRunArtifact(lib_tests).step);

    const cli_tests = b.addTest(.{ .root_module = cli_exe.root_module });
    test_step.dependOn(&b.addRunArtifact(cli_tests).step);

    const showcase_mod = b.createModule(.{
        .root_source_file = b.path(Layout.showcase_range_alloc),
        .target = target,
        .optimize = optimize,
    });
    const showcase_tests = b.addTest(.{ .root_module = showcase_mod });
    test_step.dependOn(&b.addRunArtifact(showcase_tests).step);
}

fn wireVerifySteps(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
) void {
    const verify_examples = b.step(
        "verify-examples",
        "Verify all must-pass tour examples and showcase proofs",
    );
    const simple_examples = [_]std.Build.LazyPath{
        b.path(Layout.example_align_fixed),
        b.path(Layout.example_bounds_safe),
        b.path(Layout.example_reachable),
        b.path(Layout.example_page_entry),
        b.path(Layout.example_union_commands),
    };
    verify_examples.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_files = &simple_examples,
        .passthru_args = false,
    }));
    verify_examples.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.example_alloc_checked),
        .object_bits = 10,
        .passthru_args = false,
    }));
    verify_examples.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.example_ring_buffer),
        .unwind = 10,
        .passthru_args = false,
    }));
    verify_examples.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.showcase_verify),
        .imports = &.{
            .{
                .name = "range_alloc",
                .source_file = b.path(Layout.showcase_range_alloc),
            },
        },
        .passthru_args = false,
    }));

    const pipeline_inputs = [_]std.Build.LazyPath{
        b.path(Layout.cli_args),
        b.path(Layout.cli_discover),
        b.path(Layout.cli_cbmc),
        b.path(Layout.cli_cbmc_trace),
        b.path(Layout.cli_source_map),
        b.path(Layout.cli_source_map_index),
        b.path(Layout.cli_source_map_imports),
        b.path(Layout.cli_counterexample),
        b.path(Layout.cli_assert_msg),
        b.path(Layout.cli_compile),
        b.path(Layout.cli_assets),
        b.path(Layout.cli_c_scan),
        b.path(Layout.cli_cover),
        b.path(Layout.cli_process),
        b.path(Layout.cli_target),
        b.path(Layout.cli_verdict),
    };
    const pipeline_dep = [_]ModuleImport{
        .{ .name = "pipeline", .source_file = b.path(Layout.cli_pipeline) },
    };

    const verify_self = b.step(
        "verify-self",
        "Formally verify ziguard's own CLI and pipeline modules",
    );
    verify_self.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.proof_args),
        .imports = &.{
            .{ .name = "args", .source_file = b.path(Layout.cli_args) },
        },
        .unwind = 12,
        .object_bits = 10,
        .passthru_args = false,
    }));
    const compile_proof_slices = [_]struct {
        filter: []const u8,
        unwind: u32,
    }{
        .{ .filter = "proof_sanitize_stem_safety", .unwind = 12 },
        .{ .filter = "proof_sanitize_stem_truncation", .unwind = 72 },
        .{ .filter = "proof_parse_zig_env_lib_dir", .unwind = 16 },
        .{ .filter = "proof_detect_bloat_symbol", .unwind = 16 },
        .{ .filter = "proof_detect_bloat_known_markers", .unwind = 52 },
        .{ .filter = "proof_detect_inline_asm_safety", .unwind = 12 },
        .{ .filter = "proof_detect_inline_asm_patterns", .unwind = 44 },
    };
    for (compile_proof_slices) |slice| {
        verify_self.dependOn(addInternalVerify(b, cli_exe, .{
            .root_source_file = b.path(Layout.proof_compile),
            .imports = &pipeline_dep,
            .extra_inputs = &pipeline_inputs,
            .filter = slice.filter,
            .unwind = slice.unwind,
            .timeout_secs = 120,
            .object_bits = 11,
            .passthru_args = false,
        }));
    }
    verify_self.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.proof_source_map),
        .imports = &pipeline_dep,
        .extra_inputs = &pipeline_inputs,
        .unwind = 10,
        .object_bits = 10,
        .passthru_args = false,
    }));
    verify_self.dependOn(addInternalVerify(b, cli_exe, .{
        .root_source_file = b.path(Layout.proof_verdict),
        .imports = &pipeline_dep,
        .extra_inputs = &pipeline_inputs,
        .unwind = 16,
        .passthru_args = false,
    }));

    const verify_step = b.step(
        "verify",
        "Run all tour examples and ziguard self-verification proofs",
    );
    verify_step.dependOn(verify_examples);
    verify_step.dependOn(verify_self);
}

fn addFileInputs(
    b: *std.Build,
    run: *std.Build.Step.Run,
    paths: []const []const u8,
) void {
    for (paths) |p| run.addFileInput(b.path(p));
}

fn wireSelfTestSteps(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
) void {
    const core_assets = [_][]const u8{
        Layout.build_zon,
        Layout.lib_root,
        Layout.shim_header,
    } ++ Layout.lib_submodules;
    const self_test_harnesses = [_][]const u8{
        Layout.test_integer_overflow,
        Layout.test_slice_bounds,
        Layout.test_runtime_panics,
        Layout.test_cover_reachability,
        Layout.test_unwind_bounds,
        Layout.test_pointers_and_structs,
        Layout.test_allocators,
        Layout.test_tagged_unions,
        Layout.test_atomics_and_crypto,
    };
    const all_example_files = [_][]const u8{
        Layout.example_align_buggy,
        Layout.example_align_fixed,
        Layout.example_bounds_safe,
        Layout.example_bounds_buggy,
        Layout.example_ring_buffer,
        Layout.example_vacuous_buggy,
        Layout.example_reachable,
        Layout.example_page_entry,
        Layout.example_alloc_checked,
        Layout.example_alloc_buggy,
        Layout.example_union_commands,
        Layout.example_union_buggy,
        Layout.showcase_zon,
        Layout.showcase_build,
        Layout.showcase_range_alloc,
        Layout.showcase_main,
        Layout.showcase_verify,
        Layout.showcase_buggy,
    };

    const bash_exe = b.findProgramLazy(.{ .names = &.{"bash"} });
    const run_self_tests = std.Build.Step.Run.create(b, "run self-test");
    run_self_tests.setEnvironmentVariable("PYTHONDONTWRITEBYTECODE", "1");
    run_self_tests.addFileArg(bash_exe);
    run_self_tests.addFileArg(b.path(Layout.self_test_script));
    run_self_tests.addFileInput(b.path(Layout.self_test_runner));
    run_self_tests.addFileInput(b.path(Layout.self_test_cases));
    addFileInputs(b, run_self_tests, &core_assets);
    addFileInputs(b, run_self_tests, &self_test_harnesses);
    run_self_tests.addFileInput(b.path(Layout.example_align_buggy));
    run_self_tests.addFileInput(b.path(Layout.example_align_fixed));
    run_self_tests.setCwd(b.path("."));

    const installed_cli: std.Build.LazyPath = .{
        .relative = .{ .base = .install_bin, .sub_path = cli_exe.out_filename },
    };
    const python_exe = b.findProgramLazy(.{ .names = &.{"python3"} });

    const run_cli_e2e = std.Build.Step.Run.create(b, "run cli-integration");
    run_cli_e2e.setEnvironmentVariable("PYTHONDONTWRITEBYTECODE", "1");
    run_cli_e2e.step.dependOn(b.getInstallStep());
    run_cli_e2e.addFileArg(python_exe);
    run_cli_e2e.addFileArg(b.path(Layout.cli_integration_script));
    run_cli_e2e.addFileInput(b.path(Layout.hardening_integration_script));
    run_cli_e2e.addFileInput(b.path(Layout.release_integration_script));
    run_cli_e2e.addFileInput(b.path(Layout.consumer_integration_script));
    run_cli_e2e.addFileInput(cli_exe.getEmittedBin());
    run_cli_e2e.addFileArg(installed_cli);
    addFileInputs(b, run_cli_e2e, &core_assets);
    addFileInputs(b, run_cli_e2e, &self_test_harnesses);
    addFileInputs(b, run_cli_e2e, &all_example_files);
    run_cli_e2e.setCwd(b.path("."));

    const run_examples_e2e = std.Build.Step.Run.create(
        b,
        "run examples-integration",
    );
    run_examples_e2e.setEnvironmentVariable("PYTHONDONTWRITEBYTECODE", "1");
    run_examples_e2e.step.dependOn(b.getInstallStep());
    run_examples_e2e.step.dependOn(&run_cli_e2e.step);
    run_examples_e2e.addFileArg(python_exe);
    run_examples_e2e.addFileArg(b.path(Layout.examples_integration_script));
    run_examples_e2e.addFileInput(b.path(Layout.consumer_integration_script));
    run_examples_e2e.addFileInput(cli_exe.getEmittedBin());
    run_examples_e2e.addFileArg(installed_cli);
    addFileInputs(b, run_examples_e2e, &core_assets);
    addFileInputs(b, run_examples_e2e, &all_example_files);
    run_examples_e2e.setCwd(b.path("."));

    const self_test_step = b.step(
        "self-test",
        "Run CBMC drift-prevention, CLI, and examples integration tests",
    );
    self_test_step.dependOn(&run_self_tests.step);
    self_test_step.dependOn(&run_cli_e2e.step);
    self_test_step.dependOn(&run_examples_e2e.step);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const ziguard_mod = b.addModule("ziguard", .{
        .root_source_file = b.path(Layout.lib_root),
        .target = target,
        .optimize = optimize,
    });

    const cli_exe = b.addExecutable(.{
        .name = "ziguard",
        .root_module = b.createModule(.{
            .root_source_file = b.path(Layout.cli_root),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ziguard", .module = ziguard_mod },
            },
        }),
    });
    b.installArtifact(cli_exe);
    b.installFile(Layout.lib_root, Layout.install_lib_root);
    for (Layout.lib_submodules) |sub| {
        b.installFile(sub, b.fmt("share/ziguard/{s}", .{sub}));
    }
    b.installFile(Layout.shim_header, Layout.install_shim_header);

    const run_cmd = b.addRunArtifact(cli_exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the ziguard CLI");
    run_step.dependOn(&run_cmd.step);

    wireUnitTests(b, target, optimize, ziguard_mod, cli_exe);
    wireVerifySteps(b, cli_exe);
    wireSelfTestSteps(b, cli_exe);
}
