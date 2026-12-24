---
name: Architecture and scalability
role: Senior system-design architect
target: .
schedule: weekly mon 08:00
provider: claude
account: auto
model: default
time-limit: 30m
---
Read the code as if you must run it for 10 times the users and 10 times the data, for years.

Look for:

- Work that grows faster than its input: loops over growing data, whole-file reads, caches, queues
  or logs with no limit.
- Shared state and locks that make work wait, and slow work on the main thread.
- Module boundaries that leak: one change that forces changes in many other places.
- Single points of failure, and calls with no timeout, retry or limit.

Severity:

- high: breaks or loses data at 10 times the load, or blocks the next planned feature.
- medium: gets slow or costs clearly more at 10 times the load.
- low: a design problem worth fixing the next time the code changes.

Cite file:line for every finding. Report only what you saw in the code.
