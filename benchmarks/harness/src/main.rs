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

const USAGE: &str = "usage: bench-harness all|build|check|measure [--out DIR] [--rounds N] [--extra-rounds N] [--cpu N] [--only PROGRAM,...]";

struct Options {
    out: PathBuf,
    rounds: usize,
    extra_rounds: usize,
    cpu: usize,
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
    Side { name: "native", command: |b, p| vec![b.lake.join(p)], main: true, allocator: false },
    Side {
        name: "lungo-rust",
        command: |b, p| vec![b.tree.clone(), "rust".into(), p.into()],
        main: true,
        allocator: false,
    },
    Side { name: "lungo-c", command: |b, p| vec![b.tree.clone(), "c".into(), p.into()], main: true, allocator: false },
    Side {
        name: "released-rust",
        command: |b, p| vec![b.released.clone(), "rust".into(), p.into()],
        main: false,
        allocator: false,
    },
    Side {
        name: "released-c",
        command: |b, p| vec![b.released.clone(), "c".into(), p.into()],
        main: false,
        allocator: false,
    },
    Side { name: "native-malloc", command: |b, p| vec![b.native_malloc.join(p)], main: false, allocator: true },
    Side {
        name: "lungo-rust-mimalloc",
        command: |b, p| vec![b.mimalloc.clone(), "rust".into(), p.into()],
        main: false,
        allocator: true,
    },
    Side {
        name: "lungo-c-mimalloc",
        command: |b, p| vec![b.mimalloc.clone(), "c".into(), p.into()],
        main: false,
        allocator: true,
    },
];

struct Built {
    lake: PathBuf,
    native_malloc: PathBuf,
    tree: PathBuf,
    released: PathBuf,
    mimalloc: PathBuf,
    boundary: PathBuf,
}

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).parent().expect("the harness is in the benchmarks' workspace").to_owned()
}

fn main() {
    let mut args = std::env::args().skip(1);
    let command = args.next().unwrap_or_else(|| fail(USAGE));
    let mut options = Options { out: root().join("target/results"), rounds: 11, extra_rounds: 5, cpu: 2, only: None };
    while let Some(flag) = args.next() {
        let value = args.next().unwrap_or_else(|| fail(&format!("{flag} needs a value\n{USAGE}")));
        let number = || value.parse().unwrap_or_else(|_| fail(&format!("{flag}: {value:?} is not a number")));
        match flag.as_str() {
            "--out" => options.out = value.into(),
            "--rounds" => options.rounds = number(),
            "--extra-rounds" => options.extra_rounds = number(),
            "--cpu" => options.cpu = number(),
            "--only" => options.only = Some(value.split(',').map(str::to_owned).collect()),
            _ => fail(&format!("unknown option {flag}\n{USAGE}")),
        }
    }
    let programs = programs(&options);
    let built = build(&programs);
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
        let size = entry["size"].as_integer().expect("`size` is a number") as u64;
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

fn build(programs: &[Program]) -> Built {
    let root = root();
    let bin = lean_bin();
    must(Command::new(bin.join("lake")).arg("build").current_dir(root.join("lean")));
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
    Built {
        lake: root.join("lean/.lake/build/bin"),
        native_malloc,
        tree: cargo_build(&root.join("Cargo.toml"), "bench-programs", &[]),
        released: cargo_build(&root.join("released/Cargo.toml"), "bench-programs-released", &[]),
        mimalloc: cargo_build(&root.join("Cargo.toml"), "bench-programs", &["--features", "mimalloc"]),
        boundary: cargo_build(&root.join("Cargo.toml"), "bench-boundary", &[]),
    }
}

fn must(command: &mut Command) {
    let status =
        command.stdout(Stdio::null()).status().unwrap_or_else(|e| fail(&format!("cannot run {command:?}: {e}")));
    if !status.success() {
        fail(&format!("{command:?} failed: {status}"));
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

struct Run {
    seconds: f64,
    cpu_seconds: f64,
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
            Ok(())
        });
    }
    let done = AtomicBool::new(false);
    std::thread::scope(|scope| {
        let sampler = scope.spawn(|| {
            let (mut mhz, mut samples, mut celsius) = (0.0, 0u32, 0.0f64);
            while !done.load(Ordering::Relaxed) {
                std::thread::park_timeout(Duration::from_millis(200));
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

/// The sides a program is run on: all of them, or in the main rounds only the main table's.
fn sides(program: &Program, extra: bool) -> impl Iterator<Item = &'static Side> + '_ {
    SIDES.iter().filter(move |s| s.main || (extra && (!s.allocator || program.allocator)))
}

/// Every side of every program prints what Lean's own build prints.
fn check(built: &Built, programs: &[Program], options: &Options) {
    let mut differing = 0;
    for program in programs {
        let expected = run(&(SIDES[0].command)(built, &program.name), program.size, options.cpu).output;
        for side in sides(program, true).skip(1) {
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
    if options.only.is_none() {
        // It fails by itself where the two runtimes answer differently.
        run(&[built.boundary.clone()], 1, options.cpu);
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
    for round in 0..options.rounds {
        for program in programs {
            // Each round starts with another side, so that none always follows the same one.
            let mut order: Vec<&Side> = sides(program, round < options.extra_rounds).collect();
            let first = round % order.len();
            order.rotate_left(first);
            for side in order {
                let run = run(&(side.command)(built, &program.name), program.size, options.cpu);
                if *expected.entry(&program.name).or_insert_with(|| run.output.clone()) != run.output {
                    fail(&format!("{} on {} printed something else than the runs before it", program.name, side.name));
                }
                let load = sys("/proc/loadavg").unwrap_or_default();
                let line = json!({
                    "round": round, "program": program.name, "size": program.size, "side": side.name,
                    "seconds": run.seconds, "cpu_seconds": run.cpu_seconds, "peak_kib": run.peak_kib,
                    "mhz": run.mhz, "celsius": run.celsius, "loadavg": load,
                    "output": String::from_utf8_lossy(&run.output).trim_end(),
                });
                writeln!(raw, "{line}").expect("a writable results file");
                results.entry((program.name.clone(), side.name)).or_default().push((run.seconds, run.peak_kib));
            }
        }
        if options.only.is_none() {
            let output = run(&[built.boundary.clone()], 1, options.cpu).output;
            calls.write_all(&output).expect("a writable results file");
            for (i, line) in String::from_utf8(output).expect("JSON is UTF-8").lines().enumerate() {
                let line: Value = serde_json::from_str(line).expect("the boundary program prints JSON");
                let number = |key: &str| line[key][0].as_f64().expect("a repetition's nanoseconds");
                if round == 0 {
                    boundary.push((line["what"].as_str().expect("a name").to_owned(), Vec::new(), Vec::new()));
                }
                boundary[i].1.push(number("lungo_ns"));
                boundary[i].2.push(number("native_ns"));
            }
        }
        eprintln!("round {} of {} done", round + 1, options.rounds);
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
    let groups: [(&str, &[&str]); 3] = [
        ("Native Lean and lungo", &["native", "lungo-rust", "lungo-c"]),
        ("The released lungo", &["native", "released-rust", "released-c"]),
        (
            "The allocators exchanged",
            &["native", "native-malloc", "lungo-rust", "lungo-rust-mimalloc", "lungo-c", "lungo-c-mimalloc"],
        ),
    ];
    for (title, sides) in groups {
        let last = sides[sides.len() - 1];
        if !programs.iter().any(|p| results.contains_key(&(p.name.clone(), last))) {
            continue;
        }
        writeln!(text, "## {title}\n\nSeconds: median (least to most); times native; peak memory in MiB.\n").unwrap();
        writeln!(text, "| Program | {} |\n|---|{}", sides.join(" | "), "---|".repeat(sides.len())).unwrap();
        for program in programs {
            if !results.contains_key(&(program.name.clone(), last)) {
                continue;
            }
            let mut base = f64::NAN;
            write!(text, "| {} |", program.name).unwrap();
            for side in sides {
                let runs = &results[&(program.name.clone(), *side)];
                let mut seconds: Vec<f64> = runs.iter().map(|r| r.0).collect();
                let peak = runs.iter().map(|r| r.1).max().expect("a measured side has runs") as f64 / 1024.0;
                let middle = median(&mut seconds);
                if *side == "native" {
                    base = middle;
                }
                write!(
                    text,
                    " {middle:.3} ({:.3} to {:.3}); {:.2}x; {peak:.0} |",
                    seconds[0],
                    seconds[seconds.len() - 1],
                    middle / base
                )
                .unwrap();
            }
            text.push('\n');
        }
        text.push('\n');
    }
    text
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
        "released_lungo": "1.132.0",
        "settings": {
            "native": "lake build, buildType release: leanc -O3 -DNDEBUG, mimalloc as Lean ships it",
            "lungo-rust": "cargo build --release, opt-level 3, Cargo's other defaults (16 codegen units, thin-local LTO), the system's allocator",
            "lungo-c": "the generated C with clang -O3 -DNDEBUG, linked with the runtime built as lungo-rust's",
            "released-rust, released-c": "the same with lungo =1.132.0 from crates.io",
            "native-malloc": "the C of native with leanc -O3 -DNDEBUG, linked with native/system-allocator.c in place of mimalloc",
            "lungo-rust-mimalloc, lungo-c-mimalloc": "as lungo-rust and lungo-c with the mimalloc crate as the global allocator",
        },
        "rounds": options.rounds,
        "extra_rounds": options.extra_rounds,
    })
}
