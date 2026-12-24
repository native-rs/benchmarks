// Probe input only: save opt-out via the pinned SDK used by Native components.
// Output acceptance comes from the actual installed Shell and Windows Explorer.
use native_contracts::runtime::Catalog;
fn main() -> std::io::Result<()> {
    let c = Catalog::current()?;
    if !c.read_integration_enabled("native.path")? {
        return Err(std::io::Error::other("expected enabled clean fixture"));
    }
    c.set_enabled("native.path", false)?;
    assert!(!c.read_integration_enabled("native.path")?);
    Ok(())
}
