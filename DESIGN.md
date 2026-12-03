# Unifai Design System (`DESIGN.md`)

Incumbent native macOS SwiftUI + AppKit design language, extended with the approved **Direction 2: Cluster Constellations** surface for Account Tracking, Tagging & Billing Topology.

## 1. Visual World & Palette

| Token (`Palette`) | Dark Mode (Primary) | Light Mode | Role |
|---|---|---|---|
| `canvas` | `#09090A` | `#F4F4F6` | App shell & spatial canvas ground |
| `bar` | `#050506` / frosted capsule | `#FFFFFF` / frosted capsule | Floating capsule top nav |
| `surface` | `#141416` | `#FFFFFF` | Cards, wallet nodes, inspector dock |
| `raised` | `#1F1F23` | `#EDEDF1` | Interactive controls, pills, secondary buttons |
| `border` | `rgba(255,255,255,0.07)` | `rgba(0,0,0,0.07)` | 1px hairline container edges |
| `highlightRim` | `rgba(255,255,255,0.14)` | `rgba(255,255,255,0.8)` | Subtle 1px top highlight edge on elevated nodes |
| `accent` | `#7357FF` (deep `#5B3CF0`) | `#7357FF` | Primary brand violet, dashed sign-in identity wires (`#B2A0FF`) |
| `lime` | `#C8F542` | `#2E8B1F` (`positive`) | Primary CTA pill, active billing wires, live status dots |
| `warning` | `#FFA53D` | `#FFA53D` | Split-billing indicator, stale/attention badge |
| `negative` | `#FF5C5C` | `#FF5C5C` | Refunds / destructive actions |

- **Brand Gradients (`Palette.brand`):** Three-stop mid-dark gradients with film grain (`Grain`) and white circular LobeHub logo badges (`LogoCircle`) — reused inside Cluster Constellation node badges so every provider is recognizable in <200ms.
- **Strictly Prohibited (`TASTE.md`):** No neon outer glows, no blurry colored blobs, no red/green card outlines to signal state (selection uses crisp neutral elevated border `rgba(255,255,255,0.44)` + raised fill, while Bezier wires and small pills carry `#C8F542` / `#B2A0FF` color semantics), no overflowing text, no stacked PowerPoint boxes.

## 2. Typography (macOS Native SF Pro & SF Mono)

- **Display / Numbers:** SF Pro Display Bold/Heavy, `-0.03em` tracking, `.monospacedDigit()` (tabular numerals on every monetary figure and count).
- **Card / Node Titles:** `13pt` Semibold, `-0.015em` tracking, single-line truncation cleanly budgeted so amounts never wrap.
- **Island Eyebrows:** `10.5pt` Bold uppercase, `+0.08em` tracking, colored 7pt stack dot + tabular subtotal on right.
- **Identity / Rail Metadata:** `11pt` SF Mono (`monospaced`) for email addresses, handles (`@ailumidah`), Apple IDs, and billing rails.

## 3. Look Development (Cluster Constellations Canvas)

- **Canvas Ground:** `Palette.canvas` with an even `24pt × 24pt` subtle dot grid (`rgba(255,255,255,0.09)` dark / `rgba(0,0,0,0.08)` light, `1pt` radius) painted via native SwiftUI `Canvas`.
- **Spatial Composition (Direction 2 — Approved 2026-12-04):**
  - **Top Center Lens Switcher:** Floating pill capsule switching between `By Tag` (default — Tag Islands flanking the Identity & Billing Spine), `By Identity`, and `By Billing Rail`, plus quick tag/split filter toggle.
  - **Center Spine:** Elevated matte `#16161A` cards for **Billing Rails** (e.g., Apple App Store `kennykankush@gmail.com`) and **Sign-in Identities** (`hadidotmulia@gmail.com`, `kennykankush@gmail.com`, `@ailumidah`, etc.), showing live rollups and linked service chips.
  - **Flanking Tag Islands:** Soft translucent bordered regions (`rgba(255,255,255,0.025)` fill, `1pt` dashed `rgba(255,255,255,0.12)` stroke, `22pt` continuous radius) for each stack layer (`AI Brain`, `AI Dev Tools`, `Model APIs`, `Cloud & Infra`, `MCP & Tools`, `Media Gen`, plus user custom tags and `Untagged`). Each island displays its live monthly/credit rollup and holds compact brand-badged wallet nodes.
  - **Curved Bezier Tethers:** Drawn smoothly between the spine anchors and wallet nodes using SwiftUI `Canvas` with real anchored coordinates (`AnchorPreferenceKey`):
    - **Solid `#C8F542` (active) / subtle hairline (idle):** Billing rail / payer flow (*who pays*).
    - **Dashed `#B2A0FF` (active) / subtle violet (idle):** Sign-in identity (*who logs in*, visually highlighting split login vs billing!).
  - **Direct Manipulation:** Click any spine card or wallet node to isolate its full wiring (dimming unrelated nodes to `0.45` opacity, never vanishing); **drag-and-drop** any wallet node onto another Tag Island (or quick-assign from the dock) to tag/re-tag immediately; pan & zoom controls for large estates.
  - **Raycast-Style Bottom Floating Inspector Dock:** Compact `64pt` frosted capsule/rounded-18 dock pinned at bottom center showing the selected identity, rail, or wallet, split-billing status, inline quick-tag toggles, and one-click `Edit Wiring` / `Open Wallet` actions — keeping the entire horizontal canvas open.

## 4. Motion System (`motion-director` + `emil-design-eng`)

- **Motion Goal:** Confirm spatial wiring and island membership without delay or decorative bounce.
- **Stack:** Native SwiftUI transitions & spring physics (`Animation.snappy(duration: 0.22)` / `.easeOut(duration: 0.16)`).
- **Rules:**
  - Path highlight & dim transitions: `160ms ease-out` (opacity & stroke width only).
  - Lens switch (`By Tag` / `By Identity` / `By Rail`): `240ms snappy` smooth spring.
  - Dock appearance/swap: `180ms ease-out`, starting from `scale(0.98)` + opacity (never `scale(0)`).
  - Press feedback on pills/nodes: `scale(0.98)` on press (`120ms`).
  - Reduced Motion (`@Environment(\.accessibilityReduceMotion)`): replace position/scale springs with `150ms` opacity crossfades.
