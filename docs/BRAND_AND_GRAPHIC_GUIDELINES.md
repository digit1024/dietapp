# Brand and graphic guidelines

> **DESIGN GUIDELINE.** This document captures the visual language already
> present in the Flutter client's current working tree: the colour themes in
> `app/lib/core/theme/color_theme.dart`, the generated onboarding SVG system, and the
> login screen's icon treatment. It is the design source for the registration UI
> and admin registration control. It does **not** describe server behaviour.
>
> Companion to [REGISTRATION_FLOWS.md](REGISTRATION_FLOWS.md),
> [REGISTRATION.md](REGISTRATION.md), and [ONBOARDING.md](ONBOARDING.md).

---

## 1. Brand character

Diet Tracker is a calm, self-hosted health tool. Its visual tone should feel:

- **Grounded, not clinical:** green is the anchor, but warm amber/coral accents
  keep it human and food-adjacent.
- **Friendly, not playful to a fault:** rounded shapes and soft washes create
  warmth; illustrations support the message instead of performing it.
- **Honest:** artwork never promises a result or an action the product does not
  perform. A pending account is not a completed account; no email is sent.
- **Quiet around data:** forms, tables, and macro numbers sit on clean surfaces.
  Decorative colour belongs in hero areas and icons, not behind dense text.

The existing theme already defines the identity; do not invent a second one.

---

## 2. Source of truth

| Layer | Source | Rule |
|---|---|---|
| Colour themes | `app/lib/core/theme/color_theme.dart :: ColorTheme` | 13 themes, each light, dark and pure black. Use Material roles (`primary`, `error`, `onSurfaceVariant`) for controls and text, never a literal colour. |
| Component styles | `app/lib/theme.dart :: themeData` | Set colour AND font on every text style given to a component theme: it inherits neither. |
| Fixed meaning colours | `app/lib/theme.dart :: DataColors` | `scheme.protein`, `.carbs`, `.fat`, `.fiber`, `.withinGoal`, `.overGoal`, `.track`. Same hue in every theme, lighter in dark mode. |
| Decorative palette | `app/lib/theme.dart :: AppPalette` | Heroes, confetti and illustrations. Its green and ink come from the active theme. |
| Illustration spec | `app/assets/illustrations/onboarding/README.md` | Keep every new SVG inside the documented canvas/stroke/palette rules. |
| Recoloured art | `app/lib/widgets/themed_artwork.dart` | SVGs are drawn in the Garden tokens of §3.4 and repainted at run time. |
| Type | `app/lib/theme.dart :: AppText` | Only `display` (headings/numbers) and `ui` (everything else). |

```mermaid
flowchart TB
    T[Theme tokens] --> UI[Semantic UI<br/>buttons, fields, text]
    T --> P[AppPalette<br/>decorative art]
    P --> A[Onboarding SVGs<br/>light + dark pairs]
    A --> R[Registration artwork<br/>same system, new iconography]
    UI --> F[Registration screens]
    R --> F
```

---

## 3. Colour system

### 3.1 Themes

The user picks mode (auto, light, dark), a colour theme and, for dark mode, pure black
(AMOLED) in **Settings → Appearance**. The choice is stored with the account
(`theme_mode`, `color_theme`, `pure_black`) and on the device.

| Theme | Seed | Made by |
|---|---|---|
| **Garden** (default) | `#2A7F4F` | hand-tuned, Diet Tracker's own |
| Lagoon | `#00677F` | hand-tuned, from Luna |
| Ocean | `#1565E0` | seed, vibrant |
| Midnight | `#3F51B5` | seed |
| Aurora | `#7C3AED` | seed, vibrant |
| Orchid | `#B5179E` | seed, vibrant |
| Rose | `#C2416B` | seed |
| Ember | `#E5391B` | seed, vibrant |
| Honey | `#E0A100` | seed, vibrant |
| Forest | `#2E7D32` | seed |
| Mint | `#00A884` | seed |
| Mocha | `#7B5236` | seed |
| Graphite | `#6B7280` | seed, monochrome with soft grey containers |

Twelve of them are the Luna app's themes, with the same names and seeds (LunaAI,
`mobile_app/lib/core/theme`, MIT like this project, same author). **Names are stored data:
never rename one.** A new theme goes into `ColorTheme`, `PREFERENCE_ENUMS` and
`PreferencesIn` in one commit; tests compare them and check its contrast.

### 3.2 Layers and roles

Every theme has the same layers. Garden's values:

| Role | Light | Dark | Where it belongs |
|---|---|---|---|
| `surfaceDim` | `#F0F6F1` | `#0F1311` | The page **and the app bar**, so the bar is never a strip of its own. |
| `surface` | `#FFFFFF` | `#0F1311` | Rail and bottom bar, each with a hairline edge. |
| `surfaceContainerLow` | `#FFFFFF` | `#1E2421` | Cards (with an `outlineVariant` hairline) and filled inputs. |
| `surfaceContainer` | `#F5FAF6` | `#242A27` | Menus. |
| `surfaceContainerHigh` | `#ECF3ED` | `#2C332F` | Dialogs. |
| `track` | derived | derived | The empty part of rings and bars. |
| Primary / on primary | `#237346` / `#FFFFFF` | `#7FDBA1` / `#00391C` | Main button, focus, rings, key numbers. |
| Primary container / on it | `#D5EBDA` / `#0F3A24` | `#1D5234` / `#C4F3D3` | **Selected** items everywhere, icon tiles. |
| Secondary container / on it | `#FBE3C8` / `#5A3410` | `#573A1C` / `#FFDDBE` | Notes, tonal buttons. |
| Tertiary container / on it | `#F8CFC2` / `#6B2616` | `#6B3223` / `#FFDAD0` | Caution. |
| On surface | `#14211A` | `#E3E8E4` | Headings and body. |
| On surface variant | `#46564C` | `#BDC8C0` | All secondary text and icons. |
| Outline | `#6C7D72` | `#89958D` | Borders of controls. **Never text.** |
| Outline variant | `#C6D3C9` | `#454E49` | Hairlines. |
| Error | `#B3302F` | `#FFB4AB` | Failures, destructive actions, over the goal. |

Rules:

- Dark mode is near-black with a hint of the theme's hue. The colour one notices is the
  accent, not the background.
- Pure black makes page, rail and bar `#000000` and darkens raised surfaces by 40 %.
- On a container colour, text uses the matching `on…Container` role, not
  `onSurfaceVariant`.
- Primary action: `FilledButton`. Secondary: text or tonal button.
- Pending is **not** error: use amber/blue informational accents, never red.
- Disabled registration is a normal off state: neutral outline and variant text.
- State is never colour alone. In red themes the error colour resembles the primary one,
  so an over-goal day in Week is an **outlined** bar.

**Contrast.** `app/test/theme_test.dart` checks every painted pair in all 13 themes ×
light, dark and pure black: 4.5:1 for text, 3:1 for icons, outlines and filled progress.
Add new pairs there. The lowest values today:

| Pair | Lowest | In |
|---|---|---|
| Snack bar action (text, needs 4.5) | 4.69 | garden dark |
| Nutri-Score a (text, needs 4.5) | 4.80 | all |
| Carbs chip letter (text, needs 4.5) | 4.81 | garden light |
| Protein chip letter (text, needs 4.5) | 4.84 | garden light |
| Link on dialog (text, needs 4.5) | 5.15 | garden light |
| Fiber bar on track (graphic, needs 3) | 3.64 | garden dark |
| Day dot over goal (graphic, needs 3) | 3.82 | graphite light |
| Outline on page (graphic, needs 3) | 3.98 | garden light |
| Protein bar on track (graphic, needs 3) | 4.02 | garden dark |
| Fat bar on track (graphic, needs 3) | 4.18 | garden dark |

Print the whole table with
`flutter test test/theme_test.dart --dart-define=CONTRAST_TABLE=true`.

### 3.3 Nutrient colours are reserved

| Meaning | Light | Dark |
|---|---|---|
| Protein (blue) | `#1565C0` | `#64B5F6` |
| Carbs (orange) | `#A34F00` | `#FFB74D` |
| Fat (purple) | `#8E24AA` | `#D59FE0` |
| Fibre (teal) | `#00695C` | `#4DB6AC` |
| Day within goal | `#2E7D32` | `#7CD88F` |
| Day over goal | `#B26A00` | `#FFB74D` |

They do not change with the colour theme. Do not use them for registration, admin or
decoration.

### 3.4 Decorative illustration palette

The values the SVG files are drawn in. At run time ink, muted ink, green, green wash and
the paper (white / `#16241B`) are replaced by the active theme's roles.

| Role | Light | Dark |
|---|---|---|
| Ink | `#14211A` | `#E6F0E8` |
| Muted ink | `#52645A` | `#9BB0A2` |
| Green | `#2A7F4F` | `#8FC9A2` |
| Amber | `#E0A21B` | `#F2C45A` |
| Coral | `#D9654B` | `#F09A85` |
| Blue | `#4F8FD6` | `#8DB4EA` |
| Purple | `#8E5BB8` | `#B98CD9` |
| Green wash | `#DDEEDF` | `#24382B` |
| Amber wash | `#FBE3C8` | `#3A2F22` |
| Coral wash | `#F8CFC2` | `#3D2824` |
| Blue wash | `#D6E6F5` | `#1E2C3A` |
| Purple wash | `#E7D9F3` | `#2E2438` |

A light/dark pair keeps identical geometry; only these substitutions change.
Never “darken the light SVG” with a filter.

### 3.5 Usage ratio

Apply a loose **60 / 30 / 10** rule:

1. ~60% scaffold and surface.
2. ~30% container/soft washes.
3. ~10% primary and accent colour.

On form screens, the accent budget is mostly the CTA and focus ring. On hero or
pending screens, the illustration may carry more colour, but the text remains on
a plain surface.

---

## 4. Typography

- `AppText.display`: headings and numbers only. Default size 32, weight 700,
  line height 1.15, tabular figures.
- `AppText.ui`: labels, body, helper and button copy. Default size 14.
- Title on compact auth screens: display size ~30.
- Body/helper copy: 13–14; avoid below 12.
- Buttons: 15, weight 600, from the filled-button theme.
- Keep text colour inherited unless the colour carries meaning.

Do not introduce a third text style family.

---

## 5. Shape and layout

| Element | Radius / size |
|---|---|
| Card / sheet body | 16 (`AppColors.radius`) |
| Filled input | 12 |
| Filled button | 14 |
| Bottom sheet top | 20 |
| Login icon tile | 64×64, radius 20 |
| Minimum button height | 48 |
| Minimum icon button target | 48×48 |

Layout:

- Use `SafeArea` on auth screens.
- Constrain form width to ~400 on phone.
- From 860 px a rail replaces the bottom bar. Content is centred in the space beside it,
  at most 1000 px wide. Screens above the navigation use `PageFrame` (760 px).
- On wide layouts (≥860), place hero and content side by side; keep the hero
  visually secondary to the task.
- When the keyboard opens, shrink or drop the hero so the CTA stays visible.
- Do not layer inputs over decorative artwork or soft shapes.

---

## 6. Illustration rules

Any new registration SVG must follow the onboarding drawing spec:

- Square canvas `viewBox="0 0 240 240"`, width/height 240.
- Transparent background; no full-canvas rectangle.
- Soft coloured circle behind the motif, `fill-opacity="0.6"`.
- Every stroke uses `stroke-width="5"`, `stroke-linecap="round"`, and
  `stroke-linejoin="round"`.
- Flat hex fills only: no gradients, filters, masks, CSS, or SMIL.
- No external references, raster images, web fonts, or embedded `data:` URIs.
- Light and dark files are structurally identical.
- Keep artwork decorative and wrap it in `ExcludeSemantics` in Flutter.

Sizes:

- 96–160 logical px as a mobile hero.
- 160–220 on web/desktop.
- Below 96 px the 5-unit stroke becomes muddy.
- Existing onboarding hero sizing caps artwork at 200 px and ring at 260 px.

---

## 7. Motion language

| Motion | Duration | Use |
|---|---|---|
| Content switch | 280 ms fade + 24 px slide | Step/state changes. |
| Hero artwork crossfade | 320 ms | Swap illustration. |
| Progress fill | 250 ms | Wizard progress only. |
| Press scale | 150 ms, 0.98 | Selection cards. |
| Drift | 24 s reverse loop | ±5 px and 1.00–1.02 scale. |
| Ring rotation | 60 s loop | Slow ambient motion. |
| Confetti | 900 ms, one-shot | True completion moments only. |

Rules:

- Animate in Flutter, never inside the SVG.
- Under `MediaQuery.disableAnimationsOf(context)`, set durations to zero and
  stop looping controllers.
- Pause tickers when offstage via `TickerMode`.
- Do not use confetti for registration or pending approval.

---

## 8. Registration-specific iconography

### 8.1 Login entry icon

Use `person_add_alt` or `how_to_reg` at 20–24 px inside a 64×64
primary-container tile with radius 20. Sign-in remains the primary action;
registration entry is a secondary text/icon button.

### 8.2 Pending approval hero

Recommended motif: **user outline + clock/hourglass + small shield**.

- User outline: the account request.
- Amber clock/hourglass: waiting for approval.
- Green shield: account held safely.
- Blue or green soft wash: calm informational background.
- Optional amber/purple sparkle: warmth only.

Avoid:

- A large green checkmark, which implies approval.
- An envelope as the primary motif, which implies an email was sent.
- Confetti.
- “Verified” badges.

### 8.3 Disabled registration state

Use a neutral lock or power-off icon in `onSurfaceVariant` inside a surface
container. Do not use error red; nothing failed because of the user.

---

## 9. Accessibility

- Decorative art is excluded from semantics; the heading and body carry meaning.
- State is never colour-only: pair colour with icon and text.
- Every icon button has a tooltip and semantics label.
- Password visibility control exposes its current action.
- Errors are announced and paired with the relevant field.
- Maintain reduced-motion behaviour exactly as onboarding does.
- Keep touch targets at least 48×48.

---

## 10. Review checklist

Before shipping a registration or admin visual change:

- [ ] Looked at in Garden and one other theme, in light, dark and pure black
      (`app/tool/theme_shots.dart` renders all main screens).
- [ ] New colour pairs are in `theme_test.dart`.
- [ ] SVG light and dark variants use only the documented token pairs.
- [ ] Nutrient colours are not reused as decoration.
- [ ] Text uses `AppText.display` or `AppText.ui`.
- [ ] Buttons/inputs use the shared theme roles and radii.
- [ ] SVG is 240×240, flat, stroke 5, structurally paired.
- [ ] Artwork is `ExcludeSemantics`.
- [ ] Reduced motion stops all loops and transitions.
- [ ] Pending screen contains no email or final-success promise.
- [ ] Disabled screen contains no error styling.
- [ ] Layout checked at 390×844 with keyboard open and at ≥860 wide.
