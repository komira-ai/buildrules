//! A program that starts where there is no C library: linked statically against musl (`rust_binary(target_libc = "musl")`).

fn main() {
    println!("{}", greeting::greeting());
}
