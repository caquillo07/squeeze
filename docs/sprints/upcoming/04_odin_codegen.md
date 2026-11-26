# Sprint: Odin AST Code Generation

**Started:** [Date]
**Status:** Not Started. Spec written 2026-11-26; read "Before Starting" first.

## Goal
Odin declarations are the single source of truth for data and procedures that another
language must also see. A small generator reads tagged declarations with `core:odin/parser`
and writes the GLSL and binding code, so the two sides can't drift apart. A layout or type
mismatch fails the build with a file:line error; it never produces a silently wrong shader.

## Before Starting (state on 2026-11-26)

No consumer exists yet. Decide the scope with Hector at the start of the session.

- **The GPU renderer is dormant.** `desktop/gpu_renderer.odin` has pipelines, shader loading,
  and buffer upload, but `init_renderer()` has no caller. The app draws through
  `desktop/basic_renderer.odin` (`SDL_Renderer` plus a streaming RGBA texture,
  `main.odin:253-263`). `desktop/shaders/frame.vert.glsl` is a stub (`gl_Position = vec4(0.0)`),
  and `frame.frag.glsl` samples one texture with no uniforms. No struct is shared with GLSL.
- **The video player does not plan GPU color conversion.** `02_odin_video_player.md` Phase 2 is
  "swscale to RGBA, upload to SDL texture". So the YUV→RGB uniform block named below is a
  possible future, not a plan.
- **QuickJS is not vendored.** `02_odin_video_player.md` Phase 7 plans it (fillRect, strokeRect,
  fillCircle, gradients, text). That is the most concrete future consumer for `@(js_callable)`.

Options:
1. **Recommended: build the generator and its GLSL backend against test fixtures only**
   (Phases 1–3), with golden-file tests. Don't wire it into `desktop/` until a real shared struct
   exists (Phase 4). The fixtures are real tests of real rules (std140, type mapping, error
   reporting), so this is not speculative code. Desktop just doesn't import it yet.
2. Revive the GPU frame path first (fullscreen quad with a vertex struct, plus a small uniform
   such as a transform or tint) to create a consumer. That is renderer work with its own scope.
   Discuss it before mixing it into this sprint.
3. Wait, as originally planned, until the GPU renderer or QuickJS work creates the need.

## Context

The idea comes from a talk: tag a declaration with a custom attribute, parse the package with
`core:odin/ast`, and emit the code that would otherwise be written by hand.

```odin
@(gpu_uniform)                            // → gpu_types.glsl
Frame_Params :: struct {                  //   struct Frame_Params {
	tint:  [4]f32,                        //       vec4 tint;
	scale: [2]f32,                        //       vec2 scale;
}                                         //   };

@(js_callable)                            // → generated wrapper (later, with QuickJS)
fill_rect :: proc(x, y, w, h: f32) {...}  //   js_fill_rect :: proc "c" (ctx: ^js.Context, ...) -> js.Value
```

### Spike findings
The spike was run 2026-11-08 on `dev-2026-11-nightly:9a69916` and is kept in
`04_odin_codegen_spike/`. Run it from that directory with `odin run gen -- "$PWD/input"`.
- About 60 lines reproduce the GLSL example: `parser.parse_package_from_path`, walk
  `file.decls` for `^ast.Value_Decl`, read `decl.attributes`, and map `^ast.Struct_Type`
  fields to GLSL types.
- `@(glsl)` and `@(c_mirror = "name")` both show up in `Attribute.elems`, as `^ast.Ident`
  and `^ast.Field_Value` respectively.
- The compiler rejects unknown attributes (`Unknown attribute element name 'glsl'`) unless you
  pass `-custom-attribute:glsl,...` (verified 2026-11-25). Every justfile recipe that builds,
  checks, or runs desktop Odin code (`build-desktop`, `check-desktop`) needs this flag.
- **The AST is untyped.** `normal: Vec3`, where `Vec3 :: [3]f32`, comes out as an unresolved
  identifier. The parser sees syntax only, so it doesn't resolve aliases, imported types, or
  constants.
- **`pkg.files` is a map.** The spike's `for _, file in pkg.files` iterates in a nondeterministic
  order. The generator must sort files by path and keep declarations in source order, or
  committed output churns and `gen-check` fails at random.
- Under the agent sandbox, `filepath.abs` returns `Permission_Denied`, so a relative package
  path fails to parse. Pass absolute paths from the justfile (`justfile_directory()`).

### Where it pays off in Squeeze
1. **Shader interfaces (first target, once the GPU path is live).** Vertex layouts and uniform
   blocks shared between `desktop/gpu_renderer.odin` and `desktop/shaders/*.glsl`.
2. **Script bindings.** `@(js_callable)` procs generate the `JSValue` argument unpacking and
   return wrapper for the QuickJS overlay API (`02_odin_video_player.md` Phase 7).
3. **Odin↔C struct mirrors: not a target.** `Heap_Stats` (`desktop/trace.odin:302`) mirrors
   `vd_heap_stats` (`core/vd/vd.h:23`), guarded by `#assert(size_of(Heap_Stats) == 40)` and a
   `_Static_assert`. VD's C header owns that type, and VD builds and tests without Odin, so
   generating C from Odin is backwards. If mirrors multiply, a C→Odin generator fits better
   (libclang, e.g. `odin-c-bindgen`).

---

## Design

### Tool and invocation
- Source in `tools/codegen/` (package `codegen`), built to `build/tools/codegen`.
- `codegen <package-dir> <out-dir>`, with absolute paths. Parse once, then dispatch on
  attribute name. Unknown attributes in our set are an error, and other attributes are
  ignored.
- Errors are printed as `path:line:column: message`, from the node's `pos`
  (`tokenizer.Pos`). The tool exits nonzero on the first error and writes no partial output:
  generate in memory, then write.
- Determinism: sort files by path, keep declarations in source order, and emit no
  timestamps. Each generated file starts with
  `// Generated by tools/codegen from <relative source path>. Do not edit.`

### Attributes
Use two attributes, not a single `@(glsl)`, because the layout rules differ:
- `@(gpu_uniform)`: a uniform (or storage) buffer struct. **std140 layout**, which SDL GPU
  requires for uniform data and for storage buffers (`ext/SDL3/include/SDL3/SDL_gpu.h:978`,
  `:3185`: "vec3 and vec4 fields are 16-byte aligned"). Emits a GLSL `struct`.
- `@(gpu_vertex)`: a vertex buffer element. No std140: attribute offsets come from the Odin
  struct itself. Emits GLSL `layout(location = N) in` declarations and an Odin
  `sdl.GPUVertexAttribute` array.

Register both with `-custom-attribute:gpu_uniform,gpu_vertex` in one justfile variable, used by
`build-desktop` and `check-desktop`. Check whether the CLion Odin plugin and OLS flag custom
attributes; record the result here.

### Type table (explicit, no guessing)
| Odin | GLSL | std140 align / size | Vertex format |
|---|---|---|---|
| `f32` | `float` | 4 / 4 | `FLOAT` |
| `[2]f32` | `vec2` | 8 / 8 | `FLOAT2` |
| `[3]f32` | `vec3` | **16** / 12 | `FLOAT3` |
| `[4]f32` | `vec4` | 16 / 16 | `FLOAT4` |
| `i32`, `[2..4]i32` | `int`, `ivecN` | as float | `INT`..`INT4` |
| `u32`, `[2..4]u32` | `uint`, `uvecN` | as float | `UINT`..`UINT4` |
| `matrix[4,4]f32` | `mat4` | 16 / 64 | reject |

Rejected, each with a message saying why:
- `bool`: Odin uses 1 byte and GLSL 4. Use `b32` only if a real need appears.
- `matrix[3,3]f32`: Odin uses 36 bytes and std140 `mat3` uses 48 (measured: Odin size 36,
  align 4). Use `matrix[4,4]f32`.
- `#row_major` matrices.
- Arrays of anything other than `vec4` or `mat4` in uniforms: the std140 array stride rounds up
  to 16, unlike Odin.
- `f64`, `u8`, `u16`, nested structs, unions, and pointers.
- Any identifier not in the table, such as aliases like `Vec3 :: [3]f32` or imported types.
  Resolve same-package aliases only once a real struct needs them.

### Layout checking: the Odin compiler is the oracle
The generator cannot know Odin offsets, because the AST is untyped. Instead it computes the std140
offset and size of each `@(gpu_uniform)` field from the table and emits Odin assertions:

```odin
#assert(offset_of(Frame_Params, scale) == 16)
#assert(size_of(Frame_Params) == 32) // std140 struct size, rounded up to 16
```

If Odin's layout differs, the desktop build fails at the assertion. The fix is to add explicit
padding in Odin, never padding inserted silently by the generator. Pad with scalar `f32` fields,
so they map to `float` in GLSL with the same offsets in both languages. A `[3]f32` pad would
become a 16-aligned `vec3` and shift everything. Check whether Odin accepts repeated `_` field
names; otherwise use `_pad0`, `_pad1`, and so on.

Measured on 2026-11-25: `{a: [3]f32, b: f32}` puts `b` at 12 in both Odin and std140, while
`{a: f32, b: [3]f32}` puts `b` at 4 in Odin and 16 in std140. That second case is what the
assertions must catch.

For `@(gpu_vertex)`, the generated Odin uses `offset_of` and `size_of` directly, so it is
correct by construction:

```odin
Vertex_ATTRIBUTES := [?]sdl.GPUVertexAttribute {
	{location = 0, buffer_slot = 0, format = .FLOAT3, offset = u32(offset_of(Vertex, position))},
	{location = 1, buffer_slot = 0, format = .FLOAT2, offset = u32(offset_of(Vertex, uv))},
}
// pitch = size_of(Vertex)
```

### Output
- Commit generated output: diffs stay reviewable and greppable, and the app builds without
  running the tool.
- GLSL goes to `desktop/shaders/generated/gpu_types.glsl`, included with `#include` and
  `glslc -I desktop/shaders/generated`. glslc 2023.8 resolves `#include` with `-I` and needs
  no extension directive (verified 2026-11-26). `build-shaders` currently compiles every
  `desktop/shaders/*.glsl` as a stage, so the generated include must live in a subdirectory or
  the recipe must skip it.
- Odin goes to `desktop/generated_gpu.odin` (package `main`).
- `just gen` regenerates. `just gen-check` regenerates into `tmp/` and diffs against the
  committed files. Recommendation: make `check-desktop` depend on `gen-check`, which is
  cheap.
- SDL GPU resource sets for SPIR-V (`SDL_gpu.h:2711`): vertex uniforms use `set = 1`, fragment
  samplers `set = 2`, fragment uniforms `set = 3`. The generator emits struct definitions, not
  `layout(set, binding)` blocks. Shaders declare their own blocks using the generated struct.

---

## Phases

### Phase 0 — Scope Decision
- [ ] Pick option 1, 2, or 3 from "Before Starting" with Hector. Record it here.

### Phase 1 — Generator Skeleton
- [ ] `tools/codegen/`: parse the package, sort files, collect tagged declarations, and report
      errors with file:line:col
- [ ] `just build-codegen`, `just gen` (absolute paths), and `just test-codegen`
- [ ] Golden tests: `tools/codegen/testdata/<case>/input/*.odin` plus `expected/`. The test runs
      the tool into `tmp/` and diffs. Error cases have an `expected/error.txt`.
- [ ] Repeated runs produce byte-identical output

### Phase 2 — `@(gpu_uniform)` (std140)
- [ ] Type table and rejections, each with a fixture
- [ ] std140 offset and size computation; emit the GLSL struct plus Odin `#assert`s
- [ ] Fixture: the `{f32, [3]f32}` case generates an assertion that **fails** `odin check`
      (run the check in the test); the padded version passes
- [ ] Fixture: a generated GLSL include compiles with `glslc`

### Phase 3 — `@(gpu_vertex)`
- [ ] Generated `layout(location = N) in` declarations and the `sdl.GPUVertexAttribute` array
- [ ] Fixture: the generated Odin compiles against `ext:odin-sdl3` (`odin check` with the `ext`
      collection)

### Phase 4 — Desktop Wiring (only with a real consumer)
- [ ] `-custom-attribute:` variable in the justfile for `build-desktop` and `check-desktop`
- [ ] Generated files committed; `check-desktop` depends on `gen-check`
- [ ] Deliberately reorder a field in a real struct and confirm the build fails

### Phase 5 — `@(js_callable)` (with the QuickJS work)
- [ ] Generated `proc "c"` QuickJS wrappers plus a registration table
- [ ] Only the parameter and return types the overlays use; reject the rest with file:line
- [ ] Wrappers are `proc "c"` and need an explicit `context` from the script host, not
      `runtime.default_context()` scattered everywhere

---

## Open Questions
- AST vs typed information. If alias or import resolution becomes painful, look at `odin doc`'s
  typed output (`core:odin/doc-format`), or at a generator that imports the package and walks
  `type_info_of` (exact sizes and offsets, but it can't see attributes). Start with the AST
  and a strict type table.
- Does `gen-check` run on every build or only in `check-desktop`? It depends on its speed;
  measure.

## Learnings
- (captured as we go)

## Completion Checklist
- [ ] Generated output verified against hand-written equivalents
- [ ] Deliberate mismatches fail the build
- [ ] `docs/references/codegen.md`: attributes, type table, layout rules, how to add a backend
- [ ] Archive to `docs/sprints/completed/`
