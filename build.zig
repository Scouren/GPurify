const std = @import("std");
const gompute_build = @import("gompute");
const Build = std.Build;
const Import = Build.Module.Import;

/// One owner per row, in dependency order: a module imports only rows above it,
/// so the graph is a DAG by construction: `build` panics on a back edge.
/// `kernels`: the module root is also a Gompute kernel root, compiled for CUDA
/// and HIP; its files hold their own specs and `exportKernels` calls.
/// `shards`: how many processes its tests/<name>.zig suite is split over
/// (tests/test_runner.zig), more for a suite with more to run.
const Owner = struct { name: []const u8, deps: []const []const u8, kernels: bool = false, shards: u8 = 1 };
const owners = [_]Owner{
    .{ .name = "geom", .deps = &.{"gompute"}, .kernels = true },
    .{ .name = "ingest", .deps = &.{"geom"} },
    .{ .name = "check", .deps = &.{ "gompute", "geom", "ingest" }, .kernels = true, .shards = 2 },
    .{ .name = "extract", .deps = &.{ "gompute", "geom", "ingest", "check" }, .kernels = true, .shards = 3 },
    .{ .name = "gpurify", .deps = &.{ "geom", "ingest", "check", "extract" }, .shards = 8 },
};

pub fn build(b: *Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{}) orelse .debug;
    const gpu = b.option(bool, "gpu", "Compile the GPU device kernels (default true)") orelse true;
    const cuda_arch = b.option([]const u8, "cuda-arch", "CUDA arch (sm_75, ...), `auto` to probe the build machine, `none` to omit") orelse "auto";
    const hip_arch = b.option([]const u8, "hip-arch", "HIP arch (gfx1100, ...), `none` to omit") orelse "gfx1100";
    const gpu_tests = b.option(bool, "gpu-tests", "Run the CPU-vs-GPU differentials; fails without a CUDA/HIP driver") orelse false;
    const ngspice_tests = b.option(bool, "ngspice-tests", "Run the Liberty differential against ngspice; fails without ngspice on PATH") orelse false;
    const comparison_tests = b.option(bool, "comparison-tests", "Run the comparisons against KLayout, Netgen, Magic, FastCap, FastHenry, OpenROAD, Yosys and ngspice (nix develop .#comparison); a missing tool fails") orelse false;
    const foundry_root = b.option([]const u8, "foundry-root", "Where tests/foundry/fetch.sh checked out the foundry repositories tests/foundry/pdks.tsv pins (default $HOME/.cache/gpurify/foundry)") orelse
        b.pathJoin(&.{ b.graph.environ_map.get("HOME") orelse "/", ".cache/gpurify/foundry" });
    const update_goldens = b.option(bool, "update-goldens", "Write missing or changed tests/golden files, then fail so the change is reviewed") orelse false;
    const test_filters = b.option([]const []const u8, "test-filter", "Run only the suite tests whose names contain this (repeatable)") orelse &.{};
    const slow_tests = b.option(bool, "slow-tests", "Run the slow tier too: TESTING.md (on by default outside Debug)") orelse (optimize != .debug);
    const alloc_traces = b.option(bool, "alloc-traces", "Record a stack trace at every test allocation, to find a leak a test reports (default false)") orelse false;

    const gompute_dep = b.dependency("gompute", .{});
    var roots: std.ArrayList(gompute_build.KernelRoot) = .empty;
    for (owners, 0..) |o, i| if (o.kernels) roots.append(b.allocator, .{
        .name = o.name,
        .root = b.path(b.fmt("src/{s}/root.zig", .{o.name})),
        .imports = &deviceImports,
        .imports_ctx = @ptrFromInt(i + 1),
    }) catch @panic("OOM");
    device_gompute = gompute_dep;
    const kernels = gompute_build.addKernels(b, gompute_dep, .{
        .kernel_roots = roots.items,
        .target = target,
        .optimize = if (optimize == .debug) .fast else optimize,
        .cuda = if (gpu) gpuArch(cuda_arch) else .{ .enabled = false },
        .hip = if (gpu) gpuArch(hip_arch) else .{ .enabled = false },
    });

    // Suites find tests/, pdks/ and docs/ through this, from any cwd.
    const paths = b.addOptions();
    paths.addOption([]const u8, "root", b.pathResolve(&.{ b.root.root_dir.path orelse ".", b.root.sub_path }));
    paths.addOption(bool, "gpu_tests", gpu_tests);
    paths.addOption(bool, "slow_tests", slow_tests);
    paths.addOption(bool, "alloc_traces", alloc_traces);
    paths.addOption(bool, "ngspice_tests", ngspice_tests or comparison_tests);
    paths.addOption(bool, "comparison_tests", comparison_tests);
    paths.addOption([]const u8, "foundry_root", foundry_root);
    paths.addOption(bool, "update_goldens", update_goldens);
    const paths_import: Import = .{ .name = "paths", .module = paths.createModule() };
    // The one version: build.zig.zon's, embedded in the binary for
    // `--version` and every report header.
    const build_info = b.addOptions();
    build_info.addOption([]const u8, "version", @import("build.zig.zon").version);
    const build_info_import: Import = .{ .name = "build_info", .module = build_info.createModule() };

    var mods: std.StringArrayHashMapUnmanaged(*Build.Module) = .empty;
    kernels.gompute.optimize = null;
    mods.put(b.allocator, "gompute", kernels.gompute) catch @panic("OOM");
    for (owners) |o| {
        const m = b.addModule(o.name, .{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{o.name})),
            .target = target,
            // Inherited from each root, so `bench` builds them ReleaseFast.
            .link_libc = gpu, // Gompute dlopens the CUDA/HIP driver
        });
        for (o.deps) |d| m.addImport(d, mods.get(d) orelse
            std.debug.panic("module '{s}' imports '{s}', which is not above it in `owners`", .{ o.name, d }));
        // A kernel root's host side asks `has_cuda`/`has_hip` before naming a
        // raw kernel, which is a compile error in a build without artifacts.
        if (o.kernels) m.addImport("gompute_kernels", kernels.kernels);
        // The shipped decks live in pdks/ at the root, outside src/gpurify.
        if (std.mem.eql(u8, o.name, "gpurify")) for ([_][]const u8{ "sky130", "gf180mcu", "ihp_sg13g2", "asap7" }) |deck|
            m.addAnonymousImport(b.fmt("{s}.deck", .{deck}), .{ .root_source_file = b.path(b.fmt("pdks/{s}.deck", .{deck})) });
        mods.put(b.allocator, o.name, m) catch @panic("OOM");
    }

    // Every test binary's runner: Zig's own, its testing allocator recording
    // no stack traces. A Debug build otherwise unwinds the stack by DWARF at
    // each alloc and each free, which was most of the suites' run time; leaks
    // and writes after a free still fail the test. tests/geom.zig holds a
    // test that fails if a new Zig's runner no longer takes this edit.
    const runner_edit = b.addSystemCommand(&.{ "sed", if (alloc_traces) "" else "s/check_write_after_free = true,/& .stack_trace_frames = 0,/" });
    runner_edit.addFileArg(Build.LazyPath.zig_lib.path(b, "compiler/test_runner.zig"));
    const runner_dir = b.addWriteFiles();
    _ = runner_dir.addCopyFile(runner_edit.captureStdOut(.{}), "zig_test_runner.zig");
    const runner: Build.Step.Compile.TestRunner = .{ .path = runner_dir.addCopyFile(b.path("tests/test_runner.zig"), "test_runner.zig"), .mode = .server };

    // Generators and oracles for the suites; never shipped.
    const testgen = b.createModule(.{
        .root_source_file = b.path("tests/testgen.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "geom", .module = mods.get("geom").? },
            .{ .name = "ingest", .module = mods.get("ingest").? },
            .{ .name = "check", .module = mods.get("check").? },
        },
    });

    const exe = b.addExecutable(.{
        .name = "gpurify",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = gpu,
            .imports = &.{ .{ .name = "gpurify", .module = mods.get("gpurify").? }, .{ .name = "geom", .module = mods.get("geom").? }, build_info_import },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run gpurify").dependOn(&run_cmd.step);

    // `bench`: every GPU-capable kernel, CPU against GPU, ReleaseFast
    // whatever -Doptimize says (tools/bench.zig).
    const bench = b.addExecutable(.{ .name = "bench", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/bench.zig"),
        .target = target,
        .optimize = .fast,
        .link_libc = gpu,
        .imports = &.{
            .{ .name = "gompute", .module = kernels.gompute },
            .{ .name = "geom", .module = mods.get("geom").? },
            .{ .name = "check", .module = mods.get("check").? },
            .{ .name = "extract", .module = mods.get("extract").? },
            .{ .name = "gpurify", .module = mods.get("gpurify").? },
            .{ .name = "testgen", .module = testgen },
        },
    }) });
    b.step("bench", "Time every GPU-capable kernel on the CPU and the GPU").dependOn(&b.addRunArtifact(bench).step);
    addEndToEnd(b, target, gpu, comparison_tests, &mods, testgen);

    // `test-<owner>` runs the owner's unit tests and its tests/<owner>.zig
    // suite; `test` runs every one of them, the CLI's and testgen's.
    const test_all = b.step("test", "Run every suite");
    // The suite binaries alone, for a profiler or a per-test timing.
    const test_bins = b.step("test-bins", "Install the test binaries under <prefix>/test without running them");
    const test_dir: Build.Step.InstallArtifact.Options = .{ .dest_dir = .{ .override = .{ .custom = "test" } } };
    // `test-cli`: the CLI's unit tests, then the built binary end to end on
    // one corpus case against Rust's golden bytes (tests/golden.rs's job:
    // exit code, stdout, stderr).
    const test_cli = b.step("test-cli", "Run the CLI's tests and the binary against a golden");
    // The built binary, for the test that kills it part way (--checkpoint).
    const bin = b.addOptions();
    bin.addOptionPath("gpurify", exe.getEmittedBin());
    const bin_import: Import = .{ .name = "bin", .module = bin.createModule() };
    // The CLI's tests also read goldens and the reference page under the
    // root (`paths`) and draw synthetic layouts (`testgen`).
    const cli_bin = b.addTest(.{ .test_runner = runner, .name = "cli", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = gpu,
        .imports = &.{ .{ .name = "gpurify", .module = mods.get("gpurify").? }, .{ .name = "geom", .module = mods.get("geom").? }, .{ .name = "testgen", .module = testgen }, paths_import, build_info_import, bin_import },
    }) });
    const cli_tests = b.addRunArtifact(cli_bin);
    test_bins.dependOn(&b.addInstallArtifact(cli_bin, test_dir).step);
    cli_tests.has_side_effects = true; // reads tests/ and docs/ files the cache cannot see
    test_cli.dependOn(&cli_tests.step);
    const golden_path = b.pathResolve(&.{ b.root.root_dir.path orelse ".", b.root.sub_path, "tests/golden/drc/DRC_VALID_ZERO.all" });
    const golden = std.Io.Dir.cwd().readFileAlloc(b.graph.io, golden_path, b.allocator, .unlimited) catch @panic(golden_path);
    const stdout_at = (std.mem.indexOf(u8, golden, "--- stdout\n") orelse @panic("golden without stdout")) + "--- stdout\n".len;
    const stderr_at = std.mem.indexOf(u8, golden, "--- stderr\n") orelse @panic("golden without stderr");
    const e2e = b.addRunArtifact(exe);
    e2e.setCwd(b.path("."));
    e2e.addArgs(&.{ "all", "tests/fixtures/drc/DRC_VALID_ZERO.gds", "--deck", "tests/fixtures/params.deck", "--format", "json" });
    e2e.expectExitCode(std.fmt.parseInt(u8, golden["exit ".len..std.mem.indexOfScalar(u8, golden, '\n').?], 10) catch @panic("golden exit code"));
    e2e.expectStdOutEqual(golden[stdout_at..stderr_at]);
    e2e.expectStdErrEqual(golden[stderr_at + "--- stderr\n".len ..]);
    e2e.has_side_effects = true; // reads tests/ files the cache cannot see
    test_cli.dependOn(&e2e.step);
    test_all.dependOn(test_cli);
    test_all.dependOn(&b.addRunArtifact(b.addTest(.{ .test_runner = runner, .name = "testgen", .root_module = testgen })).step);
    for (owners) |o| {
        const step = b.step(b.fmt("test-{s}", .{o.name}), b.fmt("Run the {s} suites", .{o.name}));
        const units = b.addTest(.{ .test_runner = runner, .name = o.name, .root_module = mods.get(o.name).? });
        step.dependOn(&b.addRunArtifact(units).step);
        test_bins.dependOn(&b.addInstallArtifact(units, test_dir).step);
        const suite = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/{s}.zig", .{o.name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "testgen", .module = testgen }, paths_import },
        });
        suite.addImport(o.name, mods.get(o.name).?);
        for (o.deps) |d| suite.addImport(d, mods.get(d).?);
        // A suite reads tests/ data (goldens, fixtures) the cache cannot see.
        const suite_tests = b.addTest(.{ .test_runner = runner, .name = b.fmt("{s}-suite", .{o.name}), .root_module = suite, .filters = test_filters });
        test_bins.dependOn(&b.addInstallArtifact(suite_tests, test_dir).step);
        // Each shard is a run of its own, so the build runs them at once. A
        // filtered run is short and is one process (as `--fuzz` wants it).
        const shards = if (test_filters.len == 0) o.shards else 1;
        for (0..shards) |k| {
            const suite_run = b.addRunArtifact(suite_tests);
            suite_run.has_side_effects = true;
            if (shards != 1) {
                suite_run.setName(b.fmt("run test {s}-suite {d}/{d}", .{ o.name, k, shards }));
                suite_run.setEnvironmentVariable("GPURIFY_TEST_SHARD", b.fmt("{d}/{d}", .{ k, shards }));
            }
            step.dependOn(&suite_run.step);
        }
        // A layer a run left out stops its reader whatever the build mode:
        // tests/left_out.zig ends by that stop, which no test block can.
        if (std.mem.eql(u8, o.name, "ingest")) for ([_]std.lang.Optimize{ optimize, .fast }) |mode| {
            const left_out = b.addExecutable(.{ .name = b.fmt("left-out-{t}", .{mode}), .root_module = b.createModule(.{
                .root_source_file = b.path("tests/left_out.zig"),
                .target = target,
                .optimize = mode,
                .imports = &.{ .{ .name = "geom", .module = mods.get("geom").? }, .{ .name = "ingest", .module = mods.get("ingest").? } },
            }) });
            const kept = b.addRunArtifact(left_out);
            kept.addArg("kept");
            kept.expectExitCode(0);
            step.dependOn(&kept.step);
            for ([_][2][]const u8{ .{ "dropped", "mid" }, .{ "freed", "mid" }, .{ "dropped_edges", "rim" }, .{ "freed_edges", "rim" } }) |how| {
                const stops = b.addRunArtifact(left_out);
                stops.addArg(how[0]);
                stops.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
                stops.addCheck(.{ .expect_stderr_match = b.fmt("derived layer `{s}` is read, and this run left it out as one nothing would read", .{how[1]}) });
                step.dependOn(&stops.step);
            }
        };
        test_all.dependOn(step);
    }
}

/// The device compile of an owner's root sees its owner imports rebuilt for
/// the device target; the compile analyses only what the kernels reference.
var device_gompute: *Build.Dependency = undefined;

fn deviceImports(b: *Build, target: Build.ResolvedTarget, optimize: std.lang.Optimize, ctx: ?*anyopaque) []const Import {
    var made: [owners.len]?*Build.Module = @splat(null);
    const o = owners[@intFromPtr(ctx) - 1];
    const out = b.allocator.alloc(Import, o.deps.len) catch @panic("OOM");
    var n: usize = 0;
    for (o.deps) |d| if (!std.mem.eql(u8, d, "gompute")) {
        out[n] = .{ .name = d, .module = deviceModule(b, target, optimize, d, &made) };
        n += 1;
    };
    return out[0..n];
}

fn deviceModule(b: *Build, target: Build.ResolvedTarget, optimize: std.lang.Optimize, name: []const u8, made: *[owners.len]?*Build.Module) *Build.Module {
    const i = for (owners, 0..) |o, i| (if (std.mem.eql(u8, o.name, name)) break i) else unreachable;
    if (made[i]) |m| return m;
    const m = b.createModule(.{ .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{name})), .target = target, .optimize = optimize, .strip = true });
    made[i] = m;
    for (owners[i].deps) |d| m.addImport(d, if (std.mem.eql(u8, d, "gompute"))
        device_gompute.module("gompute_device")
    else
        deviceModule(b, target, optimize, d, made));
    return m;
}

fn gpuArch(arch: []const u8) gompute_build.CudaOptions {
    if (std.mem.eql(u8, arch, "none")) return .{ .enabled = false };
    if (std.mem.eql(u8, arch, "auto")) return .{};
    return .{ .gpu = .{ .name = arch } };
}

/// `synth` writes one synthetic layout with its deck, KLayout script and
/// injected list (tools/synth.zig); `bench-e2e` times the whole DRC over a
/// size sweep of them and checks every report (tools/bench_e2e/root.zig),
/// ReleaseFast whatever -Doptimize says. Both take arguments after `--`;
/// `-Dcomparison-tests=true` adds KLayout's runs to `bench-e2e`.
fn addEndToEnd(b: *Build, target: Build.ResolvedTarget, gpu: bool, comparison_tests: bool, mods: *const std.StringArrayHashMapUnmanaged(*Build.Module), testgen: *Build.Module) void {
    const tools = [_]struct { name: []const u8, root: []const u8, about: []const u8 }{
        .{ .name = "synth", .root = "tools/synth.zig", .about = "Write one synthetic layout, its deck and its injected violations (-- --seed n --shapes n --out dir)" },
        .{ .name = "bench-e2e", .root = "tools/bench_e2e/root.zig", .about = "Time end-to-end DRC over synthetic layouts of 10^4 shapes and up, checking every report" },
    };
    for (tools) |tool| {
        const exe = b.addExecutable(.{ .name = tool.name, .root_module = b.createModule(.{
            .root_source_file = b.path(tool.root),
            .target = target,
            .optimize = .fast,
            .link_libc = gpu,
            .imports = &.{
                .{ .name = "geom", .module = mods.get("geom").? },
                .{ .name = "ingest", .module = mods.get("ingest").? },
                .{ .name = "check", .module = mods.get("check").? },
                .{ .name = "gpurify", .module = mods.get("gpurify").? },
                .{ .name = "testgen", .module = testgen },
            },
        }) });
        const run = b.addRunArtifact(exe);
        if (std.mem.eql(u8, tool.name, "bench-e2e")) {
            run.addArg("--out");
            _ = run.addOutputDirectoryArg("bench-e2e");
            if (comparison_tests) run.addArg("--klayout");
        }
        run.addPassthruArgs();
        run.has_side_effects = true;
        b.step(tool.name, tool.about).dependOn(&run.step);
    }
}
