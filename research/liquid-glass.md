# Liquid Glass on Serena

## Public contract

The [SwiftUI guide](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)
and the public SwiftUI and SwiftUICore interfaces in the macOS 27.2 SDK define the source
surface. Serena uses its own `Color`, `Shape`, `Namespace.ID`, `ButtonStyle`, and logical
`Float` coordinates. The public module has no dependency on an Apple UI framework.

| SwiftUI call | Serena behavior |
| --- | --- |
| `glassEffect(_:in:)` | Regular glass in a capsule by default. The surface follows the padded view. |
| `Glass.regular`, `.clear`, `.identity` | Diffuse, transparent, or bypass the surface entirely. |
| `tint(_:)`, `interactive(_:)` | Optional pigment and pointer lighting. |
| `GlassEffectContainer(spacing:)` | Scope for proximity, explicit unions, and transition peers. Spacing is an optical distance. |
| `glassEffectUnion(id:namespace:)` | Compatible outlines with one key span the bounds of their members. |
| `glassEffectID(_:in:)` | Identify a material independently of view identity. A typed nil clears inherited metadata. |
| `glassEffectTransition(_:)` | Match nearby geometry, materialize in place, or suppress the glass transition. |
| `buttonStyle(.glass)`, `.glass(_:)`, `.glassProminent` | Use the button's action, role, focus and disabled state. The prominent style uses the action tint. |
| `buttonBorderShape(_:)` | Select automatic, capsule, circle, or rounded rectangle outlines. |

[Matched geometry](https://developer.apple.com/documentation/swiftui/glasseffecttransition/matchedgeometry)
uses a neighbor within the spacing threshold, including equality. Match IDs by concrete
type and equality in the same namespace. A replacement across structural paths follows
the departing surface. Materialization fades content while changing the intensity and
blur of the lens. An explicit view transition owns its animation when supplied.
Reduce Transparency uses an opaque fallback and emits no backdrop read. Reduce Motion
suppresses the geometry handoff.

## Optical model

The Metal pass reads the scene at the surface's draw position. Both sharp and blurred
samples come from that backdrop, so text drawn on top stays sharp. The signed distance
to the surface supplies coverage, the inner bevel and the offset shadow. A finite
difference of that field gives the local orientation. A circular bevel profile and
Snell's law with an index of 1.48 give a bounded displacement along the inward normal.
Larger lenses have more optical depth. A slight separation of the red and blue samples
follows the displacement. Directional edge light and grazing reflection preserve
the outline. Regular glass adapts its pigment and shadow to the underlying light.
Clear glass transmits more of the sharp sample. All passes operate on premultiplied
linear RGBA and clamp output color to coverage.

The two-scale sampling approach is consistent with
[Glassloom's published calibration experiments](https://github.com/cloakyard/glassloom/blob/552c76bc23362c19cf3a3df34f1383660acebb32/docs/research.md).
Serena's optics are independently implemented in Metal, WGSL and the CPU evaluator.
Their calibration target is consistent output across Serena renderers. There is no
claim of pixel equivalence to Apple's private compositor.

## Geometry and cost

Each smooth group uses one effect payload. The existing uniform arena stores three
vectors per member for bounds, signed radii and tint. With separation `g`, the midpoint
distance of a pair of parallel faces is `g / 2 - k / 4`. Setting `k = 2 * spacing` makes
the join start at the requested separation. Each member uses a lane of `bars0` or
`bars1` in the glass payload to reduce its own smoothing near another center. This
prevents a bulge at the start of a morph without breaking the bridge to a third lens.
Explicit unions directly extend a single
analytic shape. Their members retain independent actions and hit regions.

A smooth pass holds up to eight members. Layer boundaries, clips and differing chrome
can require separate passes. Arbitrary paths use the existing shape mask with a
rectangular optical field. Full path-specific normals and continuous curvature during
shape changes remain approximations. Glass samples pixels belonging to the app.
Behind-window materials are a separate desktop facility.

## Reproduce

- Run `swift run --package-path Examples serena-showcase --scene liquid-glass --window`
  to inspect the clear lens over fine curved lines. Shift the backdrop, press the
  surfaces, unite the three symbols and collapse the group.
- `GlassTransitionsTests` samples the effect records between commits. Check both
  directions at the spacing boundary and handoffs across distinct structural paths.
- `GlassPointerTests` verifies presentation requests, press lighting and focus loss
  while the scene commit ID stays constant.
- `GlassShowcaseTests` exercises the app-facing modifiers from a separate package.
- `GlassOpticsTests` probes premultiplication, strength, scale, and local lighting.
  The hardware tests use stripe boundaries to verify opposite displacements at
  the two rims and measure the loss of high-frequency contrast under regular glass.

```sh
SERENA_REQUIRE_GPU=1 swift test --filter MetalEffectsTests
SERENA_REQUIRE_GPU=1 SERENA_BUNDLED_WGPU=1 swift test \
  --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit --filter EffectsParityTests
swift test --filter Glass
swift test --package-path Examples --filter Glass
```
