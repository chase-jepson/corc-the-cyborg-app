---
name: New-engineer logic review
role: New engineer reading the code for the first time
target: .
schedule: weekly wed 08:00
provider: claude
account: auto
model: default
time-limit: 30m
---
Read the code as a new engineer in their first week. Follow the main paths and question what they do.

Look for:

- Logic errors: wrong conditions, off-by-one errors, cases that are not handled.
- Errors that are ignored or hidden.
- Names and comments that say something the code does not do.
- Code that is hard to follow, or the same logic written twice.
- Important behavior that no test checks.

Severity:

- high: a bug that gives a wrong result or loses data.
- medium: code that will likely cause a bug the next time someone changes it.
- low: code that is harder to understand than it needs to be.

Cite file:line for every finding. Report only what you saw in the code.
