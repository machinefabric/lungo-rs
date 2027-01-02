//! Builds, checks and measures the benchmark programs: see `README.md` beside the workspace.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::{Read, Write as _};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

const USAGE: &str = "usage: bench-harness all|build|check|measure [--out DIR] [--rounds N] [--extra-rounds N] [--cpu N] [--set runtime|routes] [--minutes N] [--core-percent N] [--only PROGRAM,...]";

struct Options {
    out: PathBuf,
    rounds: usize,
    extra_rounds: usize,
    cpu: usize,
    /// How long the measuring may take: a round that would not fit is not begun.
    minutes: f64,
    core_percent: f64,
    /// Whether the set is `routes`, and not `runtime`.
    routes: bool,
    only: Option<Vec<String>>,
}

struct Program {
    name: String,
    size: u64,
    allocator: bool,
}

/// One way a program is built: its name in the results, and the command before the size.
struct Side {
    name: &'static str,
    command: fn(&Built, &str) -> Vec<PathBuf>,
    /// Whether it is one of the main table's, or measured in the extra rounds only.
    main: bool,
    /// Whether it is measured on the allocation programs alone.
    allocator: bool,
}

const SIDES: &[Side] = &[
    Side { name: "native", command: |b, p| vec![b.get("lake").join(p)], main: true, allocator: false },
    Side {
        name: "lungo-rust",
        command: |b, p| vec![b.get("tree"), "rust".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side { name: "lungo-c", command: |b, p| vec![b.get("tree"), "c".into(), p.into()], main: true, allocator: false },
    Side {
        name: "released-rust",
        command: |b, p| vec![b.get("released"), "rust".into(), p.into()],
        main: false,
        allocator: false,
    },
    Side {
        name: "released-c",
        command: |b, p| vec![b.get("released"), "c".into(), p.into()],
        main: false,
        allocator: false,
    },
    Side { name: "native-malloc", command: |b, p| vec![b.get("native-malloc").join(p)], main: false, allocator: true },
    Side {
        name: "lungo-rust-mimalloc",
        command: |b, p| vec![b.get("mimalloc"), "rust".into(), p.into()],
        main: false,
        allocator: true,
    },
    Side {
        name: "lungo-c-mimalloc",
        command: |b, p| vec![b.get("mimalloc"), "c".into(), p.into()],
        main: false,
        allocator: true,
    },
];

/// The sides of `--set routes`: lungo beside other ways to a program one can prove things of, and
/// beside Rust as one writes it otherwise.
const ROUTES: &[Side] = &[
    Side { name: "native", command: |b, p| vec![b.get("lake").join(p)], main: true, allocator: false },
    Side {
        name: "lungo-rust",
        command: |b, p| vec![b.get("tree"), "rust".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side {
        name: "lungo-c",
        command: |b, p| vec![b.get("tree"), "c".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side {
        name: "rust-aeneas",
        command: |b, p| vec![b.get("rust"), "aeneas".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side {
        name: "rust-idiomatic",
        command: |b, p| vec![b.get("rust"), "idiomatic".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side { name: "ocaml", command: |b, p| vec![b.get("ocaml"), p.into()], main: true, allocator: false },
    Side {
        name: "dafny",
        command: |b, p| vec!["dotnet".into(), b.get("dafny"), p.into()],
        main: true,
        allocator: false,
    },
    Side {
        name: "rust-aeneas-mimalloc",
        command: |b, p| vec![b.get("rust-mimalloc"), "aeneas".into(), p.into()],
        main: false,
        allocator: true,
    },
    Side {
        name: "rust-idiomatic-mimalloc",
        command: |b, p| vec![b.get("rust-mimalloc"), "idiomatic".into(), p.into()],
        main: false,
        allocator: true,
    },
    Side {
        name: "dafny-bounded",
        command: |b, p| vec!["dotnet".into(), b.get("dafny"), format!("{p}_bounded").into()],
        main: false,
        allocator: false,
    },
];

/// The programs written in Lean alone, to measure lungo beside native Lean.
const LEAN_ONLY: [&str; 7] = ["matmul", "loopstate", "hashmap", "sieve", "interp", "churn", "kept"];

/// Whether a side has a program: `routes/README.md` says why one does not.
fn has(side: &str, program: &str) -> bool {
    match side {
        "native" | "lungo-rust" | "lungo-c" => true,
        _ if LEAN_ONLY.contains(&program) => false,
        "rust-aeneas" | "rust-aeneas-mimalloc" => program != "nat_big",
        "rust-idiomatic" | "rust-idiomatic-mimalloc" => {
            ["rbmap", "qsort", "array_shared", "nat_big", "strings", "bytearray", "json"].contains(&program)
        }
        "dafny" => program != "nbody",
        "dafny-bounded" => program == "nat_small",
        _ => true,
    }
}

/// What was built, by name.
struct Built(BTreeMap<&'static str, PathBuf>);

impl Built {
    fn get(&self, name: &str) -> PathBuf {
        self.0.get(name).unwrap_or_else(|| panic!("{name} is not built for this set")).clone()
    }
}

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).parent().expect("the harness is in the benchmarks' workspace").to_owned()
}

fn main() {
    let mut args = std::env::args().skip(1);
    let command = args.next().unwrap_or_else(|| fail(USAGE));
    let mut options = Options {
        out: root().join("target/results"),
        rounds: 11,
        extra_rounds: 5,
        cpu: 2,
        minutes: f64::INFINITY,
        core_percent: CORE_PERCENT,
        routes: false,
        only: None,
    };
    while let Some(flag) = args.next() {
        let value = args.next().unwrap_or_else(|| fail(&format!("{flag} needs a value\n{USAGE}")));
        let number = || value.parse().unwrap_or_else(|_| fail(&format!("{flag}: {value:?} is not a number")));
        match flag.as_str() {
            "--out" => options.out = value.into(),
            "--rounds" => options.rounds = number(),
            "--extra-rounds" => options.extra_rounds = number(),
            "--cpu" => options.cpu = number(),
            "--set" => {
                options.routes = match value.as_str() {
                    "runtime" => false,
                    "routes" => true,
                    _ => fail(&format!("--set is runtime or routes, and not {value:?}")),
                }
            }
            "--minutes" => {
                options.minutes =
                    value.parse().unwrap_or_else(|_| fail(&format!("--minutes: {value:?} is not a number")))
            }
            "--core-percent" => {
                options.core_percent =
                    value.parse().unwrap_or_else(|_| fail(&format!("--core-percent: {value:?} is not a number")))
            }
            "--only" => options.only = Some(value.split(',').map(str::to_owned).collect()),
            _ => fail(&format!("unknown option {flag}\n{USAGE}")),
        }
    }
    let programs = programs(&options);
    let built = build(&programs, options.routes);
    match command.as_str() {
        "build" => {}
        "check" => check(&built, &programs, &options),
        "measure" => measure(&built, &programs, &options),
        "all" => {
            check(&built, &programs, &options);
            measure(&built, &programs, &options);
        }
        _ => fail(USAGE),
    }
}

fn fail(message: &str) -> ! {
    eprintln!("{message}");
    std::process::exit(2)
}

fn programs(options: &Options) -> Vec<Program> {
    let table: toml::Table = read(&root().join("programs.toml")).parse().expect("programs.toml is valid TOML");
    let lakefile: toml::Table = read(&root().join("lean/lakefile.toml")).parse().expect("the lakefile is valid TOML");
    let mut programs = Vec::new();
    for exe in lakefile["lean_exe"].as_array().expect("the lakefile declares executables") {
        let name = exe["name"].as_str().expect("an executable has a name").to_owned();
        let entry = table.get(&name).unwrap_or_else(|| fail(&format!("programs.toml gives no size for {name}")));
        let size = if options.routes { entry.get("routes").unwrap_or(&entry["size"]) } else { &entry["size"] };
        let size = size.as_integer().expect("`size` and `routes` are numbers") as u64;
        let allocator = entry.get("allocator").is_some_and(|a| a.as_bool().expect("`allocator` is a boolean"));
        programs.push(Program { name, size, allocator });
    }
    if let Some(only) = &options.only {
        for name in only {
            if !programs.iter().any(|p| &p.name == name) {
                fail(&format!("no program is called {name:?}"));
            }
        }
        programs.retain(|p| only.contains(&p.name));
    }
    programs
}

fn read(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap_or_else(|e| fail(&format!("cannot read {}: {e}", path.display())))
}

/// The bin directory of the Lean release the Lake project pins, as elan installs it.
fn lean_bin() -> PathBuf {
    let pin = read(&root().join("lean/lean-toolchain")).trim().replace('/', "--").replace(':', "---");
    let home = std::env::var_os("ELAN_HOME").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_else(|| fail("neither ELAN_HOME nor HOME is set")))
            .join(".elan")
    });
    let bin = home.join("toolchains").join(&pin).join("bin");
    if !bin.join("lake").is_file() {
        fail(&format!("the Lean release {pin} is not installed: {} has no lake", bin.display()));
    }
    bin
}

fn build(programs: &[Program], routes: bool) -> Built {
    let root = root();
    let bin = lean_bin();
    must(Command::new(bin.join("lake")).arg("build").current_dir(root.join("lean")));
    let mut built = BTreeMap::from([
        ("lake", root.join("lean/.lake/build/bin")),
        ("tree", cargo_build(&root.join("Cargo.toml"), "bench-programs", &[])),
    ]);
    if routes {
        built.insert("rust", cargo_build(&root.join("Cargo.toml"), "bench-rust", &[]));
        let mimalloc = cargo_build(&root.join("Cargo.toml"), "bench-rust", &["--features", "mimalloc"]);
        built.insert("rust-mimalloc", mimalloc);
        let out = root.join("target/routes");
        std::fs::create_dir_all(&out).expect("a writable build directory");
        // The compiler writes beside its source.
        let source = out.join("bench.ml");
        std::fs::copy(root.join("routes/ocaml/bench.ml"), &source).expect("a writable build directory");
        let ocaml = out.join("bench-ocaml");
        must(Command::new("ocamlopt").args(["-I", "+zarith", "zarith.cmxa"]).arg(&source).arg("-o").arg(&ocaml));
        built.insert("ocaml", ocaml);
        let dafny = out.join("bench-dafny");
        must(
            Command::new("dafny")
                // Without a compiler server, which would outlive the build and keep what it inherits.
                .env("UseSharedCompilation", "false")
                .env("MSBUILDDISABLENODEREUSE", "1")
                .env("DOTNET_CLI_USE_MSBUILD_SERVER", "0")
                .args(["build", "--target", "cs", "--output"])
                .arg(&dafny)
                .arg(root.join("routes/dafny/Bench.dfy")),
        );
        built.insert("dafny", dafny.with_extension("dll"));
        return Built(built);
    }
    let native_malloc = root.join("lean/.lake/build/system-allocator");
    std::fs::create_dir_all(&native_malloc).expect("a writable build directory");
    let ir = root.join("lean/.lake/build/ir/Bench");
    let lakefile: toml::Table = read(&root.join("lean/lakefile.toml")).parse().expect("the lakefile is valid TOML");
    for exe in lakefile["lean_exe"].as_array().expect("the lakefile declares executables") {
        let name = exe["name"].as_str().expect("an executable has a name");
        if !programs.iter().any(|p| p.name == name && p.allocator) {
            continue;
        }
        let module = exe["root"].as_str().expect("an executable has a root").trim_start_matches("Bench.");
        must(
            Command::new(bin.join("leanc"))
                .args(["-O3", "-DNDEBUG", "-o"])
                .arg(native_malloc.join(name))
                .args([module, "Arg", "Redblack"].map(|m| ir.join(format!("{m}.c"))))
                .arg(root.join("native/system-allocator.c")),
        );
    }
    built.insert("native-malloc", native_malloc);
    built.insert("released", cargo_build(&root.join("released/Cargo.toml"), "bench-programs-released", &[]));
    built.insert("mimalloc", cargo_build(&root.join("Cargo.toml"), "bench-programs", &["--features", "mimalloc"]));
    built.insert("boundary", cargo_build(&root.join("Cargo.toml"), "bench-boundary", &[]));
    Built(built)
}

/// Runs a build step, and shows all it said where it fails: some tools write errors to one stream,
/// some to the other.
fn must(command: &mut Command) {
    let output = command.output().unwrap_or_else(|e| fail(&format!("cannot run {command:?}: {e}")));
    if !output.status.success() {
        let (out, err) = (String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
        fail(&format!("{out}{err}{command:?} failed: {}", output.status));
    }
}

/// Builds `package` at release settings and answers a copy of its executable named for its features.
fn cargo_build(manifest: &Path, package: &str, features: &[&str]) -> PathBuf {
    let cargo = std::env::var_os("CARGO").unwrap_or_else(|| "cargo".into());
    let output = Command::new(cargo)
        .args(["build", "--release", "--message-format=json-render-diagnostics", "-p", package, "--manifest-path"])
        .arg(manifest)
        .args(features)
        .stderr(Stdio::inherit())
        .output()
        .unwrap_or_else(|e| fail(&format!("cannot run cargo: {e}")));
    if !output.status.success() {
        fail(&format!("building {package} {features:?} failed"));
    }
    let executable = String::from_utf8_lossy(&output.stdout)
        .lines()
        .filter_map(|line| serde_json::from_str::<Value>(line).ok())
        .filter(|m| m["target"]["name"] == package)
        .find_map(|m| m["executable"].as_str().map(PathBuf::from))
        .unwrap_or_else(|| fail(&format!("cargo named no executable of {package}")));
    let copy = executable
        .with_file_name(format!("measured-{package}{}", features.last().map(|f| format!("-{f}")).unwrap_or_default()));
    std::fs::copy(&executable, &copy).expect("a writable target directory");
    copy
}

/// The stack every measured process may use, in bytes.
const STACK: libc::rlim_t = 4 << 30;

struct Run {
    seconds: f64,
    cpu_seconds: f64,
    user_seconds: f64,
    peak_kib: i64,
    mhz: f64,
    celsius: f64,
    output: Vec<u8>,
}

/// Runs a command on the processor `cpu` alone, and fails if it does.
fn run(command: &[PathBuf], size: u64, cpu: usize) -> Run {
    let mut child = Command::new(&command[0]);
    child.args(&command[1..]).arg(size.to_string()).stdout(Stdio::piped()).stderr(Stdio::inherit());
    // SAFETY: sched_setaffinity is a plain system call on a set of this frame.
    unsafe {
        child.pre_exec(move || {
            let mut set: libc::cpu_set_t = std::mem::zeroed();
            libc::CPU_SET(cpu, &mut set);
            if libc::sched_setaffinity(0, size_of::<libc::cpu_set_t>(), &set) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            // Programs that build long lists by recursion need more than the usual 8 MiB in some
            // languages; every side gets the same, as far as the machine allows.
            let mut stack: libc::rlimit = std::mem::zeroed();
            if libc::getrlimit(libc::RLIMIT_STACK, &mut stack) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            stack.rlim_cur = stack.rlim_max.min(STACK);
            if libc::setrlimit(libc::RLIMIT_STACK, &stack) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let done = AtomicBool::new(false);
    std::thread::scope(|scope| {
        let sampler = scope.spawn(|| {
            let (mut mhz, mut samples, mut celsius) = (0.0, 0u32, 0.0f64);
            while !done.load(Ordering::Relaxed) {
                std::thread::park_timeout(Duration::from_millis(100));
                if done.load(Ordering::Relaxed) && samples > 0 {
                    break;
                }
                mhz += frequency(cpu);
                samples += 1;
                celsius = celsius.max(temperature());
            }
            (mhz / samples.max(1) as f64, celsius)
        });
        let start = Instant::now();
        #[allow(clippy::zombie_processes)] // wait4 below reaps it, for its resource usage
        let mut child = child.spawn().unwrap_or_else(|e| fail(&format!("cannot run {command:?}: {e}")));
        let mut output = Vec::new();
        child.stdout.take().expect("piped").read_to_end(&mut output).expect("a readable pipe");
        let (mut status, mut usage) = (0, unsafe { std::mem::zeroed::<libc::rusage>() });
        // SAFETY: the child is this process's own and is waited for once.
        let pid = unsafe { libc::wait4(child.id() as i32, &mut status, 0, &mut usage) };
        let seconds = start.elapsed().as_secs_f64();
        assert_eq!(pid, child.id() as i32, "wait4: {}", std::io::Error::last_os_error());
        done.store(true, Ordering::Relaxed);
        sampler.thread().unpark();
        let (mhz, celsius) = sampler.join().expect("the sampler does not panic");
        let status = std::process::ExitStatus::from_raw(status);
        if !status.success() {
            fail(&format!("{command:?} {size} failed: {status}"));
        }
        let time = |t: libc::timeval| t.tv_sec as f64 + t.tv_usec as f64 / 1e6;
        Run {
            seconds,
            cpu_seconds: time(usage.ru_utime) + time(usage.ru_stime),
            user_seconds: time(usage.ru_utime),
            peak_kib: usage.ru_maxrss,
            mhz,
            celsius,
            output,
        }
    })
}

fn sys(path: &str) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_owned())
}

fn frequency(cpu: usize) -> f64 {
    sys(&format!("/sys/devices/system/cpu/cpu{cpu}/cpufreq/scaling_cur_freq"))
        .and_then(|s| s.parse::<f64>().ok())
        .map_or(f64::NAN, |khz| khz / 1000.0)
}

/// The hottest reading of the processor's own sensors, in degrees Celsius.
fn temperature() -> f64 {
    let mut hottest = f64::NAN;
    for monitor in std::fs::read_dir("/sys/class/hwmon").into_iter().flatten().flatten() {
        if !matches!(sys(&monitor.path().join("name").to_string_lossy()).as_deref(), Some("coretemp" | "k10temp")) {
            continue;
        }
        for file in std::fs::read_dir(monitor.path()).into_iter().flatten().flatten() {
            let name = file.file_name().to_string_lossy().into_owned();
            if name.starts_with("temp") && name.ends_with("_input") {
                if let Some(t) = sys(&file.path().to_string_lossy()).and_then(|s| s.parse::<f64>().ok()) {
                    hottest = hottest.max(t / 1000.0);
                }
            }
        }
    }
    hottest
}

/// The share of one processor above which another process at work keeps a round from being quiet.
const DISTURBANCE: f64 = 0.05;

/// The share of the measured core's time, on either of its threads, above which something else
/// is said to have run there, unless `--core-percent` says another: below it are the timer and
/// what the kernel does for any process.
const CORE_PERCENT: f64 = 3.0;

/// The clock has fallen where a run's is below this part of the median of that program's runs on
/// that side.
const CLOCK_KEPT: f64 = 0.95;

/// The threads of the core `cpu` belongs to, itself first.
fn core(cpu: usize) -> Vec<usize> {
    let path = format!("/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list");
    let list = read(Path::new(&path));
    let mut threads = vec![cpu];
    for part in list.trim().split(',') {
        let (first, last) = part.split_once('-').unwrap_or((part, part));
        let number = |s: &str| s.parse::<usize>().expect("the kernel lists processors by number");
        threads.extend((number(first)..=number(last)).filter(|t| *t != cpu));
    }
    threads
}

/// The seconds a processor has been at work so far: for programs, and in the kernel.
fn busy_seconds(cpu: usize) -> [f64; 2] {
    let stat = read(Path::new("/proc/stat"));
    let line = stat.lines().find_map(|l| l.strip_prefix(&format!("cpu{cpu} "))).expect("the processor is there");
    // user, nice, system, then idle and iowait left out, irq, softirq, steal.
    let ticks: Vec<u64> = line.split_whitespace().map(|n| n.parse().expect("a number of ticks")).collect();
    // SAFETY: sysconf reads a constant of the system.
    let per_second = unsafe { libc::sysconf(libc::_SC_CLK_TCK) } as f64;
    [ticks[0] + ticks[1], ticks[2] + ticks[5] + ticks[6] + ticks[7]].map(|t| t as f64 / per_second)
}

/// What programs and the kernel took of each thread of the core since `before`, in shares of
/// `took` seconds, the measured runs' `own` seconds left out.
fn others_on_core(threads: &[usize], before: &[[f64; 2]], own: [f64; 2], took: f64) -> Vec<[f64; 2]> {
    threads
        .iter()
        .zip(before)
        .enumerate()
        .map(|(i, (thread, before))| {
            let now = busy_seconds(*thread);
            std::array::from_fn(|k| (now[k] - before[k] - if i == 0 { own[k] } else { 0.0 }) / took)
        })
        .collect()
}

/// How often a run that did not meet the rules is made again at once.
const REPEATS: usize = 3;

/// Keeps this process itself off the measured core.
fn leave(threads: &[usize]) {
    // SAFETY: plain system calls on a set of this frame.
    unsafe {
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        let size = size_of::<libc::cpu_set_t>();
        if libc::sched_getaffinity(0, size, &mut set) != 0 {
            fail(&format!("cannot read this process's processors: {}", std::io::Error::last_os_error()));
        }
        for thread in threads {
            libc::CPU_CLR(*thread, &mut set);
        }
        if libc::sched_setaffinity(0, size, &set) != 0 {
            fail(&format!("cannot leave processors {threads:?}: {}", std::io::Error::last_os_error()));
        }
    }
}

/// What every process on the machine has used of a processor so far, by process id and start
/// time; this process left out.
struct Usage {
    at: Instant,
    processes: BTreeMap<(u32, u64), Used>,
}

struct Used {
    name: String,
    /// Clock ticks of the process itself.
    own: u64,
    /// Clock ticks of its children that ended, over their whole lives.
    ended_children: u64,
}

fn usage() -> Usage {
    let mut processes = BTreeMap::new();
    for entry in std::fs::read_dir("/proc").expect("Linux has /proc").flatten() {
        let Some(pid) = entry.file_name().to_str().and_then(|n| n.parse::<u32>().ok()) else { continue };
        if pid == std::process::id() {
            continue;
        }
        // A process that ended since the folder was listed has nothing to read.
        let Ok(stat) = std::fs::read_to_string(entry.path().join("stat")) else { continue };
        let (Some(open), Some(close)) = (stat.find('('), stat.rfind(')')) else { continue };
        let fields: Vec<&str> = stat[close + 1..].split_whitespace().collect();
        let field = |i: usize| fields[i].parse::<u64>().unwrap_or(0);
        // Fields 14 to 17 of proc(5): user and system time, and the same of reaped children.
        let used = Used {
            name: stat[open + 1..close].to_owned(),
            own: field(11) + field(12),
            ended_children: field(13) + field(14),
        };
        processes.insert((pid, field(19)), used);
    }
    Usage { at: Instant::now(), processes }
}

/// The processes that used a processor since `before`, with the share of one they used, the
/// busiest first; those that ended since are one entry together.
fn others_since(before: &Usage) -> Vec<(String, u32, f64)> {
    let now = usage();
    // SAFETY: sysconf reads a constant of the system.
    let per_second = unsafe { libc::sysconf(libc::_SC_CLK_TCK) } as f64;
    let elapsed = now.at.duration_since(before.at).as_secs_f64();
    let share = |ticks: u64| ticks as f64 / per_second / elapsed;
    let mut others = Vec::new();
    let mut ended = 0;
    for (key, used) in &now.processes {
        let (own, children) = before.processes.get(key).map_or((0, 0), |e| (e.own, e.ended_children));
        others.push((used.name.clone(), key.0, share(used.own.saturating_sub(own))));
        ended += used.ended_children.saturating_sub(children);
    }
    // Who reaps a process is charged for its whole life: what it had used before is taken off.
    let earlier: u64 = before
        .processes
        .iter()
        .filter(|(k, _)| !now.processes.contains_key(k))
        .map(|(_, e)| e.own + e.ended_children)
        .sum();
    others.push(("processes that ended".to_owned(), 0, share(ended.saturating_sub(earlier))));
    others.sort_by(|a, b| b.2.total_cmp(&a.2));
    others
}

/// The sides a program is run on: of the set `runtime` all of them, or in the main rounds only the
/// main table's.
fn sides(program: &Program, routes: bool, extra: bool) -> impl Iterator<Item = &'static Side> + '_ {
    let set = if routes { ROUTES } else { SIDES };
    set.iter()
        .filter(move |s| s.main || (extra && (!s.allocator || program.allocator)))
        .filter(move |s| !routes || has(s.name, &program.name))
}

/// Every side of every program prints what Lean's own build prints.
fn check(built: &Built, programs: &[Program], options: &Options) {
    let mut differing = 0;
    for program in programs {
        let expected = run(&(SIDES[0].command)(built, &program.name), program.size, options.cpu).output;
        for side in sides(program, options.routes, true).skip(1) {
            let output = run(&(side.command)(built, &program.name), program.size, options.cpu).output;
            if output != expected {
                differing += 1;
                eprintln!(
                    "{} {}: {} printed\n{}where native Lean printed\n{}",
                    program.name,
                    program.size,
                    side.name,
                    String::from_utf8_lossy(&output),
                    String::from_utf8_lossy(&expected)
                );
            }
        }
        println!("{} {}: {}", program.name, program.size, String::from_utf8_lossy(&expected).trim_end());
    }
    if options.only.is_none() && !options.routes {
        // It fails by itself where the two runtimes answer differently.
        run(&[built.get("boundary")], 1, options.cpu);
        println!("boundary: both runtimes answered alike");
    }
    if differing > 0 {
        fail(&format!("{differing} outputs differ from native Lean's"));
    }
    println!("every side printed what native Lean printed");
}

fn measure(built: &Built, programs: &[Program], options: &Options) {
    let on_battery = std::fs::read_dir("/sys/class/power_supply").into_iter().flatten().flatten().any(|supply| {
        let path = supply.path();
        sys(&path.join("type").to_string_lossy()).as_deref() == Some("Battery")
            && sys(&path.join("status").to_string_lossy()).as_deref() == Some("Discharging")
    });
    if on_battery {
        fail("this machine runs on its battery: its processor's speed is not its own");
    }
    std::fs::create_dir_all(&options.out)
        .unwrap_or_else(|e| fail(&format!("cannot make {}: {e}", options.out.display())));
    let write = |name: &str, text: &str| {
        std::fs::write(options.out.join(name), text).unwrap_or_else(|e| fail(&format!("cannot write {name}: {e}")))
    };
    write("environment.json", &serde_json::to_string_pretty(&environment(options)).expect("JSON"));
    // The lock is not committed, since it names the version of the lungo beside it.
    write("Cargo.lock", &read(&root().join("Cargo.lock")));
    let mut raw = std::fs::File::create(options.out.join("runs.jsonl")).expect("a writable results directory");
    let mut results: BTreeMap<(String, &str), Vec<(f64, i64)>> = BTreeMap::new();
    let mut expected: BTreeMap<&str, Vec<u8>> = BTreeMap::new();
    let mut calls = std::fs::File::create(options.out.join("boundary.jsonl")).expect("a writable results directory");
    let mut boundary: Vec<(String, Vec<f64>, Vec<f64>)> = Vec::new();
    let mut rounds = std::fs::File::create(options.out.join("rounds.jsonl")).expect("a writable results directory");
    let threads = core(options.cpu);
    leave(&threads);
    let mut seen: BTreeMap<(String, &str), Vec<f64>> = BTreeMap::new();
    let mut all_clocks: Vec<f64> = Vec::new();
    let begun = Instant::now();
    let (mut round, mut attempt, mut longest) = (0, 0, 0.0f64);
    while round < options.rounds {
        if begun.elapsed().as_secs_f64() + longest > options.minutes * 60.0 {
            eprintln!("the time given is up after {round} of {} rounds", options.rounds);
            break;
        }
        attempt += 1;
        let core_before: Vec<[f64; 2]> = threads.iter().map(|t| busy_seconds(*t)).collect();
        let (mut own_seconds, mut clocks) = ([0.0; 2], Vec::new());
        let before = usage();
        let state = json!({
            "loadavg": sys("/proc/loadavg"), "mhz": frequency(options.cpu), "celsius": temperature(),
            "at": unix_seconds(),
        });
        let (mut lines, mut kept_runs, mut kept_calls) = (Vec::new(), Vec::new(), String::new());
        for program in programs {
            // Each round starts with another side, so that none always follows the same one.
            let mut order: Vec<&Side> = sides(program, options.routes, round < options.extra_rounds).collect();
            let first = round % order.len();
            order.rotate_left(first);
            for side in order {
                let key = (program.name.clone(), side.name);
                // Measured, whether or not a run of it will count: the tables say so where none does.
                results.entry(key.clone()).or_default();
                for repeat in 0..=REPEATS {
                    let core_before: Vec<[f64; 2]> = threads.iter().map(|t| busy_seconds(*t)).collect();
                    let run = run(&(side.command)(built, &program.name), program.size, options.cpu);
                    let on_core = others_on_core(
                        &threads,
                        &core_before,
                        [run.user_seconds, run.cpu_seconds - run.user_seconds],
                        run.seconds,
                    );
                    if *expected.entry(&program.name).or_insert_with(|| run.output.clone()) != run.output {
                        fail(&format!(
                            "{} on {} printed something else than the runs before it",
                            program.name, side.name
                        ));
                    }
                    own_seconds[0] += run.user_seconds;
                    own_seconds[1] += run.cpu_seconds - run.user_seconds;
                    // A shorter run is a few ticks and one reading of the clock: neither tells.
                    let tells = run.seconds >= 0.5;
                    let core_alone = !tells || on_core.iter().all(|s| s[0] + s[1] <= options.core_percent / 100.0);
                    let clocks_of_side = seen.entry(key.clone()).or_default();
                    // Until a side has runs of its own to compare with, every run before it serves.
                    let usual = if clocks_of_side.len() >= 2 { &*clocks_of_side } else { &all_clocks };
                    let clock_held = !tells || usual.is_empty() || run.mhz >= median(&mut usual.clone()) * CLOCK_KEPT;
                    if tells {
                        clocks.push(run.mhz);
                        all_clocks.push(run.mhz);
                        clocks_of_side.push(run.mhz);
                    }
                    let met = core_alone && clock_held;
                    lines.push(json!({
                        "round": round, "attempt": attempt, "repeat": repeat, "program": program.name,
                        "size": program.size, "side": side.name, "seconds": run.seconds,
                        "cpu_seconds": run.cpu_seconds, "peak_kib": run.peak_kib, "mhz": run.mhz,
                        "celsius": run.celsius, "loadavg": sys("/proc/loadavg"),
                        "others_on_core_programs_kernel": on_core, "core_alone": core_alone,
                        "clock_held": clock_held, "kept": met,
                        "output": String::from_utf8_lossy(&run.output).trim_end(),
                    }));
                    if met {
                        kept_runs.push((key, (run.seconds, run.peak_kib)));
                        break;
                    }
                }
            }
        }
        if options.only.is_none() && !options.routes {
            let run = run(&[built.get("boundary")], 1, options.cpu);
            own_seconds[0] += run.user_seconds;
            own_seconds[1] += run.cpu_seconds - run.user_seconds;
            kept_calls = String::from_utf8(run.output).expect("JSON is UTF-8");
        }
        let others = others_since(&before);
        let took = before.at.elapsed().as_secs_f64();
        let on_core = others_on_core(&threads, &core_before, own_seconds, took);
        let core_alone = on_core.iter().all(|share| share[0] + share[1] <= options.core_percent / 100.0);
        let lowest = clocks.iter().copied().fold(f64::INFINITY, f64::min);
        let clock = if clocks.is_empty() { f64::NAN } else { median(&mut clocks) };
        let quiet = others.first().is_none_or(|busiest| busiest.2 <= DISTURBANCE);
        let repeated = lines.iter().filter(|l| l["kept"] == false).count();
        longest = longest.max(took);
        let busiest: Vec<Value> = others
            .iter()
            .take(5)
            .map(|(name, pid, share)| json!({"process": name, "pid": pid, "share_of_a_processor": share}))
            .collect();
        writeln!(
            rounds,
            "{}",
            json!({
                "round": round, "attempt": attempt, "quiet": quiet, "core_alone": core_alone, "runs_not_kept": repeated, "seconds": took,
                "core": threads, "others_on_core_programs_kernel": on_core, "core_percent": options.core_percent, "clock_mhz": clock, "lowest_clock_mhz": lowest, "before": state,
                "others": busiest, "others_together": others.iter().map(|o| o.2).sum::<f64>(),
            })
        )
        .expect("a writable results file");
        for line in lines {
            writeln!(raw, "{line}").expect("a writable results file");
        }
        for (key, run) in kept_runs {
            results.entry(key).or_default().push(run);
        }
        if options.only.is_none() && !options.routes {
            calls.write_all(kept_calls.as_bytes()).expect("a writable results file");
            for (i, line) in kept_calls.lines().enumerate() {
                let line: Value = serde_json::from_str(line).expect("the boundary program prints JSON");
                let number = |key: &str| line[key][0].as_f64().expect("a repetition's nanoseconds");
                if round == 0 {
                    boundary.push((line["what"].as_str().expect("a name").to_owned(), Vec::new(), Vec::new()));
                }
                boundary[i].1.push(number("lungo_ns"));
                boundary[i].2.push(number("native_ns"));
            }
        }
        eprintln!(
            "round {} of {} done, {repeated} runs not kept, others together {:.2} of a processor",
            round + 1,
            options.rounds,
            others.iter().map(|o| o.2).sum::<f64>()
        );
        round += 1;
    }
    if round == 0 {
        fail("no round was kept: rounds.jsonl says why");
    }
    let mut tables = tables(programs, &results);
    if !boundary.is_empty() {
        tables.push_str("## One call across the boundary\n\nNanoseconds: median (least to most).\n\n");
        tables.push_str("| Call | lungo's runtime | Lean's runtime |\n|---|---|---|\n");
        for (what, mut lungo, mut native) in boundary {
            let cell = |v: &mut Vec<f64>| {
                let middle = median(v);
                format!("{middle:.1} ({:.1} to {:.1})", v[0], v[v.len() - 1])
            };
            writeln!(tables, "| {what} | {} | {} |", cell(&mut lungo), cell(&mut native)).unwrap();
        }
    }
    write("tables.md", &tables);
    println!("{tables}");
}

fn median(values: &mut [f64]) -> f64 {
    values.sort_by(f64::total_cmp);
    let half = values.len() / 2;
    if values.len() % 2 == 1 { values[half] } else { (values[half - 1] + values[half]) / 2.0 }
}

fn tables(programs: &[Program], results: &BTreeMap<(String, &str), Vec<(f64, i64)>>) -> String {
    let mut text = String::new();
    // A title, the sides, and the programs it has a row for.
    type Group = (&'static str, &'static [&'static str], fn(&Program) -> bool);
    let groups: [Group; 6] = [
        ("Native Lean and lungo", &["native", "lungo-rust", "lungo-c"], |_| true),
        (
            "lungo and other routes",
            &["native", "lungo-rust", "rust-aeneas", "rust-idiomatic", "ocaml", "dafny"],
            |_| true,
        ),
        (
            "Rust on Lean's allocator",
            &["native", "rust-aeneas", "rust-aeneas-mimalloc", "rust-idiomatic", "rust-idiomatic-mimalloc"],
            |p| p.allocator,
        ),
        ("Dafny's numbers, without a bound and with one", &["native", "dafny", "dafny-bounded"], |p| {
            has("dafny-bounded", &p.name)
        }),
        ("The released lungo", &["native", "released-rust", "released-c"], |_| true),
        (
            "The allocators exchanged",
            &["native", "native-malloc", "lungo-rust", "lungo-rust-mimalloc", "lungo-c", "lungo-c-mimalloc"],
            |p| p.allocator,
        ),
    ];
    for (title, sides, row) in groups {
        // Every side of a group is measured, or none, but for the programs a route does not have.
        let measured = |p: &Program| {
            let mut had = sides.iter().filter(|s| has(s, &p.name));
            row(p) && had.all(|s| results.contains_key(&(p.name.clone(), *s)))
        };
        if !programs.iter().any(measured) {
            continue;
        }
        writeln!(text, "## {title}\n\nSeconds: median (least to most) of the runs that count; times native; peak memory in MiB; how many runs count.\n").unwrap();
        writeln!(text, "| Program | {} |\n|---|{}", sides.join(" | "), "---|".repeat(sides.len())).unwrap();
        for program in programs {
            if !measured(program) {
                continue;
            }
            let mut base = f64::NAN;
            write!(text, "| {} |", program.name).unwrap();
            for side in sides {
                let Some(runs) = results.get(&(program.name.clone(), *side)) else {
                    let why = if side.starts_with("rust-idiomatic") { "as rust-aeneas" } else { "none" };
                    write!(text, " {why} |").unwrap();
                    continue;
                };
                if runs.is_empty() {
                    write!(text, " no run counts |").unwrap();
                    continue;
                }
                let mut seconds: Vec<f64> = runs.iter().map(|r| r.0).collect();
                let peak = runs.iter().map(|r| r.1).max().expect("a measured side has runs") as f64 / 1024.0;
                let middle = median(&mut seconds);
                if *side == "native" {
                    base = middle;
                }
                let times =
                    if base.is_nan() { "no native run counts".to_owned() } else { format!("{:.2}x", middle / base) };
                let (least, most) = (seconds[0], seconds[seconds.len() - 1]);
                write!(text, " {middle:.3} ({least:.3} to {most:.3}); {times}; {peak:.0}; {} |", seconds.len())
                    .unwrap();
            }
            text.push('\n');
        }
        text.push('\n');
    }
    text
}

fn unix_seconds() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).expect("a clock after 1970").as_secs()
}

/// The command by which Lake compiled a program's C, as its trace holds it.
fn native_compile_command() -> Value {
    let trace = read(&root().join("lean/.lake/build/ir/Bench/Json.c.o.export.trace"));
    let trace: Value = serde_json::from_str(&trace).expect("Lake's trace is JSON");
    trace["log"][0]["message"].clone()
}

/// The machine, the versions and the settings the numbers belong to.
fn environment(options: &Options) -> Value {
    let tool = |program: &Path, args: &[&str]| {
        Command::new(program)
            .args(args)
            .output()
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
            .unwrap_or_else(|e| format!("cannot run: {e}"))
    };
    let cpuinfo = read(Path::new("/proc/cpuinfo"));
    let processor = cpuinfo
        .lines()
        .find_map(|l| l.strip_prefix("model name"))
        .map(|l| l.trim_start_matches([' ', '\t', ':']).to_owned());
    let cpu = |file: &str| sys(&format!("/sys/devices/system/cpu/cpu{}/{file}", options.cpu));
    json!({
        "processor": processor,
        "system": tool(Path::new("uname"), &["-srvm"]),
        "distribution": sys("/etc/os-release"),
        "memory": read(Path::new("/proc/meminfo")).lines().next(),
        "pinned_to": options.cpu,
        "siblings": cpu("topology/thread_siblings_list"),
        "governor": cpu("cpufreq/scaling_governor"),
        "driver": cpu("cpufreq/scaling_driver"),
        "energy_preference": cpu("cpufreq/energy_performance_preference"),
        "no_turbo": sys("/sys/devices/system/cpu/intel_pstate/no_turbo"),
        "celsius_at_start": temperature(),
        "loadavg_at_start": sys("/proc/loadavg"),
        "started": tool(Path::new("date"), &["-u", "+%Y-%m-%dT%H:%M:%SZ"]),
        "lean": tool(&lean_bin().join("lean"), &["--version"]),
        "leanc": tool(&lean_bin().join("clang"), &["--version"]),
        "clang": tool(Path::new("clang"), &["--version"]),
        "libc": tool(Path::new("ldd"), &["--version"]).lines().next(),
        "rustc": tool(Path::new("rustc"), &["--version", "--verbose"]),
        "lungo": tool(Path::new("git"), &["-C", &root().to_string_lossy(), "describe", "--always", "--dirty", "--tags"]),
        "lungo_commit": tool(Path::new("git"), &["-C", &root().to_string_lossy(), "rev-parse", "HEAD"]),
        "released_lungo": "1.138.192",
        "native_compile_command": native_compile_command(),
        "rustflags": std::env::var("RUSTFLAGS").ok(),
        "cargo_profile": read(&root().join("Cargo.toml")),
        "cpu_max_khz": cpu("cpufreq/scaling_max_freq"),
        "cpu_min_khz": cpu("cpufreq/scaling_min_freq"),
        "idle_driver": sys("/sys/devices/system/cpu/cpuidle/current_driver"),
        "smt": sys("/sys/devices/system/cpu/smt/control"),
        "kernel_command_line": sys("/proc/cmdline"),
        "transparent_huge_pages": sys("/sys/kernel/mm/transparent_hugepage/enabled"),
        "aslr": sys("/proc/sys/kernel/randomize_va_space"),
        "settings": {
            "native": "lake build, buildType release: leanc -O3 -DNDEBUG, mimalloc as Lean ships it",
            "lungo-rust": "cargo build --release, opt-level 3, Cargo's other defaults (16 codegen units, thin-local LTO), the system's allocator",
            "lungo-c": "the generated C with clang -O3 -DNDEBUG, linked with the runtime built as lungo-rust's",
            "released-rust, released-c": "the same with lungo =1.138.192 from crates.io",
            "rust-aeneas, rust-idiomatic": "cargo build --release, as lungo-rust; with -mimalloc, the mimalloc crate as the global allocator",
            "ocaml": "ocamlopt without flambda, its defaults",
            "dafny": "dafny build --target cs, run by dotnet with its defaults: starting and compiling at run time are in the times",
            "native-malloc": "the C of native with leanc -O3 -DNDEBUG, linked with native/system-allocator.c in place of mimalloc",
            "lungo-rust-mimalloc, lungo-c-mimalloc": "as lungo-rust and lungo-c with the mimalloc crate as the global allocator",
        },
        "set": if options.routes { "routes" } else { "runtime" },
        "stack_bytes": STACK,
        "ocamlopt": options.routes.then(|| tool(Path::new("ocamlopt"), &["-config"])),
        "dafny": options.routes.then(|| tool(Path::new("dafny"), &["--version"])),
        "dotnet": options.routes.then(|| tool(Path::new("dotnet"), &["--info"])),
        "rounds": options.rounds,
        "extra_rounds": options.extra_rounds,
    })
}
