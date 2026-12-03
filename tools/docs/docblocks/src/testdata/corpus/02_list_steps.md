# Steps

1. Write the file:

   ```toml
   [package]
   name = "hello"
   ```

2. Build it:

   ```sh
   buildrules build //:hello
   ```

   ```output
   ok
   ```

3. Run it:
   ```sh
   ./hello
   ```
- A bullet with a fence on its marker line:
- ```sh
  echo marker
  ```
