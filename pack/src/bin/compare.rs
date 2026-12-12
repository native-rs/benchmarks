//! Compare fresh child processes and validate each archive with both decoders.
#[path = "../support.rs"]
mod support;
use serde_json::json;
use std::{
    env, fs, io,
    path::Path,
    process::{Command, Stdio},
    time::Instant,
};
use support::{corpus, digest};
fn run(mut cmd: Command) -> io::Result<u64> {
    let start = Instant::now();
    if !cmd.stdout(Stdio::null()).status()?.success() {
        return Err(io::Error::other("archive operation failed"));
    }
    Ok(start.elapsed().as_micros() as u64)
}
fn main() -> io::Result<()> {
    let mut args = env::args_os().skip(1);
    let first = args.next().expect("compare /path/to/7z [runs]");
    if first == "--pack-create" {
        native_pack::create(
            &["corpus".into()],
            Path::new(&args.next().unwrap()),
            || false,
            |_| {},
        )?;
        return Ok(());
    }
    if first == "--pack-extract" {
        native_pack::extract(
            Path::new(&args.next().unwrap()),
            Path::new("out"),
            || false,
            |_| {},
        )?;
        return Ok(());
    }
    let reference = fs::canonicalize(first)?;
    let executable = env::current_exe()?;
    let runs = args
        .next()
        .and_then(|v| v.to_str()?.parse::<usize>().ok())
        .unwrap_or(7)
        .clamp(1, 100);
    let mut results = Vec::new();
    for (name, count, bytes) in [("small", 512, 4096), ("mixed", 8, 2097152)] {
        let tmp = tempfile::tempdir()?;
        let cwd = tmp.path();
        let src = cwd.join("corpus");
        let out = cwd.join("out");
        corpus(&src, count, bytes)?;
        let expected = digest(&src)?;
        for ext in ["zip", "7z"] {
            let mut rows = [Vec::new(), Vec::new()];
            let mut sizes = [0u64; 2];
            for i in 0..=runs {
                for j in 0..2 {
                    let k = (i + j) % 2;
                    let archive = format!("archive.{ext}");
                    let pack = k == 0;
                    let command = |local: bool, create: bool| {
                        let mut cmd = Command::new(if local { &executable } else { &reference });
                        cmd.current_dir(cwd);
                        if local {
                            cmd.args([
                                if create {
                                    "--pack-create"
                                } else {
                                    "--pack-extract"
                                },
                                &archive,
                            ]);
                        } else if create {
                            cmd.args(["a", "-mx=1", "-mmt=4", &archive, "corpus"]);
                        } else {
                            cmd.args(["x", "-y", "-mmt=4", "-oout", &archive]);
                        }
                        cmd
                    };
                    let create = run(command(pack, true))?;
                    let extract = run(command(pack, false))?;
                    assert_eq!(digest(&out.join("corpus"))?, expected);
                    fs::remove_dir_all(&out)?;
                    if i == 0 {
                        run(command(!pack, false))?;
                        assert_eq!(digest(&out.join("corpus"))?, expected);
                        fs::remove_dir_all(&out)?;
                    } else {
                        rows[k].push([create, extract]);
                    }
                    sizes[k] = fs::metadata(cwd.join(&archive))?.len();
                    fs::remove_file(cwd.join(&archive))?;
                }
            }
            for (k, samples) in rows.iter().enumerate() {
                let p50 = [0, 1].map(|column| {
                    let mut v = samples.iter().map(|r| r[column]).collect::<Vec<_>>();
                    v.sort_unstable();
                    v[(runs - 1) / 2]
                });
                let tool = ["Pack", "7-Zip"][k];
                eprintln!("{name} {ext} {tool} {p50:?} {}", sizes[k]);
                results.push(json!({"case":name,"format":ext,"tool":tool,"p50_us":p50,"archive":sizes[k],"samples_us":samples}));
            }
        }
    }
    println!(
        "{}",
        serde_json::to_string_pretty(
            &json!({"order":["create","extract"],"verified":"sha256","warmup":1,"runs":runs,"results":results})
        )?
    );
    Ok(())
}
