//! Native Zig compiler, linked to the slopifc C ABI. Pass -Dsdk=<directory>
//! to use a different set of matching headers and shared library.
const std = @import("std");

fn embedLibraries(b: *std.Build, module: *std.Build.Module) void {
    inline for (@import("zig/library.zig").modules) |name| {
        module.addAnonymousImport(name, .{
            .root_source_file = b.path("lib/std/" ++ name["std:".len..] ++ ".slopifc"),
        });
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.lang.Optimize, "optimize", "Optimization mode") orelse .safe;
    const tools = b.step("tools", "Install the SDK-free language tools and server");
    const tool_tests = b.step("test-tools", "Run the SDK-free tooling tests");
    inline for (.{ "slopifc-tools", "slopifc-lsp" }, .{ "tool_cli", "lsp" }) |name, src| {
        const module = b.createModule(.{
            .root_source_file = b.path("zig/" ++ src ++ ".zig"),
            .target = target,
            .optimize = optimize,
        });
        embedLibraries(b, module);
        const install = b.addInstallArtifact(b.addExecutable(.{ .name = name, .root_module = module }), .{});
        tools.dependOn(&install.step);
        const suite = b.addRunArtifact(b.addTest(.{ .root_module = module }));
        suite.has_side_effects = true;
        tool_tests.dependOn(&suite.step);
    }
    const page = b.createModule(.{
        .root_source_file = b.path("zig/web.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
        .optimize = .safe,
        .strip = true,
    });
    embedLibraries(b, page);
    const web = b.addExecutable(.{ .name = "slopifc-lsp", .root_module = page });
    web.entry = .disabled;
    web.rdynamic = true;
    web.stack_size = 16 << 20;
    const playground = b.step("playground", "Install the playground compiler and language server");
    const server = b.addInstallArtifact(web, .{});
    tools.dependOn(&server.step);
    playground.dependOn(&server.step);
    b.getInstallStep().dependOn(tools);
    const dir = b.option([]const u8, "sdk", "slopifc native SDK directory") orelse "out/zig-sdk";
    const sdk = if (std.fs.path.isAbsolute(dir)) b.graph.cwdRelativePath(dir) else b.path(dir);
    const basename = switch (target.result.os.tag) {
        .windows => "slopifc_native.dll",
        .macos => "libslopifc_native.dylib",
        else => "libslopifc_native.so",
    };
    const library = sdk.path(b, basename);
    const headers = b.addTranslateC(.{
        .root_source_file = sdk.path(b, "slopifc_native.h"),
        .target = target,
        .optimize = optimize,
    });
    const slopifc = b.createModule(.{
        .root_source_file = b.path("zig/slopifc.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    slopifc.addImport("c", headers.createModule());
    slopifc.addObjectFile(library);
    switch (target.result.os.tag) {
        .windows => {},
        .macos => slopifc.addRPathSpecial("@executable_path"),
        else => slopifc.addRPathSpecial("$ORIGIN"),
    }

    // The compiler for the playground's page, with the engine linked in.
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi });
    const page_headers = b.addTranslateC(.{
        .root_source_file = sdk.path(b, "slopifc_native.h"),
        .target = wasi,
        .optimize = .fast,
    });
    const page_slopifc = b.createModule(.{
        .root_source_file = b.path("zig/slopifc.zig"),
        .target = wasi,
        .optimize = .fast,
        .link_libc = true,
    });
    page_slopifc.addImport("c", page_headers.createModule());
    page_slopifc.addObjectFile(sdk.path(b, "slopifc_native.wasm.a"));
    const compiler = b.createModule(.{
        .root_source_file = b.path("zig/web_compiler.zig"),
        .target = wasi,
        .optimize = .fast,
        .single_threaded = true,
        .strip = true,
    });
    compiler.addImport("slopifc", page_slopifc);
    embedLibraries(b, compiler);
    const web_compiler = b.addExecutable(.{ .name = "slopifc-compiler", .root_module = compiler });
    web_compiler.entry = .disabled;
    web_compiler.wasi_exec_model = .reactor;
    web_compiler.rdynamic = true;
    web_compiler.stack_size = 16 << 20;
    playground.dependOn(&b.addInstallArtifact(web_compiler, .{}).step);

    const main = b.createModule(.{
        .root_source_file = b.path("zig/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    main.addImport("slopifc", slopifc);
    embedLibraries(b, main);

    const exe = b.addExecutable(.{ .name = "slopifc-authoring", .root_module = main });
    b.installArtifact(exe);
    b.getInstallStep().dependOn(&b.addInstallBinFile(library, basename).step);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the native authoring compiler").dependOn(&run.step);

    const tests = b.addRunArtifact(b.addTest(.{ .root_module = main }));
    tests.has_side_effects = true; // Integration tests read the editable example projects.
    const all_tests = b.step("test", "Run the native authoring and editor tests");
    all_tests.dependOn(&tests.step);
    all_tests.dependOn(tool_tests);

    // Build steps may execute a cached binary outside the install directory.
    const env = switch (target.result.os.tag) {
        .windows => "PATH",
        .macos => "DYLD_LIBRARY_PATH",
        else => "LD_LIBRARY_PATH",
    };
    for ([_]*std.Build.Step.Run{ run, tests }) |step| {
        const old = step.getEnvMap().get(env) orelse "";
        step.setEnvironmentVariable(env, b.fmt("{s}{c}{s}", .{ dir, std.fs.path.delimiter, old }));
    }
}
