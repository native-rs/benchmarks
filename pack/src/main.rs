//! Timed paths exclude corpus creation and SHA-256 verification.
use serde_json::json;
mod support;
use std::{fs, io, path::PathBuf, time::Instant};
use support::{corpus, digest};
fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    let runs = args
        .next()
        .and_then(|n| n.parse::<usize>().ok())
        .unwrap_or(7)
        .clamp(1, 100);
    let formats = args.next().unwrap_or_else(|| "zip,tar,tar.gz".into());
    let mut records = vec![];
    for (name, count, bytes) in [("small", 512, 4096), ("mixed", 8, 2097152)] {
        let tmp = tempfile::tempdir()?;
        let root = tmp.path().join("corpus");
        corpus(&root, count, bytes)?;
        let expected = digest(&root)?;
        for ext in formats.split(',') {
            assert!(matches!(ext, "zip" | "tar" | "tar.gz" | "7z"));
            let archive: PathBuf = tmp.path().join(format!("payload.{ext}"));
            let out = tmp.path().join("out");
            let mut rows = Vec::new();
            for run in 0..=runs {
                let start = Instant::now();
                native_pack::create(std::slice::from_ref(&root), &archive, || false, |_| {})?;
                let created = start.elapsed().as_micros() as u64;
                let start = Instant::now();
                let entries = native_pack::list(&archive)?;
                let listed = start.elapsed().as_micros() as u64;
                assert_eq!(entries.iter().filter(|e| !e.is_dir).count(), count);
                let start = Instant::now();
                native_pack::extract(&archive, &out, || false, |_| {})?;
                let extracted = start.elapsed().as_micros() as u64;
                assert_eq!(digest(&out.join("corpus"))?, expected);
                if run > 0 {
                    rows.push([created, listed, extracted]);
                }
                fs::remove_dir_all(&out)?;
                if run < runs {
                    fs::remove_file(&archive)?;
                }
            }
            let pct = |p: usize| {
                (0..3)
                    .map(|i| {
                        let mut items = rows.iter().map(|r| r[i]).collect::<Vec<_>>();
                        items.sort_unstable();
                        items[(items.len() * p).div_ceil(100) - 1]
                    })
                    .collect::<Vec<_>>()
            };
            eprintln!(
                "{name} {ext} {:?} bytes={} ",
                pct(50),
                fs::metadata(&archive)?.len()
            );
            records.push(json!({"case":name,"format":ext,"files":count,"bytes":bytes*count,"archive":fs::metadata(&archive)?.len(),"p50_us":pct(50),"p95_us":pct(95),"samples_us":rows}));
        }
    }
    println!(
        "{}",
        serde_json::to_string_pretty(
            &json!({"order":["create","list","extract"],"verified":"sha256","warmup":1,"runs":runs,"results":records})
        )?
    );
    Ok(())
}
