# App Store listing

Source of truth for the App Store card and “What’s New” history. Copy into App Store
Connect when submitting; this folder is not part of the Xcode project and is outside the
CI path allowlists in `.github/workflows/`, so edits here do not start a build.

| | |
|---|---|
| App ID | `1535523842` |
| Bundle ID | `ru.artembolotov.RedCalendar-Woman` |
| Store (RU) | https://apps.apple.com/ru/app/id1535523842 |
| Store (EN) | https://apps.apple.com/us/app/id1535523842 |

## Layout

```
AppStore/
  listing/          # name, subtitle, description, keywords, promo — per locale
  release-notes/    # one file per shipped version + NEXT.md for the draft
```

## Before a release

1. Edit `listing/ru.md` and `listing/en.md` if the card itself changes.
2. Write the new notes in `release-notes/NEXT.md`.
3. On submit, rename `NEXT.md` → `X.Y.Z.md` and start a fresh `NEXT.md`.

Release-note history through `1.0` is in `release-notes/` (RU + EN from the public store).
