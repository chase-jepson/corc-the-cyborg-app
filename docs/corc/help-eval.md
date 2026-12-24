# Help evaluation set (E0)

`docs/corc/help-eval.json` tests how well Corc finds the right Help page for a question. K1 reads it by path. K1 must not change it.

The set was written blind. The author read only the Help topics in `Packages/HelpCore/Sources/HelpCore/Topics/*.md`. No Corc answer or ranker code was read.

## Schema

- `schema_version`: 1.
- `topic_ids`: every valid topic id. An id is a topic file name without `.md`, as `HelpCatalog` names it.
- `covered`: 59 questions the Help answers.
  - `id`: `c01` to `c59`.
  - `question`: Chase's style. Short, casual, often vague, with synonyms instead of the Help's exact words.
  - `topics`: topic ids that answer the question.
  - `match`: `any` means one listed topic in the top 3 passes. `all` means every listed topic must be in the top 3.
  - `difficulty`: `easy`, `medium` or `hard`. Hard means a synonym, a vague wording or a question that spans two topics.
- `uncovered`: 10 questions the Help does not answer.
  - `id`: `u01` to `u10`.
  - `question`: the question.
  - `expected`: `"don't know"`. Corc must not answer with confidence. It shows the closest Help topics instead.

## Scoring (plan section 5, K1 item 8)

- Covered: pass when the expected topic is in the top 3. The target is at least 90 percent.
- Uncovered: pass when the result is the "don't know" path with the closest topics, never a confident answer.

## Rules for changes

- Add a question only with a topic check against the Help text.
- If a Help topic is added, renamed or removed, update `topic_ids` and the affected questions in the same commit.
