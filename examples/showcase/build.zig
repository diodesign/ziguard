const std = @import("std");
const ziguard = @import("ziguard");

/// Single source of truth for showcase package paths.
const Layout = struct {
    pub const range_alloc = "src/range_alloc.zig";
    pub const main_root = "src/main.zig";
    pub const verify_range_alloc = "proofs/range_alloc.zig";
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const range_alloc_mod = b.addModule("range_alloc", .{
        .root_source_file = b.path(Layout.range_alloc),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "range-alloc-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path(Layout.main_root),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "range_alloc", .module = range_alloc_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    b.step("run", "Run the range allocator CLI demo").dependOn(&run_cmd.step);

    const lib_tests = b.addTest(.{ .root_module = range_alloc_mod });
    const run_lib_tests = b.addRunArtifact(lib_tests);
    b.step("test", "Run unit tests").dependOn(&run_lib_tests.step);

    const ziguard_dep = b.dependency("ziguard", .{});
    const proof_imports = [_]ziguard.ModuleImport{
        .{
            .name = "range_alloc",
            .source_file = b.path(Layout.range_alloc),
        },
    };

    const verify_host = ziguard.addVerifyStep(b, ziguard_dep, .{
        .root_source_file = b.path(Layout.verify_range_alloc),
        .imports = &proof_imports,
        .passthru_args = false,
    });
    const verify_riscv = ziguard.addVerifyStep(b, ziguard_dep, .{
        .root_source_file = b.path(Layout.verify_range_alloc),
        .imports = &proof_imports,
        .target = "riscv64-freestanding",
        .passthru_args = false,
    });

    const verify_step = b.step(
        "verify",
        "Run formal proofs on host and riscv64-freestanding",
    );
    verify_step.dependOn(verify_host);
    verify_step.dependOn(verify_riscv);

    const verify_host_step = b.step(
        "verify-host",
        "Run formal proofs on host (accepts passthrough flags)",
    );
    verify_host_step.dependOn(ziguard.addVerifyStep(b, ziguard_dep, .{
        .root_source_file = b.path(Layout.verify_range_alloc),
        .imports = &proof_imports,
    }));

    const verify_riscv_step = b.step(
        "verify-riscv",
        "Run formal proofs on riscv64-freestanding (accepts passthrough flags)",
    );
    verify_riscv_step.dependOn(ziguard.addVerifyStep(b, ziguard_dep, .{
        .root_source_file = b.path(Layout.verify_range_alloc),
        .imports = &proof_imports,
        .target = "riscv64-freestanding",
    }));
}
