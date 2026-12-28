# ONBOARDING — first-run profile, goal, and plan (design)

> **IMPLEMENTED DESIGN.** This document specifies first-run setup: the body
> profile, the goal, the calorie and macro recommendation, the gate that sends
> un-onboarded accounts there, and what happens afterwards. Both halves are
> implemented: the FastAPI backend in `server/` and the Flutter client in
> `app/`.
>
> Companion to [REGISTRATION.md](REGISTRATION.md) (account lifecycle),
> [STACK.md](STACK.md) (conventions), and [DEPLOY.md](DEPLOY.md) (operations).

> **Update 2026-12-28 (owner decisions), replacing what differs below.**
> 1. **Consent first.** Before any body or health question the user sees an unticked
>    consent. The server stores its time and text version (`health_consents`, migration
>    0014) and answers 403 `health_consent_required` to preview, completion and update
>    without it. "Continue without a plan" finishes setup with default targets
>    (`POST /me/onboarding/skip`). Users with an older profile get a card on Today once
>    and keep their diary and plan meanwhile; only changing the plan needs the consent.
>    Withdrawing (Settings → Health data) deletes the profile and resets the targets.
> 2. **18 and over.** New and edited profiles need an age of 18 to 100. A stored
>    younger profile still shows its maintenance plan and can be deleted, but not
>    edited until the age is 18.
> 3. **"Prefer not to say"** (`not_disclosed`) answers the safety question. It gives the
>    maintenance plan: without the answer a calorie deficit cannot be assumed safe.

---

## 1. Goal and success metric

A new user reaches a concrete, personally calculated daily plan in about two
minutes and then logs a meal.

- **Primary metric:** first meal logged within 24 hours of account approval.
- **Secondary:** more than 80% of approved users complete onboarding; median
  completion under 3 minutes; per-step drop-off reviewed after launch.

The wizard finishing is not the win. The first meal is.

## 2. Principles

1. **Goal first.** It frames the questions and branches the flow: maintain
   skips goal weight and pace.
2. **One question per screen on phone.** On wide web layouts the same questions
   may be a two-column form with a live plan summary.
3. **Ask only what changes the number.** Sex, age, height, weight, activity,
   goal, pace, safety, and optional diet style. Nothing else.
4. **Required means required.** Sex has two options and no opt-out; the formula
   needs one of two constants. Safety answers also require an explicit choice.
5. **Resumable, not skippable.** Closing the app keeps a draft; the gate sends
   the user back. There is no "skip for now".
6. **The plan is the reward.** The final screen is a concrete plan with a date,
   not a settings form.
7. **Honest estimate.** Say the plan is an estimate and will be refined after a
   few weeks of logging.
8. **Safety over preference.** A safety flag always wins over a requested pace
   or a manually edited target.
9. **No paywall.** The full plan is visible and free — a differentiator for a
   self-hosted app.
10. **Sensitive data stays minimal.** Store flags and numbers, never free text;
    no health data in logs, analytics, or admin screens.

## 3. Account lifecycle and the gate

### 3.1 Lifecycle

Accounts are created by an admin or, when enabled, by self-registration. Either
way they are `pending` and cannot log in until approved (see REGISTRATION.md).
Onboarding therefore happens **after login**, never during registration.

```mermaid
flowchart LR
    R[Register / admin create] --> P[Pending]
    P -->|admin approves| A[Active]
    A -->|login| G{onboarding_completed_at?}
    G -->|NULL| O[Onboarding]
    O -->|Start tracking| T[Today]
    G -->|set| T
```

### 3.2 Stored state

Completion lives on **`users`**, as account metadata next to `approved_at`:

- `onboarding_completed_at` — nullable timestamp. `NULL` is the required
  "false by default"; a timestamp is "done" and records when.
- `onboarding_version` — integer. `0` = no v1 completion (never onboarded, or
  reset, or grandfathered legacy); `1` = completed v1. Future required questions
  bump it.
- The gate keys **only** on the timestamp. Version 0 with a timestamp means
  "legacy, completed before v1", never "not onboarded".

Plan inputs and metadata live on the **profile row** (see §7), including
`plan_formula_version` and `safety_flags`.

Why on `users`: the admin account list must show a setup status (§8.4). If the
flag lived on the profile, that list would have to read another user's profile,
breaking the "admin never sees user data" invariant and its route allowlist
test. As account metadata, it is selectable from `users` alone.

Completion is still one atomic write across `users`, profile, and
`user_settings`:

> completion timestamp + version + profile inputs + computed goals — all
> succeed, or none do.

A true flag with goals still at the defaults is the worst state: the user never
sees onboarding again and never gets a calculated plan.

### 3.3 Check and redirect

- Verify **after login and on every app start**, before the Today shell renders.
  No flash of the default calorie ring. The `users` row is already loaded at
  login, so this is cheap.
- Guard **all routes**, including web deep links (`/trends` must land in
  onboarding). The onboarding route itself is exempt.
- Preserve the originally requested route and return there after completion;
  otherwise a deep link silently loses its destination.
- On completion, **replace** the route so Back does not re-enter the wizard.
- Server is the source of truth; the client caches the flag for offline starts.

### 3.4 When it flips

Only on **"Start tracking"** at the plan reveal — the moment a concrete plan is
accepted:

- Reached the reveal but closed the app → still not onboarded; resume there.
- Answered everything but never accepted → not onboarded.
- "Adjust targets" edits are committed with the flag as custom values.
- Draft answers are local, keyed by user id, cleared on commit and on logout.
  If the server says onboarding is done (another device), discard the draft.

### 3.5 Failure and offline

| Server says | Cache | Network | Behavior |
|---|---|---|---|
| done | done | online/offline | Today |
| not done | not done | online | Onboarding |
| not done | not done | offline | "Connection needed to finish setup" screen |
| unknown (fetch failed) | done | offline | Today |
| unknown | not done/absent | offline | "Connection needed to finish setup" — never guess |
| unknown | any | online | Retry with an error state |

Unknown is not false. Do not dump a user into a wizard that cannot save.

### 3.6 Existing accounts — grandfathered

Existing accounts have no profile and would otherwise all be redirected,
interrupting people who already log meals on the defaults.

- One-time backfill sets `onboarding_completed_at` to the migration timestamp
  and `onboarding_version = 0` on `users`.
- They keep using Today immediately.
- Today shows a dismissible **"Personalize your targets"** card. Dismissal is
  stored per user so it does not nag.
- Opening the prompt runs the same onboarding prefilled; completing it sets the
  version to 1.
- New accounts are never grandfathered. Migration `0005` is a one-shot
  migration: its backfill predicate is not re-run, so accounts created after it
  always start at `NULL` / version 0.

### 3.7 Rollout switch

`ONBOARDING_REQUIRED` (environment flag, default on; implemented in
`server/app/config.py` and exposed by `GET /me/profile` as
`onboarding.required`) disables the redirect and the gate entirely if the flow
misbehaves. The personalize card and manual goals keep working. It is listed in
`.env.example` and documented in DEPLOY.md §10.

## 4. User journey

```mermaid
flowchart TD
    A[Welcome + units] --> B[Goal: lose / maintain / gain]
    B --> C[Sex]
    C --> D[Age]
    D --> S[Safety]
    S --> E[Height]
    E --> F[Current weight]
    F -->|lose or gain, no safety flag| G[Goal weight]
    G --> H[Pace]
    H --> I[Activity]
    F -->|maintain or safety override| I
    I --> J[Diet style optional]
    J --> K[Plan reveal]
    K -->|Start tracking| T[Today: log first meal]
    K -->|Adjust| K
```

12 screens including welcome and reveal when losing or gaining; 10 when
maintaining or when a safety flag applies. The progress indicator uses the
branch's real total.

Recomposition is not offered in v1; its value is reserved in the vocabulary
(see §7) so v2 needs no migration.

### 4.1 Screens

| # | Screen | Input | Validation | Default | Notes |
|---|---|---|---|---|---|
| 0 | Welcome | Units: metric / imperial | — | Locale; existing preference | "About 2 minutes. Every answer can be changed later." |
| 1 | Goal | Lose / Stay the same / Gain weight or muscle | One required | None | "We'll build your calories and macros around this." |
| 2 | Sex | Female / Male | One required, no skip | None | "Calorie needs differ by about 160 kcal. Used only for the estimate." |
| 3 | Age | Number | 18–100; store birth year | — | "Calorie needs drop slowly with age." |
| 4 | Safety | See §4.2 | Explicit choice | None | Shown after sex and age, before body data |
| 5 | Height | cm, or ft + in | 120–230 cm | Last used | Numeric keypad + slider |
| 6 | Weight | kg or lb | 30–300 kg | Last used | "A rough number is fine — you can update it later." |
| 7 | Goal weight | Slider + number | 30–300 kg; below current for lose, above for gain | Healthy-range midpoint; lose defaults to current − 5 kg if in range | BMI 18.5–24.9 band drawn on the slider; skipped for maintain and safety overrides |
| 8 | Pace | Slow 0.25 / Steady 0.5 / Fast 0.75 kg per week (0.5 / 1 / 1.5 lb) | One; unsafe options disabled with reason | Steady | Each card shows the resulting date: "≈ 1,720 kcal · goal around 12 May 2027" |
| 9 | Activity | 5 levels | One required | None | Concrete examples; "overestimating is the #1 reason targets feel too generous" |
| 10 | Diet style | Balanced / High protein / Lower carb / Vegetarian / Vegan | One or skip | Balanced | Optional; only changes the macro split |
| 11 | Reveal | — | — | — | Plan, "How we calculated this", "Adjust targets", "Start tracking" |
| 12 | Today, first run | — | — | — | Plan visible, highlighted "Log your first meal" |

The goal screen is the user's intent. If a safety flag applies, the effective
plan becomes maintenance and goal weight and pace are skipped; the reveal
explains the override. The intent is not silently shown as unchanged.

### 4.2 Safety screen

Shown once, after age (needs sex and age for branching), before height.

> **Before we build your plan**
> Is any of this true for you?
>
> - [ ] Pregnant or breastfeeding — only shown when sex is female
> - [ ] History of an eating disorder
> - [ ] None of these
>
> *This only changes whether we suggest a calorie deficit. It never blocks meal
> tracking. It stays in your own account — it is not shown in admin screens,
> logs, or analytics.*

- Required: Continue stays disabled until "None of these" or at least one flag
  is selected. "None of these" clears the others.
- No "prefer not to say": the answer drives a safety override, so it must be
  explicit. The estimate disclaimer covers the residual uncertainty.
- Age under 18 is derived, not asked, and applies the same maintenance
  override.

| Answer | Effective plan | Skipped | Reveal |
|---|---|---|---|
| Pregnancy / breastfeeding | Maintenance | Goal weight, pace | "We don't suggest a deficit during pregnancy or breastfeeding. Your clinician can advise on extra needs. You can still track meals." |
| ED history | Maintenance | Goal weight, pace | "We're not setting a calorie deficit. Support is available…" + localized resource |
| Under 18 | Maintenance | Goal weight, pace | "Calorie deficits aren't recommended at your age. A professional can help." |
| None | User's goal | No | Normal plan |

Flags combine; any flag triggers the override. Store flags as a small set of
enumerated values, never free text. They are visible only on the user's own
profile.

**Editing later (decided).** Safety answers are editable through Settings →
Your plan → Update plan, prefilled. A flag change always forces recalculation:
"Keep my custom targets" is not offered when a flag is set or cleared, because
a safety flag outranks a manual deficit. While a flag is set, manual target
editing is disabled with an explanation; clearing the flag re-enables it and
re-asks goal weight/pace if they were never captured. Safety edits never bump
`onboarding_version` — they are plan updates, not onboarding.

### 4.3 Activity

| Level | Factor | Description shown |
|---|---|---|
| Sedentary | 1.2 | Desk job, under 5,000 steps most days |
| Light | 1.375 | 1–3 workouts per week |
| Moderate | 1.55 | 3–5 workouts per week |
| Active | 1.725 | 6–7 workouts per week |
| Very active | 1.9 | Physical job, or two sessions a day |

No preselected default: this is the largest source of wrong targets and
deserves a deliberate tap.

### 4.4 Reveal

> **Your daily plan**
> **1,720 kcal** · 129 g protein · 170 g carbs · 58 g fat · 24 g fiber
> Lose 0.25 kg/week → 65 kg around **12 May 2027**
>
> *Based on your age, height, weight and activity. It's an estimate — your real
> burn may differ. We'll refine it after 2–3 weeks of logging.*
>
> [How we calculated this] [Adjust targets]
> **[Start tracking]**

- "How we calculated this" expands into a plain-language breakdown: BMR,
  activity factor, deficit, macro split.
- "Adjust targets" edits kcal and macros inline; edited values are marked
  custom and committed with the rest.
- The estimate disclaimer is mandatory: it justifies later recalculation.
- No account upsell, no paywall.

For a safety override, the same layout shows the maintenance numbers, no
projected date, and a short explanation above the plan.

### 4.5 Hand-off

- Land on Today with the plan ring populated and one nudge: **"Log your first
  meal"**.
- One optional hint about the weekly weigh-in.
- No tour or modal carousel.
- Ask for notification permission only after the first meal, never during
  onboarding.

## 5. Calculation

### 5.1 BMR — Mifflin-St Jeor

- Female: `10 × kg + 6.25 × cm − 5 × age − 161`
- Male: `10 × kg + 6.25 × cm − 5 × age + 5`

No neutral formula. The two constants differ by 166 kcal, which is why sex is
required.

### 5.2 Maintenance

`TDEE = BMR × activity factor`.

### 5.3 Goal adjustment

- Lose: deficit = rate × 7,700 ÷ 7. 0.25 kg/wk ≈ 275 kcal; 0.5 ≈ 550; 0.75 ≈ 825.
- Gain: surplus = 0.25 kg/wk ≈ 275 kcal; 0.5 kg/wk ≈ 550 kcal, capped at 500.
- Maintain: TDEE.
- Projected date = today + (kg to change ÷ effective rate) weeks. Show the date,
  not just the rate.
- The effective rate is recomputed after the caps; if 0.5 kg/wk is capped to a
  0.45 kg/wk deficit, the date reflects 0.45.

### 5.4 Caps, in order

| Rule | Value |
|---|---|
| Minimum daily calories | 1,200 female / 1,500 male |
| Maximum deficit | min(25% of TDEE, 750 kcal) |
| Maximum loss rate | 1% of body weight per week |
| Maximum surplus | 500 kcal |
| BMI < 18.5 with goal lose | Block; suggest maintain or gain |
| Goal weight below BMI 18.5 | Clamp the slider |
| Safety flag or age < 18 | Maintenance only; no deficit or surplus |

No "never below BMR" rule: at a low TDEE it blocks ordinary safe deficits. The
25% cap and the calorie floor do the safety work.

If the requested pace violates a cap, lower it and explain:

> 0.5 kg/week isn't recommended at your size. We've set **0.45 kg/week
> (~1,490 kcal)**.

### 5.5 Macros

1. Start from the diet-style preset as a share of target calories:

| Preset | Protein | Carbs | Fat |
|---|---|---|---|
| Balanced | 30% | 40% | 30% |
| High protein | 35% | 35% | 30% |
| Lower carb | 30% | 25% | 45% |
| Vegetarian / vegan | Balanced, with a protein-floor warning | | |

2. Reference weight: current weight; when BMI ≥ 30, use goal weight for loss,
   otherwise the weight at BMI 30.
3. Clamp protein to **1.6–2.2 g/kg** of reference weight. If the preset is
   below the floor, raise protein and take the difference from carbs; if above
   the ceiling, lower it and add to carbs.
4. Fat at least **0.8 g/kg** and at least 20% of calories; reduce carbs for it.
5. Fiber ≈ 14 g per 1,000 kcal. Sugar ≤ 10% of calories.
6. Round kcal to the nearest 10 and grams to the nearest whole gram.
7. If the constraints cannot fit (very low target, very high weight), keep the
   protein and fat floors, set carbs to the remainder if positive, and show a
   validation message rather than impossible macros.

Manual `targets` submitted with a safety flag or an age-under-18 override are
rejected with a 422 `safety_override_custom_targets`; the override always wins
over a manually edited deficit.

Output goes to the existing `user_settings` goal fields (kcal, protein, carbs,
fat, fiber, sugar).

**Recomp (v2, reserved).** Maintenance calories, protein 2.0–2.2 g/kg, fat
0.8–1.0 g/kg, carbs remainder, no rate or projected date; safety flags still
override to maintenance. The UI does not offer it in v1.

### 5.6 Worked example

Female, 32, 168 cm, 72 kg, light activity, goal 65 kg, 0.25 kg/week, balanced:

- BMR = 720 + 1,050 − 160 − 161 = **1,449**
- TDEE = 1,449 × 1.375 ≈ **1,992**
- Deficit 275 → 1,717 → **1,720 kcal**
- Protein 30% ≈ **129 g**, carbs 40% ≈ **170 g**, fat 30% ≈ **58 g**, fiber **24 g**
- 7 kg ÷ 0.25 = 28 weeks → date on the reveal

Server-side computation is authoritative at commit; the client may preview with
the same formula, but the commit recomputes and stores. This example is a fixed
test case on both sides.

## 6. Edge cases

| Case | Behavior |
|---|---|
| Sex refused | Cannot proceed; no third option, no skip |
| No scale | Accept an approximate number; mark the plan as an estimate |
| Unknown height | Not allowed; material to BMR |
| Goal weight direction wrong | Inline validation, not a blocked final screen |
| Gap < 1 kg | Default to slow; cap rate by the gap |
| Maintain | No goal weight or pace; reveal frames a ± range |
| Imperial units | Store metric canonically; convert only for display/input |
| Safety flag | Maintenance, no date, explanation; manual targets disabled while set |
| Safety flag set with custom targets | Forced recalculation; custom values replaced |
| Safety flag cleared | Re-ask goal weight/pace if never captured; manual editing re-enabled |
| High BMI | Protein based on the reference weight above, not raw current weight |
| Manual edits | Marked custom; recalculation must not silently overwrite |
| App closed mid-flow | Draft kept; still gated; resume at first unanswered step |
| Second device | Server flag wins; stale draft discarded |
| Fetch failure | Retry; unknown ≠ not onboarded |
| Admin/self-registered | Same gate; pending accounts cannot reach it |
| Grandfathered | Timestamp set, version 0; personalized prompt; no lockout |
| Goal changed later | Prefilled edit flow, not full onboarding |
| Reset setup | Clears profile + flag + goals; keeps meals; routes into onboarding |

## 7. Data model

### 7.1 Account metadata (`users`)

| Field | Notes |
|---|---|
| `onboarding_completed_at` | Nullable timestamp — the gate |
| `onboarding_version` | 0 = no v1 completion (never, reset, legacy); 1 = completed v1 |

Admin list derives setup status from these two fields only (see §8.4).

### 7.2 Profile record (one per user)

| Field | Notes |
|---|---|
| `user_id` | 1:1 with the account |
| `sex` | `female` / `male`; required for the plan |
| `birth_year` | Stored instead of a frozen age |
| `height_cm` | Canonical metric |
| `weight_kg` | Starting weight at onboarding |
| `activity_level` | 5-level enum |
| `goal_type` | `lose` / `maintain` / `gain` in v1; `recomp` reserved in the stored vocabulary |
| `plan_mode` | Effective mode; equals `maintain` when a safety override applies |
| `goal_weight_kg` | Nullable; only for lose/gain without an override |
| `goal_rate_kg_per_week` | Nullable; only for lose/gain without an override |
| `diet_style` | `balanced` / `high_protein` / `lower_carb` / `vegetarian` / `vegan` |
| `safety_flags` | Enumerated set: pregnancy/breastfeeding, ED history; empty = none |
| `safety_updated_at` | Nullable; support/explanation only, never shown to admins |
| `plan_formula_version` | Formula used for the stored targets |
| `personalize_prompt_dismissed_at` | Nullable; for the grandfathered prompt |
| `updated_at` | — |

`goal_type` ships with a DB constraint that already includes `recomp`; the v1
API and UI reject it with a validation error. v2 enables it without a
migration.

### 7.3 Goals (`user_settings`)

- Existing kcal / protein / carbs / fat / fiber / sugar columns.
- Add a `goals_source` marker: `calculated` / `custom` / `default` — so a
  recalculation can warn before replacing manual edits, and a reset can restore
  canonical defaults without pretending they were calculated.
- Body/health data is **not** added to the `preferences` JSONB allowlist.

Draft answers are local-only; no server-side drafts in v1. Weight history (a
separate table, later) enables adaptive TDEE and is not v1.

## 8. After onboarding

### 8.1 Settings → Your plan

- Shows goal, rate, profile summary, and current targets.
- **Update plan:** reruns only the relevant questions, prefilled (goal, goal
  weight, pace, activity, weight, safety). Does not touch the completion flag.
- **Edit targets manually:** the existing Goals screen; values become custom.
  Disabled while a safety flag is set, with an explanation.
- **Reset setup:** see §8.3.

Recalculation uses the stored profile; ask for a fresh weigh-in if the stored
weight is stale. Prompt when logged weight differs by about 2 kg, or after 3–4
weeks without a check-in. A manual edit never counts as a recalculation.
Grandfathered accounts recalculate only after completing the prefilled flow.

### 8.2 Version upgrades

Bump `onboarding_version` when a new required question ships. Affected users get
a short prefilled "update your plan" flow, not the full wizard. The gate keys on
the timestamp being null, never on the version, so a version bump never locks
anyone out. Legacy rows (version 0, timestamp set) are offered the upgrade
prompt rather than treated as un-onboarded.

### 8.3 Reset setup (v1)

Settings → Your plan → danger zone.

- Confirmation: "Reset setup? This removes your profile and current plan. Your
  meals stay. You'll set up again now."
- One transaction: delete the profile, set `onboarding_completed_at` NULL and
  `onboarding_version = 0`, restore goals to the server defaults with
  `goals_source = default`, clear the local draft.
- Meals, recipes, tokens, and the account itself are untouched.
- On success, replace the route with onboarding step 0 — do not wait for the
  next launch.
- On failure, stay in Settings, show the server error, and leave the previous
  state intact; no partial reset.
- Analytics: `onboarding_reset` with no payload.

### 8.4 Admin setup status (decided)

The admin account list gets a derived `setup` value:

| Value | Meaning |
|---|---|
| `pending` | Active account with no completion timestamp |
| `done` | Completion timestamp set, version ≥ 1 |
| `legacy` | Completion timestamp set, version 0 |

- It is account metadata only. The admin surface still never reads profiles,
  goals, measurements, safety flags, or diary content; the completion fields
  live on `users` precisely so this stays structurally true.
- No admin-initiated reset in v1. If added later, it is an audit-logged account
  action, not a profile read.

## 9. Accessibility, localization, privacy

**Accessibility**

- Every slider has a numeric input alternative; keyboard focus order follows
  the visual order.
- Pace cards expose the rate and projected date to screen readers in one label.
- Touch targets ≥ 48 dp; no color-only meaning for warning or selected states.
- Errors appear inline, focus moves to the field, and the message says what to
  do next.
- Respect reduced-motion; avoid auto-advance on slider release.

**Localization**

- All copy ships in English and Polish (the only supported languages).
- Parse decimal commas ("72,5") as well as dots; store canonical numbers.
- Localize units ("0.25 kg" / "½ lb"), dates, and numbers — never build
  sentences by concatenating translated fragments.

**Privacy**

- Body measurements and safety flags are sensitive: never sent to analytics,
  never written to request logs, never shown in admin screens.
- The admin `setup` column is the only onboarding-related data admins see.
- Drafts are keyed by user id and cleared on logout so a shared device does not
  leak answers.
- Self-hosted storage is the pitch; the onboarding copy should not undermine it.

## 10. Rollout and operations

- Ship behind `ONBOARDING_REQUIRED`; disabling it removes the redirect but not
  the data or the personalize prompt.
- The grandfather backfill is a one-time, idempotent migration on `users`: only
  accounts that existed before the release, version 0, completion timestamp
  set.
- Watch the funnel for a week before enabling the flag for every deployment;
  the backfill and the flag are independent.
- Support runbook: how to reset a user's onboarding (self-service Reset setup),
  and how to answer "why is my target lower than I asked" (caps).
- Registration copy should set expectations: after approval, a ~2 minute setup.

## 11. Quality bar

Fixed test cases:

1. Female worked example → 1,720 kcal, 129/170/58, fiber 24.
2. Male equivalent → constants differ by 166 kcal.
3. Sedentary low TDEE → floor clamp, slower effective pace shown.
4. 0.75 kg/week → 25%/750 deficit cap, corrected rate and date.
5. Goal BMI 18.4 → clamped to 18.5.
6. Unit round-trip 72 kg ↔ 158.7 lb → identical plan.
7. Macro grams' calories within ±20 kcal of the target after rounding.
8. Maintain path skips goal weight and pace.
9. Safety flag path → maintenance, no date, explanatory reveal.
10. Safety flag edit → forced recalculation; manual target editing disabled.
11. Clearing a flag → goal weight/pace asked when absent.
12. Reset → profile deleted, timestamp NULL, goals default, meals intact,
    route to onboarding; failure leaves state intact.
13. Gate: null → onboarding; set → Today; offline matrix rows.
14. Legacy (timestamp set, version 0) → Today + prompt, not onboarding.
15. Admin list `setup` values; no profile field exposed.
16. `recomp` rejected by the v1 API (422) but allowed by the DB constraint.
17. Deep link → onboarding → original destination.
18. Grandfathered → Today + card; dismissal persists.
19. Mid-flow kill → draft resumes, still gated.
20. Second device → server wins, draft discarded.
21. Polish decimal comma parses.

## 12. Analytics

Events: `onboarding_started`, `step_viewed`, `step_completed`,
`onboarding_abandoned` (with step), `plan_generated`, `targets_edited`,
`onboarding_completed`, `onboarding_reset`, `first_meal_logged`.

Track completion rate, median time, per-step drop-off (watch sex, safety,
activity), share of users who edit targets (a high share means the
recommendation is off), first meal within 24 h, and grandfathered users who
complete the personalize prompt. No body values or safety flags in event
payloads.

## 13. Locked decisions

- Goal-first order; maintain skips goal weight and pace.
- Sex required, two options, no opt-out.
- Safety screen included; any flag or age < 18 forces maintenance, no date.
- Safety answers editable via Update plan; flags beat custom targets; forced
  recalculation on flag change.
- Diet style optional in v1.
- Gate on nullable `onboarding_completed_at` plus `onboarding_version`, stored
  on `users`; server truth, cached client-side.
- Flag flips only on "Start tracking", atomically with profile and goals.
- Existing accounts grandfathered with version 0 and a dismissible prompt.
- Admin account list shows `setup: pending / done / legacy`; never profile data.
- Recomposition is reserved in the stored vocabulary for v2; hidden in v1.
- Reset setup ships in v1.
- One question per screen on phone; responsive form on web.
- No paywall, no skip, resumable drafts.
- Server-authoritative calculation at commit.

**Follow-ups (non-blocking):** exact v2 recomp targets; whether admins get a
reset action.

## 13a. Known deviations in the shipped implementation

The implementation is intentionally honest about these differences from the
design above:

- **Goal BMI below 18.5 is rejected, not clamped.** Both halves reject it:
  the server answers 422 and the client blocks inline. No clamped goal value is
  invented on either side.
- **Resume returns to the first unanswered question.** Drafts are kept in the
  client and reopening the flow resumes at `_resumeIndex`, not at Welcome.
- **Update plan walks all steps prefilled.** It does not restrict the walk to
  only the "relevant" questions after the first completion.
- **Manual goal edits are preserved by a fresh profile read.** Update plan
  refreshes the profile before prefilling, so a user's manually edited goals
  are not silently lost by the prefill.
- **Polish localization and analytics events are not shipped in this change.**
  The `onboarding_*` event list in §12 and the Polish copy in §9 are design
  targets only for now.
- **The Today "Log your first meal" nudge is not shipped in this change.**
  Landing on Today works, but the first-run nudge described in §4.5 is not
  present.
- **Legacy prompt dismissal is local-only.** `personalize_prompt_dismissed_at`
  exists in the schema, but the v1 API does not write it; the client stores the
  dismissal locally.

## 14. Out of scope for v1

- Recomposition goal (reserved, not offered).
- Allergies, dietary restrictions, and food filters (logging concern, not target
  calculation).
- Meal timing, intermittent fasting, meals-per-day.
- Generated meal plans or recipes.
- Adaptive TDEE from weight trends (later; the estimate disclaimer anticipates
  it).
- Weight-history charts and trends.
- Social features and a paywall.

## Appendix A — where this lands

- **Server:** completion fields on `users`; a new profile domain next to
  `user_settings` (pure-ish functions, own-surface `/me` routes, no admin
  surface); a migration adding the profile record and the `recomp` constraint;
  completion writes `users` + profile + goals atomically. Follow STACK.md
  layering and naming (`snake_case` wire, bare objects).
- **Admin:** the account list expands its `users` select with the two completion
  fields; no profile join. The route allowlist test stays unchanged.
- **Client:** `features/onboarding/` with its provider; the gate in the router;
  profile cache alongside the existing settings cache; splash while the gate
  resolves.
- **Docs:** add `ONBOARDING_REQUIRED` to `.env.example` and DEPLOY.md when the
  flag exists.