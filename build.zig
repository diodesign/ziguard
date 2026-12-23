const std = @import("std");

/// Single source of truth for repository paths used by the build graph.
const Layout = struct {
    pub const lib_root = "src/lib.zig";
    pub const panic_source = "src/lib/panic.zig";
    pub const cli_root = "src/cli.zig";
    pub const shim_header = "shim/zkani_cbmc_shim.h";
    pub const example_fixed = "examples/align_up_fixed.zig";
    pub const self_test_script = "tests/run_self_tests.sh";
    pub const self_test_runner = "tests/runner.py";
    pub const self_test_cases = "tests/cases.json";
    pub const cli_integration_script = "tests/cli_integration.py";
    pub const consumer_integration_script = "tests/consumer_integration.py";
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

/// Creates a `Run` step that executes `zkani verify` for a downstream project.
pub fn addVerifyRun(
    b: *std.Build,
    zkani_dep: *std.Build.Dependency,
    options: VerifyOptions,
) *std.Build.Step.Run {
    const cli_exe = zkani_dep.artifact("zkani");
    return addVerifyRunInternal(
        b,
        cli_exe,
        zkani_dep.path(Layout.lib_root),
        zkani_dep.path(Layout.panic_source),
        zkani_dep.path(Layout.shim_header),
        options,
    );
}

/// Convenience helper returning the underlying `std.Build.Step` for CI wiring.
pub fn addVerifyStep(
    b: *std.Build,
    zkani_dep: *std.Build.Dependency,
    options: VerifyOptions,
) *std.Build.Step {
    return &addVerifyRun(b, zkani_dep, options).step;
}

fn addVerifyRunInternal(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
    zkani_lib: std.Build.LazyPath,
    panic_source: std.Build.LazyPath,
    shim_header: std.Build.LazyPath,
    options: VerifyOptions,
) *std.Build.Step.Run {
    const run = b.addRunArtifact(cli_exe);
    run.addArg("verify");

    run.addArg("--zkani-lib");
    run.addFileArg(zkani_lib);
    run.addFileInput(panic_source);

    run.addArg("--shim");
    run.addFileArg(shim_header);

    if (options.unwind) |u| {
        run.addArgs(&.{ "--unwind", b.fmt("{d}", .{u}) });
    }
    if (options.target) |t| {
        run.addArgs(&.{ "--target", t });
    }
    if (options.optimize) |opt| {
        run.addArgs(&.{ "--optimize", opt });
    }
    if (options.timeout_secs) |secs| {
        run.addArgs(&.{ "--timeout", b.fmt("{d}", .{secs}) });
    }
    if (options.object_bits) |bits| {
        run.addArgs(&.{ "--object-bits", b.fmt("{d}", .{bits}) });
    }
    if (!options.cover) {
        run.addArg("--no-cover");
    }
    if (options.allow_no_cover) {
        run.addArg("--allow-no-cover");
    }
    if (options.filter) |flt| {
        run.addArgs(&.{ "--filter", flt });
    }
    if (options.json) {
        run.addArg("--json");
    }
    if (options.verbose) {
        run.addArg("--verbose");
    }

    for (options.imports) |imp| {
        run.addArg("--dep");
        run.addPrefixedFileArg(b.fmt("{s}=", .{imp.name}), imp.source_file);
    }
    for (options.extra_inputs) |extra| {
        run.addFileInput(extra);
    }
    if (options.root_source_file) |root_file| {
        run.addFileArg(root_file);
    }
    for (options.root_source_files) |root_file| {
        run.addFileArg(root_file);
    }
    if (options.passthru_args) {
        run.addPassthruArgs();
    }

    return run;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zkani_mod = b.addModule("zkani", .{
        .root_source_file = b.path(Layout.lib_root),
        .target = target,
        .optimize = optimize,
    });

    const cli_exe = b.addExecutable(.{
        .name = "zkani",
        .root_module = b.createModule(.{
            .root_source_file = b.path(Layout.cli_root),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zkani", .module = zkani_mod },
            },
        }),
    });
    b.installArtifact(cli_exe);

    const run_cmd = b.addRunArtifact(cli_exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the zkani CLI");
    run_step.dependOn(&run_cmd.step);

    const verify_run = addVerifyRunInternal(
        b,
        cli_exe,
        b.path(Layout.lib_root),
        b.path(Layout.panic_source),
        b.path(Layout.shim_header),
        .{
            .root_source_file = b.path(Layout.example_fixed),
        },
    );
    const verify_step = b.step(
        "verify",
        "Verify the overflow-safe alignUp example via zkani CLI",
    );
    verify_step.dependOn(&verify_run.step);

    const lib_tests = b.addTest(.{ .root_module = zkani_mod });
    const run_lib_tests = b.addRunArtifact(lib_tests);

    const cli_tests = b.addTest(.{ .root_module = cli_exe.root_module });
    const run_cli_tests = b.addRunArtifact(cli_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_tests.step);
    test_step.dependOn(&run_cli_tests.step);

    const bash_exe = b.findProgramLazy(.{ .names = &.{"bash"} });
    const run_self_tests = std.Build.Step.Run.create(b, "run self-test");
    run_self_tests.addFileArg(bash_exe);
    run_self_tests.addFileArg(b.path(Layout.self_test_script));
    run_self_tests.addFileInput(b.path(Layout.self_test_runner));
    run_self_tests.addFileInput(b.path(Layout.self_test_cases));
    run_self_tests.addFileInput(b.path(Layout.lib_root));
    run_self_tests.addFileInput(b.path(Layout.panic_source));
    run_self_tests.addFileInput(b.path(Layout.shim_header));
    run_self_tests.setCwd(b.path("."));

    const python_exe = b.findProgramLazy(.{ .names = &.{"python3"} });
    const run_cli_e2e = std.Build.Step.Run.create(b, "run cli-integration");
    run_cli_e2e.addFileArg(python_exe);
    run_cli_e2e.addFileArg(b.path(Layout.cli_integration_script));
    run_cli_e2e.addFileInput(b.path(Layout.consumer_integration_script));
    run_cli_e2e.addArtifactArg(cli_exe);
    run_cli_e2e.addFileInput(b.path(Layout.lib_root));
    run_cli_e2e.addFileInput(b.path(Layout.panic_source));
    run_cli_e2e.addFileInput(b.path(Layout.shim_header));
    run_cli_e2e.setCwd(b.path("."));

    const self_test_step = b.step(
        "self-test",
        "Run CBMC drift-prevention and CLI integration tests",
    );
    self_test_step.dependOn(&run_self_tests.step);
    self_test_step.dependOn(&run_cli_e2e.step);
}
