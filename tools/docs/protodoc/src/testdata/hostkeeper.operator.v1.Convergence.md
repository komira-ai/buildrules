# Convergence

`hostkeeper.operator.v1.Convergence` · message

_No comment in the proto._

| field | JSON name | type | no. | comment |
|---|---|---|---|---|
| `desired` | `desired` | optional string | 1 | The desired version; absent when none was ever set. |
| `quiet` | `quiet` | bool | 2 | The coordinator is within its quiet start after a restart, and orders nothing. |
| `state` | `state` | [ConvergenceState](../hostkeeper.operator.v1/ConvergenceState.md) (JSON: the value's name as a string) | 3 | _No comment in the proto._ |
| `coordinator_commit` | `coordinatorCommit` | string | 7 | The build of the coordinator that answers: 12 hex digits, or `unknown`. |
| `installer_dropped` | `installerDropped` | repeated string | 10 | The hosts that run the service with an installer the desired version's list has no entry of, or that their daemon no longer lists (`GATE_REASON_INSTALLER_DROPPED`), by node id. |
