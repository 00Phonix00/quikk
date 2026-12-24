const std = @import("std");
const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Defaults to safe") orelse .safe;
    const testing = b.option(bool, "testing", "Add the test driver to the app window") orelse false;

    const options = b.addOptions();
    options.addOption(bool, "testing", testing);
    const portable = b.option(bool, "portable", "Use what Windows and Linux use on macOS too, for tests") orelse false;
    options.addOption(bool, "portable", portable);
    // Another one is only for trying out updates.
    const version = b.option([]const u8, "version", "Say that this is another version") orelse zon.version;
    options.addOption([]const u8, "version", version);
    const options_module = options.createModule();

    const core = b.createModule(.{
        .root_source_file = b.path("native/core/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "options", .module = options_module }},
    });

    const node = b.addExecutable(.{ .name = if (testing) "quikk-node-test" else "quikk-node", .root_module = b.createModule(.{
        .root_source_file = b.path("native/cli.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "core", .module = core }},
    }) });
    const node_step = b.step("node", "Build the node without a window");
    node_step.dependOn(&b.addInstallArtifact(node, .{}).step);

    const husk = b.createModule(.{
        .root_source_file = b.path("native/husk/husk.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "options", .module = options_module }, .{ .name = "core", .module = core } },
    });
    const mac = target.result.os.tag == .macos;
    if (mac) for ([_][]const u8{ "AppKit", "CoreText", "CoreGraphics", "QuartzCore", "IOSurface", "AudioToolbox", "CoreAudio", "CoreFoundation", "UserNotifications", "ImageIO", "ScreenCaptureKit", "AVFoundation", "CoreMedia", "CoreVideo", "Security", "LocalAuthentication" }) |f| husk.linkFramework(f, .{});
    if (mac) husk.linkSystemLibrary("objc", .{});
    // Zig only looks for these by itself when it builds for exactly this Mac.
    if (mac and !target.query.isNativeOs()) {
        const sdk = std.mem.trim(u8, b.run(&.{ "/usr/bin/xcrun", "--show-sdk-path" }), "\n");
        husk.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
        husk.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
    }

    const app = b.addExecutable(.{ .name = "Quikk", .root_module = b.createModule(.{
        .root_source_file = b.path("native/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "core", .module = core }, .{ .name = "husk", .module = husk } },
    }) });
    if (!mac) {
        app.name = if (testing) "quikk-test" else "quikk";
        app.out_filename = b.fmt("{s}{s}", .{ app.name, target.result.exeFileExt() });
        // No black window with text beside ours.
        if (target.result.os.tag == .windows and !testing) app.subsystem = .windows;
        b.installArtifact(app);
        addTests(b, target, optimize, core, options_module);
        return;
    }
    const bundle = if (testing) "QuikkTest.app/Contents" else "Quikk.app/Contents";
    const install = b.getInstallStep();
    const parts = [_]*std.Build.Step{
        &b.addInstallArtifact(app, .{ .dest_dir = .{ .override = .{ .custom = b.fmt("{s}/MacOS", .{bundle}) } } }).step,
        &b.addInstallFile(b.addWriteFiles().add("Info.plist", std.mem.replaceOwned(u8, b.allocator, @embedFile("native/Info.plist"), "0.0.0", version) catch @panic("OOM")), b.fmt("{s}/Info.plist", .{bundle})).step,
        &b.addInstallFile(b.path("native/Quikk.icns"), b.fmt("{s}/Resources/Quikk.icns", .{bundle})).step,
    };
    // Signed without a developer account, which is enough to run it on the Mac that built it.
    const sign = b.addSystemCommand(&.{ "/usr/bin/codesign", "--force", "--sign", "-" });
    sign.addDirectoryArg(.{ .relative = .{ .base = .install_prefix, .sub_path = if (testing) "QuikkTest.app" else "Quikk.app" } });
    sign.has_side_effects = true;
    for (parts) |p| sign.step.dependOn(p);
    install.dependOn(&sign.step);

    const open = b.addSystemCommand(&.{"/usr/bin/open"});
    open.addDirectoryArg(.{ .relative = .{ .base = .install_prefix, .sub_path = if (testing) "QuikkTest.app" else "Quikk.app" } });
    open.has_side_effects = true;
    open.step.dependOn(install);
    b.step("run", "Build the app and open it").dependOn(&open.step);

    addTests(b, target, optimize, core, options_module);
}

/// One program per part, so they build and run side by side.
fn addTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module, options_module: *std.Build.Module) void {
    const test_step = b.step("test", "Run the unit tests");
    for ([_][]const u8{ "names", "words", "disk", "keys", "chain", "noise", "net", "node", "relay", "mail", "codec", "voice", "update" }) |name| {
        const t = b.addTest(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("native/core/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "options", .module = options_module }},
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
    for ([_][]const u8{ "path", "canvas", "truetype", "emoji", "notify", "taken" }) |name| {
        // On Windows this one needs the window.
        if (std.mem.eql(u8, name, "notify") and target.result.os.tag != .linux) continue;
        const t = b.addTest(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("native/husk/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
    for ([_][]const u8{ "model", "markdown", "syntax", "sound", "pictures" }) |name| {
        const t = b.addTest(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("native/app/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "core", .module = core }},
        }) });
        if (std.mem.eql(u8, name, "sound") and target.result.os.tag == .macos) for ([_][]const u8{ "AudioToolbox", "CoreAudio", "CoreFoundation" }) |f| t.root_module.linkFramework(f, .{});
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
}
