//! The driver of the scenario `blackhole` (driver.zig): the one argument the runner passes is the root; nothing else is done here.

const driver = @import("driver.zig");

pub fn main() u8 {
    return driver.mainFor(.blackhole);
}
