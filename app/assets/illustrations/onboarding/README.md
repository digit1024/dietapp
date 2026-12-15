# Onboarding illustrations

Decorative hero artwork for the first-run wizard
([`docs/ONBOARDING.md`](../../../../docs/ONBOARDING.md) §4). Every screen has
one motif, drawn as a static, self-contained SVG in a light and a dark theme:
flat vector shapes only — no raster, no scripts, no animation.

## Files

| Illustration | Screen (ONBOARDING.md §4.1) | Contact-sheet label |
|---|---|---|
| `welcome_plate` | 0 Welcome | Welcome — plate |
| `goal_paths` | 1 Goal | Goal — paths |
| `sex_pair` | 2 Sex | Sex — pair |
| `age_cake` | 3 Age | Age — birthday cake |
| `safety_shield` | 4 Safety | Safety — shield |
| `height_ruler` | 5 Height | Height — ruler |
| `weight_scale` | 6 Weight | Weight — scale |
| `goal_weight_target` | 7 Goal weight | Goal weight — target |
| `pace_gauge` | 8 Pace | Pace — gauge |
| `activity_shoe` | 9 Activity | Activity — shoe |
| `diet_plate` | 10 Diet style | Diet — plate |
| `reveal_celebration` | 11 Reveal | Reveal — celebration |

- `light/<name>.svg`, `dark/<name>.svg` — the 12 illustrations in the two
  themes. A light/dark pair holds the same elements in the same order; only the
  colours differ (see the palette below).
- `preview-light.svg`, `preview-dark.svg` — contact sheets: all 12 illustrations
  of one theme, at 240 px each, on a 1100 × 850 canvas in a 4 × 3 grid with the
  labels above and a title. They are generated from the individual files for
  review only — never edit them by hand; regenerate them (see below) after
  editing an illustration.

## Drawing spec

- Canvas `viewBox="0 0 240 240"` with `width`/`height` of 240 — square, 1:1.
- Transparent background: no full-canvas rectangle. The soft coloured shape
  behind a motif belongs to the drawing (`fill-opacity="0.6"`), so the artwork
  sits on any surface colour.
- Every stroked element uses `stroke-width="5"`, `stroke-linecap="round"`, and
  `stroke-linejoin="round"`.
- Flat hex colours only: no gradients, filters, or masks. Shapes are `path`,
  `circle`, `ellipse`, `rect`, `line`, and `polygon`.

## Palette

A light colour and the dark colour beside it are the same role: the two files
of a pair differ only by these substitutions.

| Role | Light | Dark | Used for |
|---|---|---|---|
| Ink | `#14211A` | `#E6F0E8` | Every outline; pivot dots and detail strokes. Also fills the details that are white in the light theme (target ring, highlight dot, shield tick), keeping them bright in dark |
| Surface | `#FFFFFF` | `#16241B` | Plate, shield face, gauge dial, scale body |
| Muted ink | `#52645A` | `#9BB0A2` | Secondary lines: plate rim, ruler baseline |
| Green | `#2A7F4F` | `#8FC9A2` | Leaf, shield badge, left figure, "slow" gauge zone |
| Amber | `#E0A21B` | `#F2C45A` | Flame core, grains, "steady" gauge zone, sparkles |
| Coral | `#D9654B` | `#F09A85` | Tomato, heart, flame, "fast" gauge zone, sparkles |
| Blue | `#4F8FD6` | `#8DB4EA` | Candle, flag, ruler arrow, shield orbit, right figure |
| Purple | `#8E5BB8` | `#B98CD9` | Candle, confetti, sparkle |
| Green wash | `#DDEEDF` | `#24382B` | Soft fills: background shape, shoe upper, gauge base, scale display |
| Amber wash | `#FBE3C8` | `#3A2F22` | Soft fills: background shape, cake layer, scale feet |
| Coral wash | `#F8CFC2` | `#3D2824` | Soft fills: background shape, cake base, plate wedges |
| Blue wash | `#D6E6F5` | `#1E2C3A` | Soft fills: background shape |
| Purple wash | `#E7D9F3` | `#2E2438` | Soft fills: background shape |

## Usage in the app

- **Decorative only.** The artwork repeats what the step's heading and copy
  already say, so wrap it in `ExcludeSemantics`. The SVGs carry no `<title>`
  and must never be the only place a piece of information lives.
- **Size.** Keep it square (1:1): 96–160 logical pixels as the hero of a step on
  mobile, 160–220 on web. The 5-unit stroke scales to 2 px at 96 and 4.6 px at
  220; below 96 px the line work turns to mud.
- **Theme.** Load `light/` or `dark/` according to
  `Theme.of(context).brightness`. The pairs are structurally identical, so
  switching themes only swaps colours.
- **Animate in Flutter.** Fade or scale the widget in — for example with
  `TweenAnimationBuilder` or `AnimatedSwitcher`. Do not add SMIL (`<animate>`,
  `<set>`) or CSS animation inside the SVG: Flutter's SVG renderers ignore it,
  and a browser would not, so the result would depend on the renderer.
- **Reduced motion.** When `MediaQuery.disableAnimationsOf(context)` is true,
  show the illustration without a transition.
- **Bundling.** Flutter ships the folder only once it is listed under
  `flutter: assets:` in `app/pubspec.yaml`. List `light/` and `dark/` on their
  own — a directory entry does not include its subdirectories — which also
  keeps the contact sheets out of the bundle.

## Editing rules

- **No external references.** No `<image>`, `href`, or `xlink:href`; no web
  fonts; no CSS imports. An illustration must render from its own geometry.
- **No raster.** Vector shapes only — no embedded bitmaps and no `data:` URIs.
- **No animation inside the SVG.** No `<animate>`, `<set>`, or other SMIL
  elements, and no `<style>` blocks or CSS animation.
- Keep the light and dark file of a pair structurally identical, and stay
  within the drawing spec above.
- After an edit, regenerate the contact sheets and check that every SVG parses,
  has the expected `viewBox`, and contains none of the elements listed here.

## Regenerating the contact sheets

A sheet is a plain composition: each illustration's root `<svg>` is dropped and
its elements are wrapped in
`<svg x="…" y="…" viewBox="0 0 240 240" width="240" height="240">`.

- Canvas `viewBox="0 0 1100 850"`, filled with the background colour.
- Title at (34, 32), 18 px, weight 600: "Onboarding illustrations — light" or
  "Onboarding illustrations — dark".
- Cards in reading order, following the file table above. A 240 × 240 `rect`
  with `rx="16"` sits at `x = 34 + 264 · column` and `y = 46 + 266 · row`
  (column 0–3, row 0–2); the illustration goes on top of it and its label, at
  13 px, sits at `(x, y + 259)`.

| Sheet chrome | Light | Dark |
|---|---|---|
| Background | `#F3F8F3` | `#101A14` |
| Card | `#FFFFFF` fill, `#E3EBE4` 1 px stroke | `#16241B` fill, `#223228` 1 px stroke |
| Title | `#14211A` | `#E6F0E8` |
| Labels | `#52645A` | `#9BB0A2` |

The text is set in the `system-ui` font stack. It belongs to the sheet only,
never to an illustration.
