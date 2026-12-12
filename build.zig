const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_arch = .x86,
            .os_tag = .windows,
            .abi = .gnu,
        },
    });
    const optimize = b.standardOptimizeOption(.{});
    const cflags: []const []const u8 = &.{ "-Wall", "-fno-stack-protector" };

    // ---- Build MinHook static library ----
    const minhook = b.addLibrary(.{
        .name = "minhook",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    minhook.root_module.addIncludePath(b.path("vendor/minhook/include"));
    minhook.root_module.addCSourceFiles(.{
        .files = &.{
            "vendor/minhook/src/buffer.c",
            "vendor/minhook/src/hde/hde32.c",
            "vendor/minhook/src/hde/hde64.c",
            "vendor/minhook/src/hook.c",
            "vendor/minhook/src/trampoline.c",
        },
        .flags = cflags,
    });

    minhook.installHeader(b.path("vendor/minhook/include/MinHook.h"), "MinHook.h");

    // ---- Build injector executable ----
    const injector = b.addExecutable(.{
        .name = "injector",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    injector.root_module.addCSourceFile(.{
        .file = b.path("src/injector.c"),
        .flags = cflags,
    });
    b.installArtifact(injector);

    // ---- Build proxy DLLs ----
    const dll_names: []const []const u8 = &.{ "kernel32", "server", "ws2_32" };
    for (dll_names) |name| {
        const dll = b.addLibrary(.{
            .name = b.fmt("hook_{s}", .{name}),
            .linkage = .dynamic,
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
            }),
        });

        dll.root_module.addCSourceFile(.{
            .file = b.path(b.fmt("src/{s}_proxy.c", .{name})),
            .flags = cflags,
        });

        dll.root_module.linkLibrary(minhook);
        dll.root_module.linkSystemLibrary("shlwapi", .{});
        dll.root_module.linkSystemLibrary("ws2_32", .{});
        b.installArtifact(dll);
    }

    const clean = b.addRunArtifact(b.addExecutable(.{
        .name = "clean",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/clean.zig"),
            .target = b.graph.host,
        }),
    }));
    clean.setCwd(b.path("."));
    b.step("clean", "Remove zig-out and zig-cache directories").dependOn(&clean.step);
}
