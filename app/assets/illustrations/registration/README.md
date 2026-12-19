# Registration illustrations

Decorative hero artwork for the registration flow
([`docs/REGISTRATION_FLOWS.md`](../../../../docs/REGISTRATION_FLOWS.md)).
Every asset follows the onboarding drawing spec
([`../onboarding/README.md`](../onboarding/README.md)) and the palette in
[`docs/BRAND_AND_GRAPHIC_GUIDELINES.md`](../../../../docs/BRAND_AND_GRAPHIC_GUIDELINES.md):
static, self-contained SVG, flat vector shapes only — no raster, no scripts,
no animation inside the SVG.

## Files

| Illustration | Screen / state |
|---|---|
| `account_pending` | **Approval pending** result screen (REGISTRATION_FLOWS.md §5) |

- `light/account_pending.svg`, `dark/account_pending.svg` — one illustration in
  the two themes. The pair holds the same elements in the same order; only the
  documented colour substitutions differ (palette table below).

## `account_pending`

- **Paths:** `light/account_pending.svg`, `dark/account_pending.svg`.
- **Screen / state:** the single "Approval pending" screen, used for both
  entry points in REGISTRATION_FLOWS.md §5:
  1. after a successful registration (`201 pending`);
  2. after a correct-password login that returns `account_pending` (`403`).
  The copy differs per entry point; the artwork is shared. It is **not** for
  the disabled-registration screen, the suspended state, or any success state.
- **Motif meaning:**
  - *User outline* (head + shoulders, surface fill, ink outline): the account
    request that was received.
  - *Amber hourglass* (amber-wash glass, amber sand and falling grain):
    waiting for an administrator to approve. Time is passing; nothing is
    finished yet.
  - *Small green shield* (plain, no tick, no badge): the account is held
    safely while it waits.
  - *Blue soft wash circle + faint green orbit ring*: calm, informational
    background — pending is not an error.
  - *Tiny amber sparkle, purple dot, green dot*: warmth only, same corner-dot
    convention as the onboarding set.
- **What it must never imply:** no envelope (no email is sent), no large green
  checkmark, no "verified" badge, no confetti. The shield is deliberately
  empty. The heading and body copy carry the actual state.
- **Recommended rendered size:** square (1:1), 96–160 logical px as the mobile
  hero, 160–220 on web/desktop. Below 96 px the 5-unit stroke turns muddy.
  Shrink or drop the hero when the keyboard opens, as on the auth screens.
- **Light/dark pairing:** load `light/` or `dark/` according to
  `Theme.of(context).brightness`. The files are structurally identical, so a
  theme switch only swaps colours. Never filter or darken the light file.
- **Semantics:** decorative only — wrap the widget in `ExcludeSemantics`. The
  SVG carries no `<title>` and must never be the only place information lives.
  State colour is never colour-only: the screen pairs the amber/green accents
  with the heading, body copy, and the "Back to sign in" action.
- **Motion:** animate in Flutter only (e.g. a 320 ms `AnimatedSwitcher`
  crossfade when entering the state). No SMIL or CSS inside the SVG. Under
  `MediaQuery.disableAnimationsOf(context)`, show the illustration without a
  transition and run no loops. No confetti on this screen, ever.

## Drawing spec (inherited from onboarding)

- Canvas `viewBox="0 0 240 240"`, `width`/`height` 240.
- Transparent background; no full-canvas rectangle. The soft blue circle
  behind the motif is part of the drawing (`fill-opacity="0.6"`).
- Every stroked element: `stroke-width="5"`, `stroke-linecap="round"`,
  `stroke-linejoin="round"`.
- Flat hex fills only; shapes are `path`, `circle`, and `line`. No gradients,
  filters, masks, CSS, SMIL, raster embeds, external references, or `data:`
  URIs.

## Palette substitutions used by this pair

Only these documented role pairs differ between the two files:

| Role | Light | Dark | Used for |
|---|---|---|---|
| Ink | `#14211A` | `#E6F0E8` | All outlines: figure, hourglass frame and glass, shield |
| Surface | `#FFFFFF` | `#16241B` | User head and shoulders fill |
| Green | `#2A7F4F` | `#8FC9A2` | Shield fill, orbit ring, corner dot |
| Amber | `#E0A21B` | `#F2C45A` | Hourglass sand, falling grain, sparkle |
| Blue wash | `#D6E6F5` | `#1E2C3A` | Background circle |
| Amber wash | `#FBE3C8` | `#3A2F22` | Hourglass glass fill |
| Purple | `#8E5BB8` | `#B98CD9` | Corner dot |

Nutrient colours (`AppColors`) are not used anywhere in this artwork.

## Bundling — wiring for `coder`

Flutter ships the folder only once it is listed under `flutter: assets:` in
`app/pubspec.yaml`. Register the two theme directories separately (a directory
entry does not include its subdirectories), mirroring the onboarding entries:

```yaml
flutter:
  assets:
    - assets/illustrations/registration/light/
    - assets/illustrations/registration/dark/
```

Do not register the `registration/` parent directory itself; keep any future
preview/contact sheets out of the bundle. The designer does not edit
`pubspec.yaml` — this change belongs to `coder`.

## Editing rules

- Keep the light and dark file structurally identical; change only the palette
  substitutions above.
- Stay inside the drawing spec; no new visual language.
- After an edit, check that both SVGs parse, keep the 240×240 `viewBox`, and
  contain none of the forbidden elements (gradients, filters, masks, `<style>`,
  SMIL, `<image>`, `href`, `data:`).
