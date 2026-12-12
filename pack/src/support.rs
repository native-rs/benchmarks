use sha2::{Digest, Sha256};
use std::{fs, io, path::Path};
pub fn digest(root: &Path) -> io::Result<[u8; 32]> {
    let mut files = fs::read_dir(root)?
        .map(|e| e.map(|e| e.path()))
        .collect::<io::Result<Vec<_>>>()?;
    files.sort();
    let mut sha = Sha256::new();
    for file in files {
        let name = file.file_name().unwrap().to_string_lossy();
        sha.update(name.as_bytes());
        sha.update([0]);
        sha.update(Sha256::digest(fs::read(file)?));
    }
    Ok(sha.finalize().into())
}
pub fn corpus(dir: &Path, count: usize, bytes: usize) -> io::Result<()> {
    fs::create_dir(dir)?;
    let mut seed = 712381u32;
    let mut block = vec![0; bytes];
    for file in 0..count {
        for (i, b) in block.iter_mut().enumerate() {
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            *b = if i % 4096 < 1024 {
                seed as u8
            } else {
                b"native. benchmark "[i % 18]
            };
        }
        fs::write(dir.join(format!("document-{file:04}.txt")), &block)?;
    }
    Ok(())
}
