# Brand and graphic guidelines

> **DESIGN GUIDELINE.** This document captures the visual language already
> present in the Flutter client's current working tree: the explicit Material 3
> roles in `app/lib/theme.dart`, the generated onboarding SVG system, and the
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
| Semantic UI colours | `app/lib/theme.dart :: colorSchemeFor` | Use Material roles (`primary`, `error`, `onSurfaceVariant`) for controls and text. |
| Fixed meaning colours | `app/lib/theme.dart :: AppColors` | Nutrient meanings are stable across light/dark. |
| Decorative palette | `app/lib/theme.dart :: AppPalette` | Use for heroes, chips, confetti, and illustrations. |
| Illustration spec | `app/assets/illustrations/onboarding/README.md` | Keep every new SVG inside the documented canvas/stroke/palette rules. |
| Generated art | `preview-light.svg`, `preview-dark.svg`, `light/*.svg`, `dark/*.svg` | The 12 onboarding illustrations are the visual reference for new registration artwork. |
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

### 3.1 Core semantic roles

Use roles, not literal hex values, in Flutter controls.

| Role | Light | Dark | Where it belongs |
|---|---|---|---|
| Scaffold | `#F3F8F3` | `#101A14` | Page background behind cards and inputs. |
| Surface | `#FFFFFF` | `#16241B` | Cards, sheets, main panels. |
| Surface container low | `#FFFFFF` | `#1B2B21` | Filled text fields. |
| Surface container | `#F7FBF7` | `#22352A` | Nested groups. |
| Surface container high | `#EFF6F0` | `#2A4232` | Slightly raised sections. |
| Primary | `#2A7F4F` | `#8FC9A2` | Primary CTA, focus, selected states. |
| On primary | `#FFFFFF` | `#0E2A1A` | Text/icon on primary. |
| Primary container | `#DDEEDF` | `#24382B` | Icon tiles, soft active backgrounds. |
| On primary container | `#14402A` | `#DDEEDF` | Text/icon on primary container. |
| Secondary container | `#FBE3C8` | `#3A2F22` | Amber-toned supporting surfaces. |
| Tertiary container | `#F8CFC2` | `#3D2824` | Warning/caution surfaces. |
| On surface | `#14211A` | `#E6F0E8` | Headings and body copy. |
| On surface variant | `#52645A` | `#9BB0A2` | Helper and secondary copy. |
| Outline | `#7D9283` | `#6F8F78` | Input borders. |
| Error | `#C23B3B` | `#F08080` | Validation failures. |
| Error container | `#F8D7D4` | `#4A1F1F` | Error banners/chips. |

Rules:

- Primary action: `FilledButton` with `primary` / `onPrimary`.
- Secondary action: text/tonal button in `onSurface` / surface containers.
- Error: `error` for text/borders and `errorContainer` for surrounding fills.
- Pending is **not** error: use amber/blue informational accents, never red.
- Disabled registration is a normal off state: neutral outline and variant text.
- Verify all text at **4.5:1** and UI boundaries/icons at **3:1** in both themes.

### 3.2 Nutrient colours are reserved

`AppColors` fixes nutrient meaning across brightnesses:

| Meaning | Colour |
|---|---|
| Protein | `#1E88E5` |
| Carbs | `#FB8C00` |
| Fat | `#8E24AA` |
| Fibre | `#00897B` |
| Sugar | `#D81B60` |

Do not reuse these exact hues for registration, admin, or decorative icons. The
illustration palette uses adjacent decorative hues instead: blue `#4F8FD6`,
amber `#E0A21B`, purple `#8E5BB8`.

### 3.3 Decorative illustration palette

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

### 3.4 Usage ratio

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

- [ ] Light and dark variants use only the documented token pairs.
- [ ] Nutrient colours are not reused as decoration.
- [ ] Text uses `AppText.display` or `AppText.ui`.
- [ ] Buttons/inputs use the shared theme roles and radii.
- [ ] SVG is 240×240, flat, stroke 5, structurally paired.
- [ ] Artwork is `ExcludeSemantics`.
- [ ] Reduced motion stops all loops and transitions.
- [ ] Pending screen contains no email or final-success promise.
- [ ] Disabled screen contains no error styling.
- [ ] Layout checked at 390×844 with keyboard open and at ≥860 wide.
