# third_party/tree_vectors

The golden files of two formats of tierstore, the store the farm's builds read their trees from: the TSTR folder record (version 1) and the
TSTREE tree list (version 2). They are tierstore's own stored-format fixtures, copied byte for byte and never regenerated or edited, from the
directory `crates/tierstore/tests/stored_formats/fixtures/` of tierstore's public repository at commit
`a3cbeb11a60af6f6a70c7d081356c08112e059b0` (licence Apache-2.0, as tierstore's). tierstore's tests check its library against them
(`tests/stored_formats/tree_list_v2.rs`, `tests/stored_formats/tree_record.rs`), each against the sha256 below.

| file | bytes | sha256 | what |
|---|---|---|---|
| `tree_list_v2.bin` | 824 | `fec08016bb468cc39dc5155cada5ebfe6806cdb10b5d0cb58b7df724f6ac72dc` | the list of a file in a pack at an offset, a file of size 0, a link, a whole-object file and a directory of mode 1777 |
| `tree_record_v1_child.bin` | 50 | `2713448e8faaa0c012486a0b2546a74aabff7052a8d1b2cc71e423e574c0100a` | a directory of mode 1777 holding one file |
| `tree_record_v1_root.bin` | 178 | `704da45d28e77b0205d40810455f478caa92ca0b7d31271b49c0794ae901d899` | a root holding that directory, three files (one setuid) and a link |

`engine/store/vectors_test.zig` reads them (`//engine/store:unit`): each file must hash to its sha256; the engine's writer must make the list
from its entries, and five input trees made from records and extra files must equal it; the records must read to the values tierstore's test
states and be written back to the same bytes. To take a newer copy, copy the files of a later commit unchanged and change the commit, the
sizes and the digests here and in vectors_test.zig in the same change.
