# Metrics

The server exports its metrics at `/metrics`, in the text format of Prometheus; [operations](operations.md) says which to alert on.

```promql
rate(tierstore_requests_total[5m])
```
