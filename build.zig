const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Expose the core verification primitives module for downstream Zig packages.
    const zkani_mod = b.addModule("zkani", .{
        .root_source_file = b.path("src/lib.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Minimal Batch 1 CLI stub executable (full CLI arrives in Batch 3).
    const cli_exe = b.addExecutable(.{
        .name = "zkani",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli.zig"),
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

    const lib_tests = b.addTest(.{
        .root_module = zkani_mod,
    });
    const run_lib_tests = b.addRunArtifact(lib_tests);

    const cli_tests = b.addTest(.{
        .root_module = cli_exe.root_module,
    });
    const run_cli_tests = b.addRunArtifact(cli_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_tests.step);
    test_step.dependOn(&run_cli_tests.step);

    const run_self_tests = b.addSystemCommand(&.{ "bash", "tests/run_self_tests.sh" });
    run_self_tests.setCwd(b.path("."));
    const self_test_step = b.step("self-test", "Run the CBMC drift-prevention self-test suite");
    self_test_step.dependOn(&run_self_tests.step);
}
