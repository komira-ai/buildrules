# tools/buck2_contract: the buck2 re-attach contract

The buck2 this repository pins (`tools/buck2`) must survive the loss of its connection to a remote-execution service while actions run. When the
connection is cut, buck2 has to ask the service for each operation it was waiting for again, over a new connection (the Remote Execution API's
`WaitExecution`), and finish the build with the actions' results. It must not fail the build with `RE channel error`, and it must not wait for ever.

## The incidents' shape

Builds that ran many actions on a remote-execution farm were lost in two ways. In the first, the network path between buck2 and the service was reset:
every established connection ended with an RST while the actions ran, and the build failed with `RE channel error ... broken pipe` though the service
still had the operations and would finish them. In the second, the path went silent: established connections stayed open and carried nothing, no
answer, no end and no error, while new connections were still accepted; the build hung until something outside stopped it. In both, the operations were
still known to the service by name, so a client that asks for them again over a new connection gets the results.

## What the test does

Everything runs in one job of the farm, on its loopback interface, in one process, the driver (`driver.zig`):

- a stand-in remote-execution service (`reapi.zig`, served over HTTP/2 by `h2.zig`, `hpack.zig`, `pb.zig` and `server.zig`) that runs no command: it
  answers each `Execute` with an ActionResult whose output files hold known bytes, `stand-in output of <path>` and a newline, kept as blobs so that
  buck2 can read them;
- a TCP proxy in front of it (`proxy.zig`) that can cut every connection that exists at a moment, in one of two ways;
- a small Buck2 project in a directory of the run's own (`<root>/var/lib/buck2-contract/<run>`, on the image's own file system, since a job's `/tmp`
  may not let what is in it be run), whose execution platform is remote-only (no local fallback, no cache) and whose remote
  execution, content store and action cache addresses are the proxy's port, with four actions `//:a` to `//:d`;
- the pinned buck2, taken from the package (`usr/lib/buck2-contract/buck2.zst`, the file the release is published as, SHA-256 pinned in `BUCK` and held
  to `tools/buck2` by `pin_test.zig`), decompressed into the run's directory, and run on the four actions with `--show-full-output
  --materializations all`, then `buck2 kill`.

The environment of buck2 is exactly `HOME` and `TMPDIR` (directories of the run's), `PATH=/usr/bin:/bin`, and `SSL_CERT_FILE`, the project's
`roots.pem`. buck2 reads the system's root certificates when it starts, to make its HTTP client, and does not start with none; the image has none. The
file is one public root certificate (ISRG Root X1, `roots.pem` here, which the driver embeds and writes); nothing in a run is fetched over TLS.

## The scenarios

| test | driver | the stand-in | the proxy |
|---|---|---|---|
| `buck2_reattach_contract_control` | `driver_healthy` | answers each `Execute` with one finished operation | forwards |
| `buck2_reattach_contract_reset` | `driver_reset` | answers each `Execute` with one operation that is not finished, and keeps the stream open; when the fourth has been sent it has the proxy cut the connections, then finishes every operation | resets every connection that exists: both sockets of each pair are closed with SO_LINGER on and a timeout of 0, so each peer reads an RST |
| `buck2_reattach_contract_blackhole` | `driver_blackhole` | the same | stops reading and writing both sockets of each pair that exists and keeps them open: each peer sees silence, no data, no end, no reset, no answer to a PING |

In the two faults a connection made after the cut is forwarded normally, and a `WaitExecution` of an operation the service knows is answered with that
operation, finished. A name it does not know is `NOT_FOUND`. The streams of the first `Execute`s are never answered again.

Before it cuts, the proxy forwards what has already arrived on either socket of each pair, so that the name of each operation is on the client's socket
when the connection ends. The stand-in makes the cut only after the fourth operation has been sent.

The stand-in learns which connection a call is on from the proxy: the proxy counts its faults, a pair has the count at the time it was accepted, and the
service asks the proxy, at the time of the call, for the generation of the pair whose upstream socket has the port of the call's peer. A
`WaitExecution` counts as a re-attach when its connection is of a generation after the fault.

## What passes

The driver prints a line for each check, `PASS` or `FAIL`, after the stand-in's own summary (counts, and each wait with its connection's generation).
The run passes only if every check does:

1. buck2 exited with status 0;
2. each output file `--show-full-output` names holds exactly `stand-in output of <path>` and a newline, for the path the stand-in was asked for. buck2
   names an output in the Command (`buck-out/v2/art/root/__a__/output_artifacts/out.txt`) and puts it under the configuration's hash
   (`buck-out/v2/art/root/<hash>/__a__/out.txt`), so the printed file is matched to the asked-for path by its `__<target>__` directory and file name;
3. buck2's stderr does not say `RE channel error` other than in a warning that it retries the call: buck2 logs each retry of a call whose connection was
   lost as one line, `Remote execution failed (retry 1/5), retrying in 102ms: RE channel error: ...`, and goes on, while a build that fails with the error
   says it on a line with no retry before it;
4. the stand-in was asked to `Execute` four times;
5. in a fault scenario, the fault was made once, and for each of the four operations a `WaitExecution` came on a connection made after the fault and was
   answered finished; in the control, there was no fault and no `WaitExecution`.

If buck2 has not exited 480 s after it started, the driver kills it and its process group, and the run is red, saying that it waited out the bound (after
the fault, in a fault scenario). The bound is a watchdog and never a way to pass.

## All three are labelled

The buck2 that `tools/buck2` pins (upstream 2026-11-15) asks for each operation again over a new connection when its connection is lost, so
`buck2_reattach_contract_reset` and `buck2_reattach_contract_blackhole` are expected green on it, like the control. All three carry the label
`blackbox-scheduled`, which the daily run and the release gate run (`rules/blackbox/README.md`, "Daily and before each release"). A change that moves the
pin in `tools/buck2` moves `buck2_zst` in `BUCK` with it (`pin_test.zig` holds the two together), and runs the three on a farm.

## Running it

On a farm (`rules/blackbox/README.md`):

    buck2 test //tools/buck2_contract:buck2_reattach_contract_control
    buck2 test //tools/buck2_contract:buck2_reattach_contract_reset
    buck2 test //tools/buck2_contract:buck2_reattach_contract_blackhole

The unit tests need no farm: `buck2 build //tools/buck2_contract:all_unit` (a `zig_test` is built, not run with `buck2 test`) and the part targets
`pb_unit`, `hpack_unit`, `h2_unit`, `reapi_unit`, `proxy_unit`, `server_unit`, `driver_unit` and `pin_unit`; `//tools/buck2_contract:coverage_floor`
holds the sources to `coverage_floor.txt`.

## The parts

| file | what |
|---|---|
| `pb.zig` | the protobuf wire format: a reader of fields and a writer |
| `hpack.zig` | HPACK (RFC 7541): the decoder (static and dynamic tables, Huffman) and a literal encoder; the cases are the vectors of the RFC's appendix C |
| `h2.zig` | the server side of HTTP/2 over cleartext with prior knowledge, for gRPC: frames, settings, flow control, one reader thread per connection, calls answered from any thread |
| `reapi.zig` | the stand-in service and its scenario behaviour, with an event log |
| `proxy.zig` | the TCP proxy and its two faults |
| `server.zig` | the listener, one thread per connection |
| `driver.zig` | the run: the zstd file, the project, the process with its bound, the checks |
| `driver_healthy.zig`, `driver_reset.zig`, `driver_blackhole.zig` | the three executables; each only calls `driver.mainFor` |
| `testkit.zig` | what the cases that use real sockets share: a client that speaks HTTP/2 by hand |

The cases are hermetic: loopback sockets on ports the system chooses, and waits for events (a connection accepted, bytes received, a reset seen, a
fault recorded), never for a time; a process that must be killed is given a bound of 1 ns and a program that would sleep for an hour. The whole run
(`runWith`) is tested with a program in place of buck2, a client that makes the calls buck2 makes of the proxy's port, read from the project's own
`.buckconfig`, for each scenario and for each way a run is red.
