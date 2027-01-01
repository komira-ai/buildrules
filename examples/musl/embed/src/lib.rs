//! The static program the build script copied in from `build_script_files`, embedded.

/// The program's bytes.
pub static INIT: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/init"));

#[cfg(test)]
mod tests {
    use super::INIT;

    fn u16_at(at: usize) -> u16 {
        u16::from_le_bytes([INIT[at], INIT[at + 1]])
    }

    fn u32_at(at: usize) -> u32 {
        u32::from_le_bytes(INIT[at..at + 4].try_into().unwrap())
    }

    fn u64_at(at: usize) -> usize {
        u64::from_le_bytes(INIT[at..at + 8].try_into().unwrap()) as usize
    }

    /// The types of the program headers (PT_*).
    fn segments() -> Vec<u32> {
        let (phoff, phentsize, phnum) = (u64_at(0x20), u16_at(0x36) as usize, u16_at(0x38) as usize);
        (0..phnum).map(|i| u32_at(phoff + i * phentsize)).collect()
    }

    #[test]
    fn the_embedded_bytes_are_a_64_bit_x86_64_elf_program() {
        assert_eq!(&INIT[..4], b"\x7fELF");
        assert_eq!(INIT[4], 2, "ELFCLASS64");
        assert_eq!(u16_at(0x12), 62, "e_machine x86_64");
    }

    #[test]
    fn the_embedded_program_is_static_no_interpreter_and_no_dynamic_segment() {
        let kinds = segments();
        assert!(!kinds.is_empty(), "no program header");
        assert!(!kinds.contains(&3), "PT_INTERP in {kinds:?}");
        assert!(!kinds.contains(&2), "PT_DYNAMIC in {kinds:?}");
    }
}
