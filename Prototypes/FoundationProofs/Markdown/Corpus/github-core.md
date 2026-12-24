# Release Notes

The **catalog** exporter now handles _nested_ variants and `inline code`.

## Highlights

- Faster imports
- Cleaner diffs
- Task tracking:
  - [x] Parse headers
  - [ ] Map columns

1. Upload the file
2. Review the preview
3. Confirm the import

| Field | Status  |
|-------|---------|
| name  | mapped  |
| price | pending |

See the [migration guide](https://example.invalid/guide) for details.

![flow diagram](https://example.invalid/assets/flow.png)

> A quote.
>
> > A nested quote.

```swift
let total = items.reduce(0, +)
```

~~Deprecated~~ replaced by the new path.
